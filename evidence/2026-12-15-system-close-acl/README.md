# CR-024 跨属主终态写 · 设备证据（2026-12-15）

## 这一轮修了什么

灵台的状态写入门禁（CR-021）给 system(1000) 留了一个终态豁免：`LingzhongService::FinishTaskInternal`
落完本地账本后，用**令终自己的 uid(1000)** 通知灵台写 `done`，而任务属主可能是 root 或 2000。
不放宽这一条，A 主线的正常收口会以 `-4` 失败。

代价是：**任何 system(1000) 进程都能绕过令终，直接把别人的任务标成 `done`**。
这不是“理论风险”——`UpdateTaskStatus` 是公开 IPC，任务 ID 可枚举（CR-023 之前连读都不用读）。

修法不是再加一条 if，而是做**身份分离**：

- `lingzhong_service.cfg` 的 `uid/gid` 从 `system` 改为 `root`。令终的收口通知身份随之变成 root。
- `lingtai_status_policy.h` 撤掉 system 的终态豁免：system 非属主只能写审批三态。
  能写终态的只剩“属主本人”和 root，而 root 本来就是审批人。
- 若今后有人把令终 cfg 改回 `uid: system`，A 主线收口会立刻以 `-4` 失败——
  这是有意留下的绊线，不是回归。

## 怎么证明令终真的变成 root 了

百工任务的属主是 root(0)。如果令终仍是 system(1000)，它通知灵台写 `done` 时会被新策略
判成“system 非属主写终态” → `-4` → `FinishTask` 失败 → 百工不可能 25/25 PASS。
所以**百工 PASS 就是令终身份已切换的间接证据**。

demo 的任务属主是 1000，它自己收口时令终即使还是 1000 也会被判成“属主本人”，
不能用来证明身份——证据链刻意只取百工这一侧。

## 负向探针

demo（uid 1000）在完成自己的闭环后，等 guard 写出自有任务 ID，然后调用
`UpdateTaskStatus(guardTask, "done")`，期望 `-4`；结果写进
`/data/shuyuan_demo_close_probe.txt` 供 guard 断言。

```
ret=-4 task=T-1797337864981975-165-20
```

guard 侧：

```
[shuyuan-guard] guard_task_marker=ok task=T-1797337864981975-165-20
[shuyuan-guard] guard_task_marker_ok=ok
[shuyuan-guard] system_close_probe ret=-4 task=T-1797337864981975-165-20
[shuyuan-guard] system_terminal_cross_denied=ok
[shuyuan-guard] result=PASS
guard_rc=0
```

## 结果

| 项 | 结果 |
| --- | --- |
| host `security` | `PASS total=188` |
| host `lingtai` | `24` + `32`（system 终态改为 DENY）+ `17` |
| host `closure` | `PASS checks=9` |
| 镜像 | `system_close_acl29.img` 104,857,600 B `cbce901c…`，12/12 match |
| 干净 userdata | 运行前 `c7ecb3b4…`，运行后 `6a7fd1e1…` |
| QEMU | 285 s，`QEMU_RC=124`，panic 0、segfault 0 |
| guard | 49 项断言全 `ok`、`guard_rc=0` |
| 百工 | `25/25 ok`、`result=PASS` |

新增两条设备断言（失败码 79–80）：

| 断言 | 观测 |
| --- | --- |
| `guard_task_marker_ok` | `/data/local/tmp/shuyuan_guard_task.txt` 写成功 |
| `system_terminal_cross_denied` | demo(1000) 改 guard(2000) 任务终态 → `-4` |

## 镜像注入的一个坑（已固化）

`uid` 写在 init cfg 里，**只换二进制不会改进程身份**。第一版漏注入 cfg，
镜像里令终仍是 system——新策略一上线，百工收口就会 `-4`。
现在 `qemu-inject-shuyuan.sh` / `qemu-verify-image.sh` 把
`/system/etc/init/lingzhong_service.cfg` 一并注入并校验，产物数 12。

## 首跑失败（记录在案）

第一版把 guard 的任务标记写到 `/data/shuyuan_guard_task.txt`。guard 以 uid 2000 运行，
`/data` 根目录不允许它创建文件（demo 以 1000 运行则可以），于是
`guard_task_marker=FAIL`、`guard_rc=79`，demo 等不到标记、探针写 `ret=-5`。
标记改到 `/data/local/tmp`（属主 2000、可写，demo 可读），第二次运行通过。

## 明确的残余边界

- **令终以 root 运行放大了该进程自身缺陷的影响面**：它现在能读写的资源比 system 更多。
  本轮只做了入参校验（空 taskId）、属主/审批校验和长度校验的既有收敛，
  没有做内存安全加固；这是一次有意识的取舍，不是“没有代价”。
- root 仍是唯一审批人；root 能写任何任务状态（INV-18 的运维兜底），本条只约束 system。
- 终态写入仍**不进审计链**，只有 HiLog；谁在什么时候把任务标成 done，审计里查不到。
- system 仍可写审批三态：两步伪造（`pending_approval→approved`）仍能骗过 PENDING 锁让和鸣派发，
  但百工执行前仍要真实凭证，读不到数据。
- 令终先落本地账本、再通知灵台：通知失败时本地 `done`、灵台未 `done`，靠调用方重试走幂等路径。
  这是既有设计，本轮未改。

## 校验方式

```bash
cd evidence/2026-12-15-system-close-acl
sha256sum -c SHA256SUMS
```

提交后按 git blob 复核：

```bash
git show HEAD:evidence/2026-12-15-system-close-acl/guard-close_acl29.log | sha256sum
```