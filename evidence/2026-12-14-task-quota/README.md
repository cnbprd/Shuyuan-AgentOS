# 灵台任务表上界：任意应用无界建任务的拒绝服务（CR-018，2026-12-14）

CR-016/CR-017 把**审计**这条写入路径上了界，但灵台的 `SubmitIntent` 仍然是
`taskStatus_[taskId] = TaskRecord{"pending", callerUid}`——没有总量、没有属主配额、没有回收。
任何应用（uid 2000）循环调用即可让 9901 的内存随调用次数线性增长，不需要 root、不需要审批、
不碰任何文件；9901 一 OOM，立案、派发、收口全停。

## 镜像与输入

| 项 | 值 |
| --- | --- |
| `system_task_quota23.img` | 104,857,600 B，`6561b9b1cceb1036367b1111ba346ef3adc90641a9793d4458ae8be566386054`（`system_dispatch_verify15.img` + 10 产物，`qemu-verify-image.sh` `10/10 match`） |
| `userdata_quota23.img`（运行前） | 104,857,600 B，`8ead49fbbc997a1c7bc6b07a4180a1bb9d493813157d234ce029813d56cc6ad5`（由 `userdata_CR15_clean0.img` 重做） |
| 启动 | 285 s，`QEMU_RC=124`（`timeout` 正常收尾）；`Kernel panic` 0、`segfault` 0 |

产物：`liblingtai_service.z.so` 60,976 B `03f90c6e...`、`shuyuan_status` 99,928 B `7d249407...`、
`shuyuan_baigong` 60,264 B `b11e041b...`（未改）。

## 设备断言

```text
[shuyuan-guard] intent_quota_allowed=63 denied_at=63 unexpected=0
[shuyuan-guard] intent_quota_denied=ok
[shuyuan-guard] post_quota_status=done ret=0
[shuyuan-guard] task_table_still_serves=ok
[shuyuan-guard] result=PASS          # 31/31 ok
guard_rc=0
[shuyuan-baigong] result=PASS        # 20/20 ok（A 闭环未被配额改动破坏）
```

9 个服务全部 `exit 0`：`wg3d_smoke` / `demo_test` / `baigong` / `closure_test` / `owner_root` /
`owner_system` / `closure_typed_test` / `approver` / `guard_test`。

## 为什么是 63 而不是 59

`maxPerOwner = 64`。guard 进循环前名下已有 5 条任务（1 条自己派发 + 4 条并发回归），其中
4 条已终态（`done`）。

- 若只做“满就拒”，第 59 次新请求就会撞上 64 的硬上界；
- 实际第 63 次才拒：59 次把配额从 5 填到 64，之后 4 次各回收一条自己的终态历史，第 64 次
  新请求时名下全是活任务，才被 `REJECT_OWNER_QUOTA` 拒绝。

也就是 `63 = 59 + 4` 同时证明了“硬上界生效”和“终态回收生效”。**回收本身是从这个差值推出来的**，
不是从日志读出来的：灵台的 HiLog 不进串口日志，设备侧只有 guard 的 stdout 落盘
（`/data/local/tmp/shuyuan_guard.log`，61 行）。

## 文件

| 文件 | 说明 |
| --- | --- |
| `qemu-quota23.log` | 串口全量日志（157,143 B），`QEMU_RC=124` 收尾 |
| `guard-quota23.log` | 设备内 guard 日志，31 项 `=ok`、`result=PASS`、末行 `guard_rc=0` |
| `baigong-result.log` | 设备内 `/data/shuyuan/baigong/result.log`，20 项 `=ok`、`result=PASS` |
| `SHA256SUMS` | 上述日志的校验和 |

## 明确不声明

- **只限条数，不限单条大小**：`intent` 不入表（只进 HiLog），`contextRef` 不存，记录大小基本恒定；
  若将来把意图正文入库，需要另一条单条上限。
- **不声明公平**：全局 4096 仍可被 64 个不同 uid 各占 64 条填满；没有按 uid 分配全局份额，
  也没有 LRU 之外的回收策略。
- **回收只在插入时发生**：没有后台清理线程；长期不建新任务的进程，其终态历史会一直占位。
- **只覆盖灵台**：令终 `TaskLedger` + WAL 仍无条数上限。非特权要建任务得先在灵台立案（受本配额约束），
  所以非特权侧的 WAL 增长被间接限住；特权调用方仍可无界写入。
- 仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。