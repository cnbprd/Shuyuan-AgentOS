# 令终任务闭环核心（P1）

这是 `27-全链路闭环工程约束.md` 的落代码件：**可独立编译、可跑状态机用例、带追加式 WAL 和后台 TTL 扫描的任务账本**。

它现在证明十件事：

1. 状态只能沿转移表走，`CREATED` 不能直接跳 `SUCCEEDED`；
2. 终态唯一且不可变，重复写同一终态幂等，写不同终态冲突；
3. 每次转移带 `expectedVersion` 做 CAS，旧版本不能覆盖新状态；
4. `UNKNOWN` 必须带对账截止时间；超时后由 `ReconcileUnknown` 收口为 `FAILED/RECONCILE_TIMEOUT`；
5. 任务可设 `deadlineEpoch`，`ExpireOverdue` 把过期非终态任务收口为 `EXPIRED/TTL_EXPIRED`；
6. 每次成功变更先追加一条带 FNV-1a 校验的记录并 `fsync`；写失败回滚内存，重启时重放 WAL；
7. `DEAD_LETTERED` 是终态，`ListDeadLetters` 可列出死信任务；
8. 资源租约按 `taskId + resourceId` 累加登记，超量释放冲突，全量释放返回回执，任务终态自动清退；资源账本支持可选追加式 WAL，重启可重放；
9. 资源 WAL 追加后超过 4 MiB 时按当前租约生成快照并原子替换，避免只增不减；失败保留旧 WAL；
10. 任务 WAL 追加后超过 4 MiB 时按当前任务记录生成快照并原子替换，历史版本被收敛；失败保留旧 WAL。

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

## WAL 与恢复

- 默认服务路径：`/data/shuyuan/closure.wal`，启动时自动重放；`/data/service/el1/public/...` 与 `/data/local/tmp/...` 是回退路径。
- 每行格式：`SHUY1 + 15 个十六进制字段 + FNV-1a 校验`；同一 `taskId` 以最后一条有效记录为准。
- 写路径：先改内存，再 `write + fsync`；失败时把记录回滚到变更前，返回 `SHUYUAN_ERR_IO`。崩溃留下的半行会被忽略，完整行损坏则 `OpenWal` 失败关闭。
- 任务 WAL 仍是单文件；追加后超过 4 MiB 时按当前任务记录生成快照并原子替换，历史版本被收敛；无历史归档/轮转。资源 WAL 同样在超过 4 MiB 时按当前租约生成快照并原子替换，避免长期只增不减。
- 资源账本 WAL 使用 `SHUYR1` 记录族：`A` = Acquire、`R` = Release、`X` = ReleaseAll；同样带 FNV-1a 校验，重启时按顺序重放；崩溃留下的半行会被截断，避免后续追加接在半行后面。`ReleaseAll` 写失败返回 `SHUYUAN_ERR_IO` 并回滚内存，不再静默当成“已释放”。

## 资源账本

- `ResourceLedger` 按 `taskId + resourceId` 累加登记，支持部分释放、全量释放；超量释放返回 `SHUYUAN_ERR_CONFLICT`，未知租约返回 `SHUYUAN_ERR_NOT_FOUND`。
- 回执格式：单资源 `released:<taskId>:<resourceId>:<units>@<epoch>`；全量 `released-all:<taskId>:<total>@<epoch>`。
- 令终服务通过 IPC 9/10/11 暴露 `AcquireResource/ReleaseResource/GetResourceUnits`；任务进入终态、TTL 过期或 `UNKNOWN` 对账超时时自动 `ReleaseAll`，终态后的新租约请求被拒绝。
- 资源账本默认由令终服务尝试 `/data/shuyuan/resource.wal` 等路径；打开失败则降级为内存账本。类库支持 `Acquire/Release/ReleaseAll` 的 WAL 重放、`Reset` 截断、崩溃半行截断和损坏完整记录拒绝。
- 已完成 QEMU 单探针跨重启：首次借 7 单位 `gpu-mem`，服务重启后从 `resource.wal` 重放，typed 客户端读回 7 并显式释放；启动对账已用 QEMU fixture 验证任务终态残留与任务账本中已不存在的孤儿租约都会写出 `X`；周期对账代码已接，未单独注入验证；仍未完成掉电/半写对账、`ReleaseAll` 写失败的真实故障注入。因此当前只能说“干净重启、单探针跨重启与启动/周期对账可恢复”，不能说“任意掉电场景已闭环”。

## 构建与测试

在 WSL / Linux 下：

```bash
cd src/foundation/shuyuan/lingzhong/closure
bash tests/run_host_tests.sh
```

当前结果：**182/182 PASS**，编译参数 `-std=c++17 -Wall -Wextra -Werror`。

覆盖：状态名/终态、转移表、创建幂等、CAS、完整成功路径、终态幂等与覆盖冲突、`UNKNOWN` 截止校验与对账超时、取消回执、TTL 过期、`SetDeadline` 版本失效、死信列表、任务 WAL 写入/关闭/重放/快照压缩/重开/空账本、资源借入/累加/部分释放/超量冲突/全量释放/回执格式、资源 WAL 写入/重放/截断/半行尾恢复/损坏拒绝、资源 WAL 快照压缩/重开/空账本。

OHOS 构建树验证（WSL，`/root/oh`）：

