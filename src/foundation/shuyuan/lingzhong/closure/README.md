# 令终任务闭环核心（P1）

这是 `27-全链路闭环工程约束.md` 的落代码件：**可独立编译、可跑状态机用例、带追加式 WAL 和后台 TTL 扫描的任务账本**。

它现在证明十三件事：

1. 状态只能沿转移表走，`CREATED` 不能直接跳 `SUCCEEDED`；
2. 终态唯一且不可变，重复写同一终态幂等，写不同终态冲突；
3. 每次转移带 `expectedVersion` 做 CAS，旧版本不能覆盖新状态；
4. `UNKNOWN` 必须带对账截止时间；超时后由 `ReconcileUnknown` 收口为 `FAILED/RECONCILE_TIMEOUT`；
5. 任务可设 `deadlineEpoch`，`ExpireOverdue` 把过期非终态任务收口为 `EXPIRED/TTL_EXPIRED`；
6. 每次成功变更先追加一条带 FNV-1a 校验的记录并 `fsync`；写失败回滚内存，重启时重放 WAL；
7. `DEAD_LETTERED` 是终态，`ListDeadLetters` 可列出死信任务；
8. 资源租约按 `taskId + resourceId` 累加登记，超量释放冲突，全量释放返回回执，任务终态自动清退；资源账本支持可选追加式 WAL，重启可重放；
9. 资源 WAL 追加后超过 4 MiB 时按当前租约生成快照并原子替换，避免只增不减；临时写/fsync/rename 失败保留旧 WAL，父目录 fsync 失败则新快照已替换；
10. 任务 WAL 追加后超过 4 MiB 时按当前任务记录生成快照并原子替换，历史版本被收敛；压缩前把当前 WAL 复制为 `.archive.1`，旧归档顺移，最多保留两代，归档不参与启动重放；临时写/fsync/rename 失败保留旧 WAL，父目录 fsync 失败则新快照已替换；
11. 主机侧用 `LD_PRELOAD` 对追加部分写、追加 `fsync`、压缩临时文件 `fsync`、`rename`、父目录 `fsync` 注入故障；失败后不留下半行，旧 WAL 或新快照的可见性有断言；
12. 任务归档在 QEMU ext4 上实际生成：4,480,759 B 预置 WAL 压缩后主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在。
13. `ReadArchive` 可只读校验归档；`RestoreWalFile` 可在服务停止后校验归档、保留旧主 WAL 备份、原子替换并重开重放，损坏归档/缺代不会改主 WAL。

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
- 写路径：先改内存，再 `write + fsync`；失败时把记录回滚到变更前，返回 `SHUYUAN_ERR_IO`。崩溃留下的半行会在重放时先截断，避免后续追加接在半行后面；完整行损坏则 `OpenWal` 失败关闭。`Attach` 对新任务先追加 `CREATED`，若随后 `ADMITTED` 追加失败，保留已落盘的 `CREATED v1` 在内存中并返回 IO；调用方重试时从 `CREATED→ADMITTED` 继续，不会再次追加 `CREATED v1` 导致重放版本不单调。
- 快照压缩的 `rename` 成功后还会 `fsync` 父目录；父目录 `fsync` 失败时 `Compact()` 返回 `SHUYUAN_ERR_IO`，但新快照已经替换旧 WAL，调用方不能按“旧 WAL 不变”处理，应重新打开账本并重试。
- 主机测试的故障注入不进入生产库：`tests/wal_fault_inject.c` 只在 `LD_PRELOAD` 下拦截 `write/fsync/rename`，对目标 WAL 或 `.compact` 文件注入一次失败；`tests/wal_fault_test.cpp` 分别验证部分写、追加 `fsync`、压缩临时文件 `fsync`、`rename`、父目录 `fsync` 的返回码和重开结果。
- 任务 WAL 仍是单文件主账本；追加后超过 4 MiB 时按当前任务记录生成快照并原子替换，历史版本被收敛；压缩前保留 `.archive.1`/`.archive.2` 两代独立副本，归档不参与启动重放。`ReadArchive(generation, out)` 可只读校验并解析归档，缺代返回 `SHUYUAN_ERR_NOT_FOUND`、代数越界返回 `SHUYUAN_ERR_INVALID_PARAM`、校验失败返回 IO；测试会把 `.archive.1` 复制为 `.recovered` 后用新账本重放，验证归档可作为恢复源。`RestoreWalFile(walPath, generation, backupPath, restoredCount)` 提供离线恢复：校验归档、复验临时文件、用 `link` 保留旧主 WAL 的 `.corrupt.<epoch>.<pid>` 备份、`rename` 原子替换并 `fsync` 父目录；主 WAL 不存在时允许直接恢复；备份依赖同目录硬链接，不支持时返回 IO 且不碰主 WAL。该接口不自动在服务启动时调用，调用前必须停止服务/关闭账本。资源 WAL 同样在超过 4 MiB 时按当前租约生成快照并原子替换，避免长期只增不减。
- 资源账本 WAL 使用 `SHUYR1` 记录族：`A` = Acquire、`R` = Release、`X` = ReleaseAll；同样带 FNV-1a 校验，重启时按顺序重放；崩溃留下的半行会被截断，避免后续追加接在半行后面。`ReleaseAll` 写失败返回 `SHUYUAN_ERR_IO` 并回滚内存，不再静默当成“已释放”。
- WAL 路径信任（D1072 / CR-045）：`OpenWal` / `CompactLocked` / `CopyFileContents`（in + out）/ `ValidateWalFile` 的每次 `open` 都带 `O_NOFOLLOW`，打开后再用 `FdIsTrustedWalFile(fd)`（`fstat`：`S_ISREG`、`st_uid == geteuid()`、组 / 其他不可写、`st_nlink == 1`）复核；任一不满足 fail-closed（close 后返回 `SHUYUAN_ERR_IO` / false），拒绝分支不截断、不写、不 `unlink` 对方路径（属主不符的 `.compact` 只让压缩失败）。原因：`lingzhong_service` 以 root 运行而首选 WAL 目录 `/data/shuyuan` 是 0775 `system:system`，旧实现裸 `open()` 会跟随 system 预置的符号链接（`LoadLocked` 的 `ftruncate` / `.compact` 的 `O_TRUNC` 落到任意 root 文件），也会回放 system 预置的「合法 WAL」普通文件。主机验证见 `d1072_verify.sh`（106 PASS / 0 FAIL）。

