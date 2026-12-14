# 证据：灵台派发预占（TOCTOU 收口）2026-12-14

## 这轮解决了什么

上一轮落地的灵台 PENDING 锁有一个明确边界：知止把任务置为 `pending_approval`，
和鸣**先查状态、再派发**，是两次独立 IPC，中间存在 TOCTOU 窗口——查的时候状态是
可派发，真正的派发发生在状态被改成 `pending_approval` 之后。

本轮把“检查派发资格”和“标记已派发”压进灵台同一把互斥锁：

- `ILingtaiService` **尾部**追加 `BeginDispatch` / `AbortDispatch`（消息码 9 / 10），
  不插入既有槽位，旧二进制不会虚表错位。
- 和鸣不再有“状态查询”这一步；`DispatchPlan` / `DispatchPlanWithApproval` 都改为
  先本地分配 `collabId` 占位，再向灵台做原子预占，预占失败就撤回占位。
- 预占判定（严格 fail-closed）：任务不存在 `-2`；`pending_approval` `-4`；终态
  `-7`；已派发给**同一** `collabId` 返回 `0`（同一请求重试幂等）；已派发给**其他**
  `collabId` 返回 `-7`（一任务双派发）。
- 只有特权身份（root / system）能调 `BeginDispatch` / `AbortDispatch`；普通应用
  不能自己把任务标成已派发，也不能替别人撤预占。

## 本轮新增的设备侧断言（全部 ok）

| 断言 | 结果 | 含义 |
| --- | --- | --- |
| `structured_pending_dispatch_denied` | `ok`（`-4`） | 审批中派发被拒，且现在由灵台锁内判定 |
| `dispatch_reserve_ok` | `ok`（`0`） | 预占成功 |
| `dispatch_double_reserve_denied` | `ok`（`-7`） | 同一任务换 collabId 再预占被拒 |
| `dispatch_wrong_abort_denied` | `ok`（`-7`） | 拿错 collabId 回滚被拒，撤不掉别人的预占 |
| `dispatch_abort_ok` | `ok`（`0`） | 匹配回滚成功，任务回到可派发状态 |
| `structured_post_approval_dispatch_ok` | `ok`（`0` / `C-3005`） | 审批消费后可正常派发 |
| `structured_redispatch_denied` | `ok`（`-7`） | 预占落下后不能再派发到第二个协作实例 |

## 运行环境

- system 镜像：`system_dispatch_atomic14.img`，104,857,600 B，SHA-256 `96424bf6e8c65ce2bf8480219061ee5a1d1d0456cbbd100911b9188d815f14ea`
  - 从 `system_pending_lock12.img` 复制后，用 `scripts/qemu-inject-shuyuan.sh` 注入 7 个产物；
    每个产物写完后 `dump` 回读并 `cmp` 逐字节比对，不接受“命令返回 0”。
- userdata：`userdata_dispatch_atomic20.img`，104,857,600 B
  - 运行前 SHA-256 `cc44db6ec63a446077784cba2a41b604c9c11d8cab8dc195acf00f9ce020630e`
  - 运行后 SHA-256 `aa223d5032735bc364ddf7bd4286a835e1be436443169c143dd18f464dd046a8`
- QEMU：`q35`、4 vCPU、2048 MiB、310 秒超时、`-no-reboot`；无 `Kernel panic`。

## 注入产物

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `liblingtai_service.z.so` | 57,560 B | `ac972922a1a371a88147da41922d97090f3148ec3f6a76e600e03e02eacc90bc` |
| `liblingtai_interfaces.z.so` | 27,336 B | `f2457ca9d775f52435bdab25010d568f226bd1f7a507cfe7f7f29f86d4c9e783` |
| `libheming_service.z.so` | 58,520 B | `4bfd827593ea9267e4c5ab1a444cd1da2cd3b6bf52780c590b4ed127e08cb434` |
| `libheming_interfaces.z.so` | 21,544 B | `2be023600c7e8dc74569a7539ce73ea85d74fae211475ae31cbc8ff1212a1fc5` |
| `shuyuan_status` | 97,216 B | `e7e847b1a56860bc42440bd8b9f002751e534205e0f5d11caee1ce6c0914268a` |
| `shuyuan_baigong` | 51,816 B | `66d144f65c4662dc377556cf9c91fb5353c0e1258487d81719d8fcecd4690b20` |
| `shuyuan_closure_typed_client` | 30,224 B | `fb61757b7cc15a5bff52d674ef7cea6d74cadee0b487f93f30f924bc22033060` |

## 本轮设备任务与凭证

- 结构化审批任务：`T-1797236774193692-182-1`，凭证 `apr_df49e21926817a9e`，消费后派发 `C-3005`。
- 跨属主探针任务：`T-1797237127774689-182-3`；v2 审批派发 `C-3006`。
- 百工任务：`T-1797237127901443-182-4`，`collab=C-3002`，`failed=0`，`result=PASS`。

## 服务退出码

`shuyuan_baigong` 0、`shuyuan_owner_root` 0、`shuyuan_owner_system` 0、`shuyuan_approver` 0、
`shuyuan_closure_typed_test` 0、`shuyuan_guard_test` 0、`shuyuan_demo_test` 0。

`shuyuan_closure_test`（旧版 `closure_test_client`，uid 1100）退出码 10，**上一轮基线
`qemu-pending-lock6.log` 同样是 10**，不是本轮回退；它是未做 SA 就绪重试的旧客户端，
本轮没有改动它，也没有把它算作通过项。

## 文件清单

| 文件 | 内容 |
| --- | --- |
| `qemu-dispatch-atomic.log` | 本轮完整串口日志 |
| `structured-request.log` | system 申请、自批被拒、审批中派发被拒 |
| `structured-approve.log` | root 批准、root 替 system 消费被拒 |
| `structured-consume.log` | system 消费、读取摘要、预占/回滚/双派发/重放断言 |
| `cross-owner-probe.log` | CR-005 无凭证跨属主派发/收口负向 |
| `v2-probe.log` | CR-010 十项 + V2 派发/收口 + TTL 过期负向 |
| `guard.log` | guard 25 项（含并发与属主隔离） |
| `baigong-result.log` | 百工 `file.read` 受治理闭环全套断言 |
| `owner-root.log` / `owner-system.log` | 三段式编排脚本退出码 |
| `cross-dispatch-diag.log` | 跨属主脚本调度诊断 |

`SHA256SUMS` 覆盖除自身外的全部日志，可用 `sha256sum -c SHA256SUMS` 复核。

## 仍未覆盖（不要当成已解决）

- 审批消费（知止）与派发预占（灵台）仍是**两次跨 SA 调用**：凭证先被一次性消费，
  再去做预占。预占若失败，凭证已作废（fail-closed，不会误放行），但没有跨 SA 事务回滚。
- `AbortDispatch` 目前只有 `shuyuan_status` 探针在用；和鸣侧“预占成功后本地占位失败”
  这条路径不会触发回滚（`std::map` 插入失败即进程级异常）。
- 预占状态只在内存，重启后任务表清空；没有持久化状态机。
- 未申请审批的普通 `pending` 任务仍可直接派发；能力声明/白名单仍未实现。
- 仍是 QEMU x86_64，不是 3A6000 真机；未做掉电/内核崩溃复现。