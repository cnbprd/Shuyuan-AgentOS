# 令终任务闭环核心（P0）

这是 `27-全链路闭环工程约束.md` 的 P0 落地件：**可独立编译、可跑状态机用例的内存态任务账本**。

它不是完整的令终服务，也不持久化。它先证明四件事：

1. 状态只能沿转移表走，`CREATED` 不能直接跳 `SUCCEEDED`；
2. 终态唯一且不可变，重复写同一终态幂等，写不同终态冲突；
3. 每次转移带 `expectedVersion` 做 CAS，旧版本不能覆盖新状态；
4. `UNKNOWN` 必须带对账截止时间，取消必须带资源释放回执。

## 为什么先做独立核心

`lingzhong_service` 原本是 `std::map<std::string, std::string>`：`AttachTask` 写 `"attached"`，`FinishTask` 直接写 `"done"`。直接改服务会把状态机、IPC 兼容、持久化、资源账本搅在一起。先把状态机独立出来，可以：

- 在主机上快速验证非法转移、终态覆盖、重复完成；
- 先确定错误码与证据结构，再改 `FinishTask` IPC；
- 避免为了让旧 demo 通过而把状态机写成“什么都放行”。

核心验证完成后，`lingzhong_service` 已改为持有 `TaskLedger`：旧 `AttachTask/FinishTask` 走 `Attach/CompleteLegacy` 兼容，新 `TransitionTask/GetTaskVersion` 走 IPC 6/7 的 CAS 接口。新方法放在 `LingzhongServiceStub` 而不是 `ILingzhongService`，避免给旧接口 vtable 插入新虚函数；类型化入口单独由 `LingzhongClosureProxy` 提供。已在 OHOS x86_64 与 LoongArch64 构建树编译/链接通过，并在 QEMU `system_P.img` 中跑通。

## 状态与规则

状态：

`CREATED -> ADMITTED -> PLANNING -> AWAITING_APPROVAL -> EXECUTING -> VERIFYING -> SUCCEEDED`

失败/收敛分支：

`FAILED / REJECTED / CANCELLED / EXPIRED / DEAD_LETTERED / UNKNOWN`

规则：

- 终态：`SUCCEEDED / FAILED / REJECTED / CANCELLED / EXPIRED / DEAD_LETTERED`；
- `UNKNOWN` 不是终态，必须带 `reconcileDeadlineEpoch`，对账后才落终态；
- `SUCCEEDED` 必须有 `resultDigest`，或 `resultSummary` 非空（服务层把非空 summary 映射为 `hasResult=true`）；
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

当前结果：**67/67 PASS**，编译参数 `-std=c++17 -Wall -Wextra -Werror`。

OHOS 构建树验证（WSL，`/root/oh`）：

```bash
# x86_64
ninja -w dupbuild=warn -C out/qemu-x86_64-linux shuyuan/lingzhong/liblingzhong_service.z.so

# LoongArch64（3A6000 目标）
ninja -w dupbuild=warn -C out/ls3a5000 shuyuan/lingzhong/liblingzhong_service.z.so
```

两条均链接通过；`shuyuan_demo_client`、`shuyuan_closure_client` 与 `shuyuan_status` 在 x86_64 下也重新链接通过。`-w dupbuild=warn` 是绕过构建树里既有的 `access_token/permission_definition_check.stamp` 重复规则，不是本项目引入。

QEMU 运行（x86_64，`system_P.img`）：

- `shuyuan_demo_test` exit code 0：旧全链路在新服务上跑通；
- `shuyuan_closure_test` exit code 0：raw IPC 客户端验证 `ATTACH_TASK`、`GET_TASK_VERSION`、`TRANSITION_TASK` 的完整路径，最终 `version=6`、`final=done`、`result="qemu closure result"`，并覆盖旧版本 CAS 冲突与同终态幂等；
- `shuyuan_closure_typed_test` exit code 0：类型化客户端用 `LingzhongClosureProxy` 走同一路径，证明旧接口代理和新 IPC 封装可共存。

接口库必须与客户端同批替换。实测只换令终层、不换灵台 `liblingtai_interfaces.z.so` 时，新 demo 会在 `GetBootStatus` 处崩溃；同批部署后恢复。

测试覆盖：

- 状态名、终态判定、允许/禁止转移；
- 创建幂等、版本号递增、错误版本冲突；
- 完整成功路径 `CREATED -> ... -> SUCCEEDED`；
- `Attach` 旧接口兼容、`CompleteLegacy` 逐条补状态、旧 `FinishTask` 幂等；
- 非法跳跃、终态覆盖、重复终态；
- `UNKNOWN` 缺截止时间、对账转 `FAILED`；
- `CANCELLED` 缺资源回执；
- 查询、空 ID、重置。

## 还没做的

- **已在 OHOS 构建树编译/链接，但未 QEMU 运行**：旧 `AttachTask/FinishTask` 走 `Attach/CompleteLegacy`，新 `TransitionTask/GetTaskVersion` IPC 已加；x86_64 与 LoongArch64 的 `liblingzhong_service.z.so` 均已链接通过，但 Parcel 运行时兼容与跨进程行为未实测。
- **没有持久化**：进程退出即丢；没有 WAL/恢复。
- **没有 TTL 扫描器**：`EXPIRED` 只能由调用方显式写入，还没有后台超时收口。
- **没有资源账本**：`resourceReceipt` 只是一个字符串，未校验真实释放。
- **没有对账器**：`UNKNOWN` 有截止时间字段，但没有后台任务扫描。
- **IPC 证据只做了字段序列化**：`TransitionTask` 已传结果摘要、错误码、资源回执、审计序号和对账截止时间，但没有跨进程集成测试，Parcel 运行时兼容未验证。

## 下一步接线

1. 给 `ILingzhongService::FinishTask` 增加 `expectedVersion` 与目标终态参数；旧接口保留兼容层。
2. `AttachTask` 用 `TaskLedger::Create` 建 `CREATED`，再显式转 `ADMITTED`。
3. `FinishTask` 改为 `Transition`，把 `result` 摘要、错误码、资源回执填入 `TaskEvidence`。
4. 加 TTL 扫描器：`EXECUTING/VERIFYING` 超时转 `EXPIRED` 或 `UNKNOWN`。
5. 状态账本落 WAL/文件，启动恢复；再接 `通政` 死信与 `造梁` 资源账本。
6. 接服务前先补主机测试：旧 demo 的成功路径必须仍然通过。