## 资源账本

- `ResourceLedger` 按 `taskId + resourceId` 累加登记，支持部分释放、全量释放；超量释放返回 `SHUYUAN_ERR_CONFLICT`，未知租约返回 `SHUYUAN_ERR_NOT_FOUND`。
- 回执格式：单资源 `released:<taskId>:<resourceId>:<units>@<epoch>`；全量 `released-all:<taskId>:<total>@<epoch>`。
- 令终服务通过 IPC 9/10/11 暴露 `AcquireResource/ReleaseResource/GetResourceUnits`；任务进入终态、TTL 过期或 `UNKNOWN` 对账超时时自动 `ReleaseAll`，终态后的新租约请求被拒绝。
- 资源账本默认由令终服务尝试 `/data/shuyuan/resource.wal` 等路径；打开失败则降级为内存账本。类库支持 `Acquire/Release/ReleaseAll` 的 WAL 重放、`Reset` 截断、崩溃半行截断和损坏完整记录拒绝。任务/资源账本的 `OpenWal("")` 或打开失败都会关闭旧 WAL 并清空旧内存记录与 `WalPath()`，避免残留上一个 WAL 的状态。
- 已完成 QEMU 单探针跨重启：首次借 7 单位 `gpu-mem`，服务重启后从 `resource.wal` 重放，typed 客户端读回 7 并显式释放；启动对账已用 QEMU fixture 验证任务终态残留与任务账本中已不存在的孤儿租约都会写出 `X`；周期对账代码已接，未单独注入验证；已完成 WAL syscall 级故障注入（部分写、追加 `fsync`、压缩 `fsync`、`rename`、父目录 `fsync`）与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败注入，但真实掉电/内核崩溃仍未做。因此当前只能说“干净重启、单探针跨重启、启动/周期对账与 WAL 路径级故障可恢复”，不能说“任意掉电场景已闭环”。

## 构建与测试

在 WSL / Linux 下：

```bash
cd src/foundation/shuyuan/lingzhong/closure
bash tests/run_host_tests.sh
```

当前结果：**202/202 PASS**，外加 19 个 WAL 故障注入模式、154 项检查全 PASS；编译参数 `-std=c++17 -Wall -Wextra -Werror`。

