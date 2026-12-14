# CR-021 证据：灵台任务状态写入门禁

日期：2026-12-14（北京时间）
范围：`Shuyuan AgentOS` A 主线 · 灵台（9901）任务状态
结论一句话：**状态字符串进闭集、写权限分档、终态不可复活；`hacked` 落不了库，属主不能自批，终态不能被拉回执行态。**

## 1. 缺陷

`LingtaiService::UpdateTaskStatus` 原来只校验“属主或特权 uid”，状态字符串直接落库，
源码注释自己写着“第一版只做状态字符串回写”。三个可被利用的点：

1. **任意字符串落库**：`UpdateTaskStatus(task, "hacked")` 会让所有按字符串比对的判定同时失配；
2. **system 越权写执行态**：任何以 1000 运行的进程可把别人的任务改成 `done` / `cancelled`，
   派发被终态拒绝，任务直接死在半路（DoS/状态不一致）；
3. **PENDING 锁可被绕过**：`pending_approval` 的任务被改成 `approved` 后，
   `BeginDispatch` 只看“不是 pending_approval 且不是终态”，立刻放行派发。

## 2. 改动

新增纯函数策略头 `lingtai/services/include/lingtai_status_policy.h`，服务层只做取状态与落库：

| 调用方 | 可写状态 |
| --- | --- |
| root(0) | 全部（仍受闭集与迁移表约束） |
| 属主 | 除 `pending_approval` / `approved` / `rejected` 外的执行态 |
| system(1000) 非属主 | 审批三态 + 终态（令终收口回写 `done/failed` 的真实路径） |
| 其他非属主 | 一律 `-4` |

判定顺序：**权限（-4）→ 闭集（-3）→ 迁移表（-7）**。非属主先拿 `-4`，不泄露状态字符串是否合法。

迁移表要点：终态不可迁出；`pending_approval` 只能去 `approved/rejected/cancelled/expired/failed`；
`dispatched → pending_approval` 与 `running → pending_approval` 是 A 主线真实路径（先派发、执行前请授权）；
`approved → pending` 允许属主复位。

## 3. 构建产物

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `out/.../shuyuan/lingtai/liblingtai_service.z.so` | 63,800 B | `fbf14ce07ac053ae59d825c0a284bb05531dcfb139bd6cb05a5b41e14157b514` |
| `out/.../shuyuan/shuyuan_status/shuyuan_status` | 102,640 B | `0ed2e720974abc17cb6fd0202852df6bf576f7d65fe484d5520400e7d418dfa0` |
| `out/.../shuyuan/shuyuan_status/shuyuan_baigong` | 60,664 B | `52d1e2ea36b33777181d55f78354c54ff23150684548c75cb55106a66ee467e1` |

## 4. 镜像与启动

| 镜像 | 大小 | SHA-256 |
| --- | --- | --- |
| `system_status_policy26.img`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`） | 104,857,600 B | `7ea042e4b6bcb5c7c9f82296f53a43c8cb95498085dc8478b184b3877fb0a767` |
| `userdata_status26.img`（运行前，经 `qemu-clean-userdata.sh`） | 104,857,600 B | `23f9fe4a6f8fdf612855b15c55026bcbc6bb5862199886a8bdbab23368ab6781` |

`-machine q35 -smp 4 -m 2048 -nographic -no-reboot`，单次 285 s，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。

## 5. 结果

- guard `40/40 ok`、`guard_rc=0`；百工 `21/21 ok`、`result=PASS`（含新增 `baigong_negative_task_prepared`）。
- 新增五条设备断言（失败码 67–71）：

| 断言 | 观察值 | 语义 |
| --- | --- | --- |
| `status_unknown_rejected` | `-3` | `"hacked"` 不落库 |
| `status_self_approve_denied` | `-4` | 属主不能把任务标成 `approved` |
| `status_dispatched_to_running` | `0` | 属主可推进自己的任务 |
| `status_running_to_done` | `0` | 正常收口 |
| `status_terminal_reopen_denied` | `-7` | `done` 不能被拉回 `running` |

- 既有 `update_denied=-4`（非属主改 demo 的任务）保持。
- 配额断言回到硬上界：`intent_quota_prior=5 allowed=64 denied_at=64 unexpected=0`。
  说明：上一轮 CR-020 镜像里 4 条并发回归任务的 `FinishTask` 是失败的（状态停在非终态），
  本轮收口成功，前置任务全终态，因此可回收 5 条、恰好补到 64；原断言写死 63 是绑定旧状态的，
  改为断言“恰好 64 条、第 65 条拒”，硬上界本身没有变。

## 6. 首次设备跑的两次失败（本轮工程记录）

1. **第一版策略把终态也拒了**：`LingzhongService::FinishTaskInternal` 落完本地账本后，
   以**令终自己的 uid(1000)** 通知灵台写 `done`，此时属主是 root/2000 → 被 `-4` 拒。
   设备表现为 `baigong_finish_done=FAIL ret=-4`、`terminal_acquire_race=FAIL`、
   配额 `allowed=60`。修法：system 非属主的白名单加入终态。
2. **第二版策略让终态不可复活，暴露了测试自身的问题**：百工的三条审批负向用例复用了
   已 `done` 的任务去重新申请审批，现在拿不到 `pending_approval`。修法：为这三条负向
   新建一条任务（`baigong_negative_task_prepared`），而不是放宽终态语义。

## 7. 明确不声明

- **system 非属主仍可把别人的任务标成终态**（`done/failed/cancelled/expired/closed`）：
  令终收口依赖这条路径，而 uid 1000 是共享身份，灵台无法区分“令终”和“另一个 system 进程”。
  能造成 DoS/状态不一致，但**不能**把任务推进到 `dispatched/running`，也不能从非审批态伪造 `approved`。
- **两步伪造仍可能**：system 可以先把任务写成 `pending_approval`、再写成 `approved`，
  从而绕过 PENDING 锁让和鸣派发；但百工执行前仍要向知止出示真实凭证，读不到数据。
  彻底收口需要 SA 间身份（ticket/证书）。
- 状态机只覆盖灵台；令终的 `TaskLedger` 状态机（`Closure`）是另一套，本轮未合并。
- 未做状态写入审计：灵台仍只写 HiLog，“谁改了什么状态”不是可验证证据。
- 仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。

## 8. 文件清单

| 文件 | 内容 |
| --- | --- |
| `guard-status26.log` | 设备侧 40 项守卫断言（含 `guard_rc`） |
| `baigong-status26.log` | 百工 21 项断言 + 审计尾读 |
| `summary.txt` | 关键断言与返回码摘录 |
| `qemu-status26-tail.txt` | 串口日志尾部与 panic/segfault 计数 |
| `SHA256SUMS` | 上述文件校验和 |

校验：`cd evidence/2026-12-14-task-status-policy && sha256sum -c SHA256SUMS`。