```bash
# x86_64
ninja -w dupbuild=warn -C out/qemu-x86_64-linux \
  shuyuan/lingzhong/liblingzhong_service.z.so \
  shuyuan/lingzhong/liblingzhong_interfaces.z.so \
  shuyuan/shuyuan_demo_client/shuyuan_closure_typed_client

# LoongArch64（3A6000 目标）
ninja -w dupbuild=warn -C out/qemu-loongarch64-linux \
  shuyuan/lingzhong/liblingzhong_service.z.so \
  shuyuan/lingzhong/liblingzhong_interfaces.z.so \
  shuyuan/shuyuan_demo_client/shuyuan_closure_typed_client
```

`-w dupbuild=warn` 是绕过构建树里既有的 `access_token/permission_definition_check.stamp` 重复规则，不是本项目引入。

## QEMU 运行证据（x86_64）

镜像：`system_Q.img` + `userdata_Q.img`（WAL/TTL 版本），以及 `system_S.img` + `userdata_S.img`（资源/TTL 清退最终版本），q35、2 CPU、2 GB。串口日志：

- `/root/oh/qemu_Q1.log`（首次启动）：`shuyuan_demo_test`、`shuyuan_closure_test`、`shuyuan_closure_typed_test` 均 `exit code : 0`；typed 客户端创建固定探针任务 `qemu-wal-persist` 到 `EXECUTING`，并写 `/data/qemu_wal_probe.marker`。
- `/root/oh/qemu_Q2.log`（同一 userdata 二次启动）：三条仍全部 `exit code : 0`；typed 客户端读到 `qemu-wal-persist` 的 `version=4 / executing`，证明 WAL 跨 QEMU 重启重放成功。
- 首次启动后 `userdata_Q.img` 内 `/shuyuan/closure.wal` 已生成；两次启动后为 8,470 B、56 条记录，`qemu-wal-persist` 的 `EXECUTING(v4)` 记录可解析。
- typed 客户端同时验证：TTL 1 秒后任务自动 `expired`；`UNKNOWN` 对账 1 秒后自动 `failed`。
- `/root/oh/qemu_S1.log`（资源账本最终版本，`system_S.img`）：typed 客户端在主任务进入 `SUCCEEDED` 前借 16 单位 `gpu-mem`，终态后读回 0，证明终态自动清退；另建 TTL 任务借 4 单位 `cpu-core`，显式释放并校验回执和余额归零；再建一个持有 8 单位 `gpu-mem` 的 TTL 任务，到期收口为 `expired` 后余额自动归零，证明扫描线程不会留下孤儿租约。三条测试均 `exit code : 0`。
- `/root/oh/qemu_U.log`（启动对账 fixture，`system_U`/`userdata_U`）：任务账本中 `T-TERM` 为 `SUCCEEDED` 且持有 5 单位 `gpu-mem`，`T-ORPHAN` 无任务记录且持有 3 单位 `cpu-core`；启动后 `resource.wal` 写出两条 `X`，typed 客户端 `exit code : 0`。
- `/root/oh/qemu_V.log`（资源 WAL 压缩 fixture，`system_V`/`userdata_V`）：预置 70,000 条 `A`、4,480,000 B 的孤儿 WAL；启动对账追加 `X` 后越过 4 MiB 阈值，按空账本重写并原子替换；typed 客户端随后写入 7 条，最终 `resource.wal` 701 B；typed 客户端 `exit code : 0`。
- `/root/oh/qemu_W3.log`（任务 WAL 压缩 fixture，`system_W`/`userdata_W`）：预置 `T-BIG` 的 45,365 条历史记录、4,480,029 B；服务加载后由 typed 客户端首次追加越过 4 MiB 阈值，按当前任务记录重写并原子替换，最终 `closure.wal` 5,326 B、36 条；`T-BIG` 仍在，version=45365；三条测试均 `exit code : 0`。证据 `/root/oh/closure_W3_after.wal`（本地测试产物，未入库）。

**运行中发现并修掉的真实缺陷**：灵台 `taskSeq_` 每次启动从 0 开始，重启后重新生成 `T-2001`，与 WAL 中旧任务撞 ID，令终按幂等返回旧终态，客户端拿到 version≠2。现改为 `taskId = T-<microseconds>-<pid>-<seq>`，跨重启唯一。

## 还没做的

- **资源账本已到“类库 WAL + 4 MiB 快照压缩 + 服务接线 + 单探针跨重启 + 启动对账（周期兜底）”**：已有借还登记、超量冲突、回执、终态自动清退和可选 WAL；已完成 QEMU 单探针跨重启重放与释放，并用 fixture 验证终态残留/孤儿租约在启动对账时写出 `X`，`system_V` 启动压缩把 4,480,000 B 重写为空账本，typed 写入 7 条后 701 B；仍未做掉电/半写对账、`ReleaseAll` 写失败的真实故障注入、真实文件句柄/显存回收。
- **任务 WAL 已到“4 MiB 快照压缩”**：`system_W` 把 45,365 条历史记录、4,480,029 B 收敛到 36 条、5,326 B，`T-BIG` 仍可读回；但仍无历史归档/轮转、掉电/半写对账和 `ReleaseAll` 写失败故障注入。
- **没有通政消息总线**：没有 ACK/重试/毒消息隔离；`ListDeadLetters` 只是状态查询，不是可重放队列。
- **没有审计落盘/WORM**：任务 WAL 不是审计链，审批记录也未持久化。
- **没有完整 typed 业务编排**：typed 客户端覆盖 `Attach -> PLANNING -> EXECUTING -> VERIFYING -> SUCCEEDED`、TTL、UNKNOWN 对账和 WAL 探针，但没有接知止审批、百工执行回执、和鸣结果校验。
- **没有 3A6000 真机/QEMU LoongArch 运行验证**：LoongArch 只到编译链接。