覆盖：状态名/终态、转移表、创建幂等、CAS、完整成功路径、终态幂等与覆盖冲突、`UNKNOWN` 截止校验与对账超时、取消回执、TTL 过期、`SetDeadline` 版本失效、死信列表、任务 WAL 写入/关闭/重放/快照压缩/重开/空账本、任务 WAL 半行尾截断后继续追加与重开恢复、任务/资源 `OpenWal("")` 及打开失败清空旧状态、资源借入/累加/部分释放/超量冲突/全量释放/回执格式、资源 WAL 写入/重放/截断/半行尾恢复/损坏拒绝、资源 WAL 快照压缩/重开/空账本；WAL 故障注入覆盖任务/资源的追加部分写、追加 `fsync`、压缩临时文件 `fsync`、`rename`、父目录 `fsync`，以及任务归档、归档轮转、归档复制失败、`ReadArchive` 缺代/越界、复制归档后重放、`RestoreWalFile` 损坏主 WAL 恢复/备份/缺代/损坏归档拒绝/主 WAL 缺失恢复、`Attach` 压缩窗口失败后重试/重放（`task_attach_compact_crash` 12 项）与短 WAL 非压缩路径提交失败重试（`task_attach_retry_fsync_after_one` 4 项）。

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
- `/root/oh/qemu_Z2.log`（父目录 `fsync` 新库回归，`system_Z`/`userdata_Z`）：全新 userdata 上 demo/closure/typed/guard 四条均 `exit code : 0`，guard 12 项全 `ok`、`guard_rc=0`；运行后 `closure.wal` 5,353 B、`resource.wal` 701 B。
- `/root/oh/qemu_Z3.log` / `closure_Z3_after.wal`（压缩路径回归，`system_Z`/`userdata_W2`）：预置 `T-BIG` 45,365 条、4,616,124 B；typed 首次追加越过 4 MiB 后最终 `closure.wal` 5,329 B、36 条，`T-BIG` 仍为 version=45365；demo/closure/typed/guard 四条均 `exit code : 0`，guard 12 项全 `ok`。这说明新库在 QEMU ext4 上实际执行了压缩并收缩 WAL；父目录 `fsync` 的返回值未在 QEMU 单独观测，失败语义由主机注入验证。
- `/root/oh/qemu_Zarch_final.log`（任务归档，`system_Zarch`/`userdata_Zarch`）：预置 4,480,759 B 任务 WAL（45,365 条 `T-BIG` 加 6 条重启探针记录）；typed 追加越过 4 MiB 后，主 `closure.wal` 4,806 B、`closure.wal.archive.1` 4,480,885 B、`.archive.2` 不存在；demo/closure/typed/guard 四条均 `exit code : 0`。归档是压缩前主 WAL 的独立副本，不参与启动重放；该轮未做掉电/崩溃恢复演练。
- `/root/oh/qemu_Zrestore.log`（归档新库回归，`system_Zrestore`/`userdata_Zrestore`）：用含 `ReadArchive` 的新库复跑同一 4,480,759 B fixture；四条测试仍 `exit code : 0`，主 `closure.wal` 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在、`resource.wal` 1,402 B，与归档增量一致。QEMU 只验证归档路径未回归；恢复演练在主机侧完成：`ReadArchive` 校验归档，复制为 `.recovered` 后由新账本重放。

**运行中发现并修掉的真实缺陷**：灵台 `taskSeq_` 每次启动从 0 开始，重启后重新生成 `T-2001`，与 WAL 中旧任务撞 ID，令终按幂等返回旧终态，客户端拿到 version≠2。现改为 `taskId = T-<microseconds>-<pid>-<seq>`，跨重启唯一。

## 还没做的

- **资源账本已到“类库 WAL + 4 MiB 快照压缩 + 服务接线 + 单探针跨重启 + 启动对账（周期兜底）+ WAL 路径级故障注入”**：已有借还登记、超量冲突、回执、终态自动清退和可选 WAL；已完成 QEMU 单探针跨重启重放与释放，并用 fixture 验证终态残留/孤儿租约在启动对账时写出 `X`，`system_V` 启动压缩把 4,480,000 B 重写为空账本，typed 写入 7 条后 701 B；已完成追加部分写、追加/压缩 `fsync`、`rename`、父目录 `fsync` 与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败注入，以及 QEMU 压缩回归；仍未做真实掉电/内核崩溃、真实文件句柄/显存回收。
- **任务 WAL 已到“4 MiB 快照压缩 + 两代归档 + 路径级故障注入 + 离线恢复 API”**：`system_W` 把 45,365 条历史记录、4,480,029 B 收敛到 36 条、5,326 B，`T-BIG` 仍可读回；`system_Z`/`userdata_W2` 把 4,616,124 B 收敛到 5,329 B、36 条，`T-BIG` 仍为 version=45365；`system_Zarch`/`userdata_Zarch` 预置 4,480,759 B，压缩后主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在；`ReadArchive` 已做只读校验，`RestoreWalFile` 已做损坏主 WAL 的离线替换与备份；仍未做真实掉电/内核崩溃与服务级自动恢复；资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败已由主机注入覆盖。
- **没有通政消息总线**：没有 ACK/重试/毒消息隔离；`ListDeadLetters` 只是状态查询，不是可重放队列。
- **没有审计落盘/WORM**：任务 WAL 不是审计链，审批记录也未持久化。
- **没有完整 typed 业务编排**：typed 客户端覆盖 `Attach -> PLANNING -> EXECUTING -> VERIFYING -> SUCCEEDED`、TTL、UNKNOWN 对账和 WAL 探针，但没有接知止审批、百工执行回执、和鸣结果校验。
- **没有 3A6000 真机/QEMU LoongArch 运行验证**：LoongArch 只到编译链接。
