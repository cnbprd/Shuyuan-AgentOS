# 令终任务闭环核心（P0）

这是 `27-全链路闭环工程约束.md` 的 P0 落地件：**可独立编译、可跑状态机用例的内存态任务账本**。

它不是完整的令终服务，也不持久化。它先证明四件事：

1. 状态只能沿转移表走，`CREATED` 不能直接跳 `SUCCEEDED`；
2. 终态唯一且不可变，重复写同一终态幂等，写不同终态冲突；
3. 每次转移带 `expectedVersion` 做 CAS，旧版本不能覆盖新状态；
4. `UNKNOWN` 必须带对账截止时间，取消必须带资源释放回执。

## 为什么先做独立核心

现有 `lingzhong_service` 是 `std::map<std::string, std::string>`：`AttachTask` 写 `"attached"`，`FinishTask` 直接写 `"done"`。直接改服务会把状态机、IPC 兼容、持久化、资源账本搅在一起。先把状态机独立出来，可以：

- 在主机上快速验证非法转移、终态覆盖、重复完成；
- 先确定错误码与证据结构，再改 `FinishTask` IPC；
- 避免为了让旧 demo 通过而把状态机写成“什么都放行”。

## 状态与规则

状态：

`CREATED -> ADMITTED -> PLANNING -> AWAITING_APPROVAL -> EXECUTING -> VERIFYING -> SUCCEEDED`

失败/收敛分支：

`FAILED / REJECTED / CANCELLED / EXPIRED / DEAD_LETTERED / UNKNOWN`

规则：

- 终态：`SUCCEEDED / FAILED / REJECTED / CANCELLED / EXPIRED / DEAD_LETTERED`；
- `UNKNOWN` 不是终态，必须带 `reconcileDeadlineEpoch`，对账后才落终态；
- `SUCCEEDED` 必须有 `resultDigest`；
- `FAILED / REJECTED / EXPIRED / DEAD_LETTERED` 必须有 `errorCode`；
- `CANCELLED` 必须有 `resourceReceipt`；
- 终态重复写入：证据一致返回 `SHUYUAN_OK`，证据不同返回 `SHUYUAN_ERR_CONFLICT`；
- `expectedVersion` 不匹配返回 `SHUYUAN_ERR_CONFLICT`；
- 非法转移返回 `SHUYUAN_ERR_STATE_INVALID`。

## 构建与测试

在 WSL / Linux 下：

```bash
cd src/foundation/shuyuan/lingzhong/closure
bash tests/run_host_tests.sh
```

当前结果：**51/51 PASS**，编译参数 `-std=c++17 -Wall -Wextra -Werror`。

测试覆盖：

- 状态名、终态判定、允许/禁止转移；
- 创建幂等、版本号递增、错误版本冲突；
- 完整成功路径 `CREATED -> ... -> SUCCEEDED`；
- 非法跳跃、终态覆盖、重复终态；
- `UNKNOWN` 缺截止时间、对账转 `FAILED`；
- `CANCELLED` 缺资源回执；
- 查询、空 ID、重置。

## 还没做的

- **没有接进 `lingzhong_service`**：服务仍是字符串状态；`FinishTask` 没有 `expectedVersion`，直接接会破坏现有 demo。
- **没有持久化**：进程退出即丢；没有 WAL/恢复。
- **没有 TTL 扫描器**：`EXPIRED` 只能由调用方显式写入，还没有后台超时收口。
- **没有资源账本**：`resourceReceipt` 只是一个字符串，未校验真实释放。
- **没有对账器**：`UNKNOWN` 有截止时间字段，但没有后台任务扫描。
- **没有 IPC 证据结构**：`TaskEvidence` 还没有序列化到 Parcel。

## 下一步接线

1. 给 `ILingzhongService::FinishTask` 增加 `expectedVersion` 与目标终态参数；旧接口保留兼容层。
2. `AttachTask` 用 `TaskLedger::Create` 建 `CREATED`，再显式转 `ADMITTED`。
3. `FinishTask` 改为 `Transition`，把 `result` 摘要、错误码、资源回执填入 `TaskEvidence`。
4. 加 TTL 扫描器：`EXECUTING/VERIFYING` 超时转 `EXPIRED` 或 `UNKNOWN`。
5. 状态账本落 WAL/文件，启动恢复；再接 `通政` 死信与 `造梁` 资源账本。
6. 接服务前先补主机测试：旧 demo 的成功路径必须仍然通过。
