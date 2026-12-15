# CR-023 灵台读侧属主门禁 · 设备证据（2026-12-15）

## 这一轮修了什么

`LingtaiService::GetTaskStatus` / `GetTaskOwner` 原来只判断“任务是否存在”，**不看调用者是谁**。
任务 ID 形如 `T-<时间戳>-<pid>-<序号>`，可枚举；读侧开放等于把“谁在跑什么、跑到哪一步”
整体交出去，是跨属主攻击最省成本的侦察面。令终的 `GetTaskResult` / `GetTaskVersion` /
`GetTaskFinalState` 早就按属主拒绝（guard 的 43/44/45），灵台这两个接口与那条口径不一致。

修法：新增纯函数头 `lingtai_read_policy.h`（`EvaluateTaskRead(callerUid, found, ownerUid)`），
服务层按判决返回 `0` / `-2` / `-4`：

- 任务不存在：root/system 拿 `-2`，其余拿 `-4`——否则 `-2` 与 `-4` 的差异本身就是存在性探针。
- 属主本人永远可读。
- root(0) / system(1000) 可读全部：知止的属主查询、令终的属主校验、和鸣的派发判定
  都以 uid 1000 发起，读侧一刀切会直接切断 A 主线。

## 测试拓扑也一起改了（这是本轮最容易漏的地方）

guard（uid 2000）此前靠跨属主 `GetTaskOwner` + `GetTaskStatus` 轮询 demo（uid 1000）
的任务是否 `done`。读侧一关，guard 自己就会全挂——这不是“测试脆弱”，是**测试依赖了漏洞**。

现在由属主自己在确认 `status == "done"` 之后写 `/data/shuyuan_demo_done.txt`
（内容 `"%s uid:%d state:%s"`，`chmod 0644`），guard 用 `ReadVictimMarker` /
`WaitVictimReady` 读这个标记。`victim_owner_not_self`(33) 改用标记里“受害者自报”的 uid，
权威判定仍是跨属主读返回 `-4`；`victim_state_intact`(37) 改为标记旁证（已收窄：
服务端状态真伪由 73/74 与所有写接口的 `-4` 共同承担）。

## 补充：demo 此前根本没进注入清单

`scripts/qemu-inject-shuyuan.sh` 的 `ARTIFACTS` 一直是 10 项，**不含 `shuyuan_demo_client`**；
镜像里跑的 demo 是基版冻结的旧二进制，源码改了设备看不到效果——和 CR-014 时
`shuyuan_closure_client` 漏注入是同一类问题。本轮把它加进注入与校验清单，
产物数 10 → 11，`qemu-verify-image.sh` 的计数改为按 `check` 行动态统计（不再硬编码 “10/10”）。

## 结果

| 项 | 结果 |
| --- | --- |
| host `security` | `PASS total=188` |
| host `lingtai` | `24` + `32` + `17`（新增 `read_policy_test`） |
| host `closure` | `PASS checks=9` |
| 镜像 | `system_read_acl28.img` 104,857,600 B `639d4adb…`，11/11 match |
| 干净 userdata | 运行前 `45ea7eb2…`，运行后 `bf536aee…`（QEMU 改写属预期） |
| QEMU | 285 s，`QEMU_RC=124`，panic 0、segfault 0 |
| guard | `47/47 ok`、`guard_rc=0` |
| 百工 | `25/25 ok`、`result=PASS` |

新增六条断言（失败码 73–78）全部通过：

```
read_owner_ret=-4 owner=-1          -> read_owner_cross_denied=ok
read_status_ret=-4 status=          -> read_status_cross_denied=ok
read_missing_ret=-4                 -> read_status_missing_denied=ok
read_missing_owner_ret=-4           -> read_owner_missing_denied=ok
own_owner_ret=0 owner=2000 self=2000 -> read_owner_own_ok=ok
read_status_own_ok=ok
```

属主自报标记（设备上真实存在）：

```
T-1797311532061899-172-9 uid:1000 state:done
```

## 明确的残余边界

- 读侧只覆盖灵台两个接口；`GetTaskVersion` / 结果 / 终态在令终侧原本就有门禁，未重复实现。
- root/system 仍可读全部任务——这是 A 主线的依赖，不是遗漏；system(1000) 是共享身份，
  它内部哪个进程读的，灵台分不清（与 CR-021 的残余边界同源）。
- 状态写入、注册表读写仍不进审计链；读拒绝只打 HiLog（`LingRead`），不落审计。
- 本轮没有扩展“降级伪造矩阵”。

## 校验方式

```bash
cd evidence/2026-12-15-lingtai-read-acl
sha256sum -c SHA256SUMS
```

提交后按 git blob 复核：

```bash
git show HEAD:evidence/2026-12-15-lingtai-read-acl/guard-read_acl28.log | sha256sum
```