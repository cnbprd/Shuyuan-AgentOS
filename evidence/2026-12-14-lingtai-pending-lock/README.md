# 灵台 PENDING 锁设备验证（2026-12-14）

## 结论

本轮把“审批中不得派发”从代码勘察落成设备可验证的第一版闭环：

- 知止在结构化 `file.read` 返回 `PENDING` 时，把任务状态写成 `pending_approval`；返回 `ALLOW` 时写成 `approved`。状态回写失败按 `fail-closed` 处理，不返回可执行的 PENDING/ALLOW。
- 和鸣在 `DispatchPlan` / `DispatchPlanWithApproval` 派发前查询灵台任务状态；`pending_approval` 一律返回 `-4`，状态查询失败也拒绝。
- 灵台 `UpdateTaskStatus` 对 `pending_approval` 加锁：只能置为 `approved` 或终止态，不能由属主改回 `pending` 或任意字符串绕过；重复置为 `pending_approval` 是幂等的，允许同一任务存在多个待批申请。
- 百工主链路在审批消费后恢复正常：`result=PASS`、`failed=0`、`baigong_shell_denied=ok`、`baigong_disguise_denied=ok`。
- 设备证据：system(1000) 申请后 `pending dispatch ret=-4`；root 批准、system 消费后 `approved dispatch ret=0 collab=C-3003`；同一凭证重放仍 `DENY`。

## 运行环境

- 镜像：`system_pending_lock12.img`，104,857,600 B，SHA-256 `ac9d7e13d8d570452e6ce0d17e555ba9a97300c90efcf4ace2c77424c39a6f5a`
- userdata 运行前：`userdata_pending_lock16.img`，104,857,600 B，SHA-256 `56f3b7d9d82f8c67e09f2ae61d956ebf1687d8010c7e3f16d21b512cc1ef6f97`
- userdata 运行后：同尺寸，SHA-256 `14d5830657802067982085a2460628c831824db2e284feb2531a5e40d02fdfae`
- QEMU：`q35`、4 vCPU、2 GiB、`-nographic`，四块 virtio-blk（updater / system / vendor / userdata），`timeout 310s`。
- 产物：
  - `liblingtai_service.z.so`：`ced665553ff07bf041998bacef0caf8b6b7fe4973908691235f9636324a3d0e6`
  - `libheming_service.z.so`：`e5c442e00a3a158b30b9d70c56ed7871cf2e566c31f3231e51f58724fad52784`
  - `libjingzhi_service.z.so`：`34735fd670a2a6937bf063b4f7f72656c98fdfa4575edc1970030e182b51921f`（135,024 B）
  - `shuyuan_status`：`bdb11981fd2214305de1263634c30ca965a19926adde11bbea90c8e0ad387476`
  - `shuyuan_baigong`：`ddc2d3551bb81ebb5318047abc4cf46db14a6c4fe30ae2c1411ee82f0ad3a228`
  - `shuyuan_closure_typed_client`：`7d5f6d7ec0c98d5fe175ed4e97c10ffcc75a1e691f17506de2ec9faf5ff14725`

## 关键断言

| 断言 | 结果 |
| --- | --- |
| `structured_request_pending` | `ok`，`verdict=2`，approval `apr_1c54bb38e70f498e` |
| `structured_system_self_approve_denied` | `ok`，`ret=-4` |
| `structured_pending_dispatch_denied` | `ok`，`ret=-4` |
| `structured_root_approve_ok` | `ok`，`ret=0` |
| `structured_root_cannot_consume_other_task` | `ok`，`DENY reason=task owner mismatch` |
| `structured_cross_uid_approval_allow` | `ok`，`verdict=ALLOW`，`approver uid=0` |
| `structured_cross_uid_read_ok` | `ok`，34 B，`sha256:26a0da88...` |
| `structured_post_approval_dispatch_ok` | `ok`，`ret=0 collab=C-3003` |
| `structured_cross_uid_replay_denied` | `ok`，`DENY reason=unknown approval id` |
| 百工 `result` | `PASS`，`failed=0`，`shell_denied=ok`，`disguise_denied=ok` |
| `shuyuan_closure_typed_test` | `exit code : 0` |
| `shuyuan_guard_test` | `exit code : 0`，`result=PASS` |
| `owner-root` / `owner-system` | 均 `rc=0` |
| `Kernel panic` | 0 |

## 边界（不要过度解读）

1. 这是**第一版 PENDING 锁**：只封 `pending_approval`。没有申请过审批、状态仍是 `pending` 的普通任务仍可派发；公开 `file.read` 的 `ALLOW` 不带凭证，不落 `approved`，不会清掉其他待批申请的锁；完整“能力声明/白名单”尚未实现。
2. 灵台 `UpdateTaskStatus` 仍允许特权管理面（root/system）把任务置为 `approved`；这是可信管理面假设，不是防内部特权进程伪造的强边界。
3. 和鸣的状态查询与派发是两次独立 IPC，存在 TOCTOU 窗口；本版不是跨 SA 原子门，完整状态机/原子锁尚未实现。
4. 审批人仍只有 root 一个 UID；没有多级审批、双人规则、审批 UI、持久化/外部锚定。
5. 本轮为设备验证顺带修了两个测试启动时序问题：百工就绪检查改为 60 秒重试；typed 客户端改为 60 秒等待 SA，不是安全策略变更。

## 文件

- `qemu-owner11.log`：完整串口日志
- `baigong-result.log`
- `structured-request.log` / `structured-approve.log` / `structured-consume.log`
- `cross-owner-probe.log`
- `guard.log`
- `owner-root.log` / `owner-system.log`
- `SHA256SUMS`
