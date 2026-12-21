# 枢元 AgentOS · 安全模型与验收基线

- 状态：草案 v0.1
- 日期：2026-12-13
- 适用：`src/foundation/shuyuan` 五层 SA、P0 安全核心、令终任务/资源账本；QEMU x86_64 与目标 3A6000
- 关系：`26-安全威胁模型与免疫架构.md` 定义威胁与目标态；本文定义**当前代码可验收的边界**；`17-漏洞与Bug审计.md` 记录缺陷；`27-全链路闭环工程约束.md` 记录工程闭环约束。

> **结论先行：当前不是“系统级不可绕过”，而是“系统内 SA IPC 的属主/边界校验 + 可测的 fail-closed”。**
>
> `root` / `system` 仍是受信管理面，不是租户隔离；LAN/多租户池尚未实现；审计仍在内存；`task.*` 已 fail-closed 到 PENDING，审批 IPC（申请/确认/消费）已在代码中打通，**和鸣派发与令终收口已接入带凭证放行（V2，CR-005 已在 QEMU 验证）**；令终的 `AttachTask` / `SetTaskDeadline` / `TransitionTask` 已在 CR11 接到统一网关（特权跨属主无凭证 `-4`，持凭证放行，QEMU 十项 CR-010 断言全 `ok`）；资源借入/释放对特权跨属主改为 fail-closed，但尚无带凭证变体。**已落第一版灵台 PENDING 锁**：知止在 `PENDING` 回写 `pending_approval`，只有持凭证消费后的 `ALLOW` 回写 `approved`（公开 `file.read` 的 `ALLOW` 不落 `approved`），和鸣派发前拒绝 `pending_approval`，QEMU `structured_pending_dispatch_denied` / `structured_post_approval_dispatch_ok` 均 `ok`，**并用灵台 `BeginDispatch` / `AbortDispatch` 把“查状态→派发”的 TOCTOU 窗口关掉**：判定与置位压进灵台同一把锁，`dispatch_reserve_ok` / `dispatch_double_reserve_denied` / `dispatch_wrong_abort_denied` / `dispatch_abort_ok` / `structured_redispatch_denied` 均 `ok`，和鸣不再自己判断派发资格。**仍未落地**：完整灵台状态机（合法状态转移表、能力声明/白名单）、审批 UI、审批存储持久化、独立审批人 UID；TTL 300 秒过期已在 clean10 设备侧验证；降级伪造（`shell.exec` 伪装 `file.read`）已在百工设备探针跑通（`baigong_disguise_denied=ok`）。百工 `file.read` 闭环已在 QEMU 跑通（`result=PASS`）。另外，灵台未登记的“纯本地任务”对特权身份放行，是当前写动作网关的明确边界。任何“已经安全”“不可绕过”“多租户隔离”“审批已在所有执行路径强制执行”的表述，都超出本文件授权范围。

---

## 1. 暴露面裁决

| 暴露面 | 当前事实 | 目标态 | 判定 |
| :--- | :--- | :--- | :--- |
| 系统内 SA IPC（9901–9905） | SAMGR 注册，能发起 binder 调用的系统进程可按 SA ID 访问；服务端用 `IPCSkeleton::GetCallingUid()` 做粗粒度权限判断 | 保留为系统内控制面，逐方法做属主/参数/状态校验 | **当前主暴露面** |
| 测试客户端（uid 1000 / 2000） | `shuyuan_demo_client`、`shuyuan_status --guard` 在验证镜像中运行 | 仅测试镜像；产品镜像不默认安装 | 非产品面 |
| 未来 LAN / 多租户池 | 未实现；没有网关、没有 access token、没有租户标识 | 只能经认证网关暴露；不允许裸 SA IPC 过网；按租户隔离 WAL/任务/审计 | **未实现，禁止宣称** |
| UI / 语音 / 灵枢 | 未实现真实入口；当前只有概念与边界文档 | 所有高风险动作经知止审批，物理确认，审批绑定精确效果 | 未实现 |
| `/data/local/tmp` WAL 回退 | 真实存在：主路径失败后的最后回退，`0600` | 是否保留为产品路径未裁决 | **Unresolved** |

**暴露面结论：当前是 `system-local`，不是 `LAN-ready`。** 未来接入 LAN 池时，以下三条是硬门槛，缺一不可：

1. 认证网关终止外部连接，服务 SA 不直接监听网络；
2. 请求携带租户/主体标识，服务端不以调用方自报字段作为授权依据；
3. 每租户独立任务命名空间、WAL 目录、审计序列，禁止跨租户 taskId 复用。

---

## 2. 信任边界

### 2.1 受信面

- 内核、`init`、SAMGR、系统镜像；
- `root` / `system`：受信管理面，可跨属主操作；这是**已接受风险**，不是租户隔离；
- 只读系统分区与已签名/已校验的构建产物（当前构建可复现性仍未解决，见 `17`）。

### 2.2 非受信面

- 非特权应用 UID；
- 测试 UID 2000；
- 未来 LAN 客户端、第三方 Skill、网页/邮件/工具返回内容；
- 任何调用方自报的 `subject`、`allow:` / `deny:` 前缀、`callerUid` 字段。

### 2.3 当前明确的公开读面

`LingtaiService::GetTaskOwner` / `GetTaskStatus` 仍是公开读接口，未加属主校验。它们会泄露任务存在性、属主 UID 与状态；当前按“系统内元数据”接受，**不当作秘密数据边界**。若要收紧，必须单独立项，不能与任务结果读接口混为一谈。

---

## 3. 不变量（INV-1 … INV-8）

| ID | 不变量 | 强制点 | 当前证据 | 状态 |
| :--- | :--- | :--- | :--- | :--- |
| **INV-1** | 授权身份只能来自内核提供的调用方 UID，不能来自调用方自报字段 | `IPCSkeleton::GetCallingUid()`；`CheckTaskOwnership()`；`PreAuthorize` 服务端动词白名单 | guard：uid 2000 非属主读/写/派发全部 `-4`；`allow:rm-rf` 被动词白名单拒绝 | **部分成立**：旧 `PreAuthorize` 仍是字符串 + UID 占位，没有证书/能力令牌 |
| **INV-2** | 任务级读与写都必须校验属主；属主查询失败即 fail-closed | `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 走 `CheckTaskOwnership`；写动作（`AttachTask` / `SetTaskDeadline` / `TransitionTask` / `FinishTask` / 资源）统一走 `EnforceWriteOwnership` | guard 28 项（授权类 22 项 + 审批负向 3 项 + 审计入口 3 项）PASS；CR11 跨属主 `attach` / `deadline` 无凭证 `-4`、持凭证 `0`、重放 `-4` | **Lingzhong 任务读写与资源借入/查询/释放的属主负向已成立**；Lingtai 元数据读仍公开；灵台未登记任务对特权放行（见 INV-8 边界） |
| **INV-3** | `task.*` 不得仅凭 UID 自动放行；跨 Agent 派发/收口必须走 `agent.delegate` 审批，审批绑定精确效果且一次性 | `PolicyEngine`：`task.dispatch` / `task.finish` → `NEEDS_APPROVAL`；`LegacyPreAuthorizeBridge` 负责签发/确认/消费；服务层审批人固定 root；执行层（和鸣 `DispatchPlan`、令终 `FinishTask`）对特权跨属主 fail-closed `-4`；带凭证入口见 INV-8 | 知止安全核心 56/56；guard 28 项；CR08 审批五项；CR09 跨属主三项；CR10 V2 六项 | **执行点已接（白名单式）**：和鸣/令终两处有凭证才放行；灵台状态机未接；非白名单动词仍不经过敬止 |
| **INV-4** | 持久状态写入必须原子；半写/损坏必须 fail-closed；离线恢复必须停服务、备份旧主 WAL、不得静默覆盖 | `TaskLedger` / `ResourceLedger` WAL；`RestoreWalFile`：校验归档 → 临时文件复验 → 硬链接备份 → `rename` → 父目录 `fsync` | 主机 182/182、17 个 WAL 模式 138 项；`task_archive_restore_file` 20 项；恢复 API 导出 | **库级成立**；服务级自动恢复、真实掉电/崩溃恢复未做 |
| **INV-5** | 审计必须可验证、只追加、可追责；内存哈希链不能当持久证据 | `AuditChain`（SHA-256 前向哈希）+ `AuditLog` 落盘（2026-12-14，见 INV-12）；无 WORM、无外部锚定、无轮转；入口按 IPC 调用方 UID 盖章 | 知止安全核心 44/44；审计篡改可定位；QEMU：`baigong_audit_stamped=ok`，尾部读回 `uid:0 pid:135 ...`；三次启动回放：`audit_boot_seq` `0` → `55` → `-1`（篡改即拒） | **仍未成立**（可追责、可持久两项已成立；不可篡改/不可否认仍不成立）：无签名无 WORM，本地 root 可整链重写；不得宣称“不可篡改” |
| **INV-6** | 外部暴露面不得裸奔；LAN/多租户必须经认证网关与租户隔离 | 当前仅 SAMGR 系统内访问；无网络监听；无 access token | 代码中无 LAN 服务；`GetTaskOwner` 等仅系统内 | **当前 system-local 成立**；LAN 目标未实现 |
| **INV-7** | `root` / `system` 是受信管理面，不是租户边界；不得用“特权 UID 放行”冒充多租户隔离 | `IsPrivilegedUid()` 显式放行；文档标注 | guard 证明非特权被拒；未做 root 跨租户测试 | **已接受风险**；产品对外不得宣称租户隔离 |
| **INV-8** | 特权代他人执行必须持凭证：凭证绑定 `subject=uid:<caller>` 与精确动作（`dispatch:<planId>` / `finish:<taskId>` / `attach:<taskId>` / `deadline:<taskId>` / `transition:<taskId>`），一次性、非属主才需要 | `LingzhongService::EnforceWriteOwnership(taskId, verb, approvalId)` 统一网关；和鸣 `DispatchPlanWithApproval`、令终 `FinishTaskWithApproval` / `AttachTaskWithApproval` / `SetTaskDeadlineWithApproval` / `TransitionTaskWithApproval` → 敬止 `PreAuthorizeWithApproval`；`Approval.singleUse`；`ComputeEffectDigest` 覆盖 action 串 | CR10：派发/收口六项；CR11：`attach` 无凭证 `-4`、拿 attach 凭证改 T2 截止时间 `-4`、`attach` 持凭证 `0`、重放 `-4`、`deadline` 持凭证 `0`、重放 `-4`；`transition` 空凭证 `-4`、拿 transition 凭证打 T1 `-4`、持凭证 `0`（`PLANNING`）、重放 `-4`；十项全 `ok`；V2 六项仍 `ok` | **五个任务写动作成立**：属主本人不需要凭证；资源借入/释放只有 fail-closed，没有 `*WithApproval` 变体；灵台未登记（NOT_FOUND）的纯本地任务对特权身份放行；灵台状态机宏观拦截未接；TTL 过期已在 clean10 设备验证（`-4`），降级伪造设备侧未跑；`taskId` 仍是 `legacy-task-<uid>` 占位，任务绑定靠 action 串 |

| **INV-9** | 结构化工具调用必须绑定 `taskId + action + resource + argsDigest + dataLabel + provenance`；`provenance` 必须含 IPC caller UID；**任务属主必须与 caller UID 一致**；**未配置属主查询必须 fail-closed**；**审批人不得以自己的 UID 消费他人任务的凭证**；策略 `DENY` 不得被审批升级；凭证一次性、TTL 300 秒 | `JingzhiService::AuthorizeToolCall`（caller uid 来自 IPC）；`LegacyPreAuthorizeBridge::MakeToolCallRequest`（`uid:<caller>` 进 provenance）；`TaskOwnerLookup`（服务注入 `GetTaskOwner`；未注入即 `DENY`）；`Approve`（服务层仅 root）；`ComputeEffectDigest`；`ApprovalStore::Consume`；百工读取前按实际参数重算摘要 | host `73/73`（公开读、私有 PENDING、未确认、批准消费、重放、调用方 UID 错配、摘要错配、`shell.exec`、伪装、非法 label、任务属主缺失/错配/未接线）；QEMU owner4 百工 `result=PASS`，四组负向全 `ok`；QEMU owner10：system 申请 → root 批准 → system 消费 `ALLOW`，system 自批 `-4`，root 替 system 消费 `DENY task owner mismatch`，重放 `DENY`；owner10 同轮百工 `result=PASS`，`baigong_shell_denied` / `baigong_disguise_denied=ok`；QEMU owner11：`pending_approval` 时属主派发 `-4`，审批消费后派发 `0`，百工 `result=PASS`、typed/guard `exit 0`；QEMU dispatch-atomic：`BeginDispatch` 预占 `0`、双派发 `-7`、错配回滚 `-7`、匹配回滚 `0`、预占后重派 `-7`，派发资格判定已移入灵台锁内 | **接口、执行器与单级审批人分离成立**；审批人仍只有 root 一个 UID，无多级/双人/审批 UI/持久化；`subject` 是调用方名称而非强身份，但非特权在入口即被拒，自称只存在于 root/system 受信面内（CR-014 已收窄）；凭证仅内存；只覆盖 `file.read`，不是全局策略证明 |

| **INV-10** | 执行器在动资源前必须确认“本任务确实派发给了本协作实例”；派发关系与任务生命周期分开表达；已收口任务不得再执行 | `ILingtaiService::VerifyDispatch(taskId, collabId)`（`dispatchCollab` 匹配 + 未进终态）；`shuyuan_baigong::ExecuteRead` 固定顺序 `VerifyDispatch` → 知止授权 → 读取 | QEMU dispatch-verify：`baigong_undispatched_execute_denied`（`-7` stage=1）、`baigong_wrong_collab_denied`（`-7` stage=1）、`baigong_execute_allow`（错 collab 后仍读到 34 B `26a0da88...`）、`dispatch_verify_ok`（`0`）、`dispatch_verify_wrong_denied`（`-7`）全 `ok` | **百工这一个执行入口成立**；新增执行器必须同样接入，否则又是旁路；`collabId` 可猜，动作门槛仍靠知止；派发关系在内存 |

| **INV-11** | 审计记录的身份必须由服务端按 IPC 调用方 UID 盖章，调用方不得自带身份前缀；审计读回只对 root 开放 | `JingzhiService::Audit`（`uid:<uid> pid:<pid> <原文>`，`uid:` 前缀 → `-4`）；`GetAuditTail`（`-4` if caller != root，上限 64 条）；`LegacyPreAuthorizeBridge::AuditTail` | QEMU audit-stamp：`baigong_audit_stamped=ok`（尾部 `uid:0 pid:135 ...`）；guard（uid 2000）`audit_forged_uid_denied`（`-4`）、`audit_write_allowed`（`0`）、`audit_tail_non_root_denied`（`-4`），退出码 57/58/59 未触发、`exit 0` | **写入归属成立**；原文仍是自由文本（调用方可写任意内容，只是盖了自己的章）；取证价值受 INV-5 限制 |

| **INV-12** | 审计链必须落盘并在启动时校验回放；**审计不可信时授权必须 fail-closed**（宁可全拒，不可无记录地放行） | `AuditLog`（`O_APPEND|O_CREAT|O_WRONLY` 0600，每条 `fdatasync`）；`SerializeAuditRecord`/`ParseAuditRecord`（14 字段十六进制、`\t` 单行）；`AuditChain::Restore`（先 `VerifyRecords` 再替换）；`ConfigureAuditLog`（不存在=全新设备清链；校验失败=`auditFaulty_`，不覆盖原文件）；`auditFaulty_` → `PreAuthorize`/`RequestApproval`/`PreAuthorizeWithApproval`/`AuthorizeToolCall` 一律 `DENY reason="audit log unavailable"` | host `89/89`（含 `TestAuditPersistence` 15 项：落盘行数与内存一致、最后一行是原文记录、回放后链仍有效且仍可授权、回放后继续追加、篡改一个字节即 `faulty` 且拒授权、路径不可写即 `faulty` 且拒授权）；QEMU 三次启动（同一 `system_audit_persist19.img`）：boot1 `audit_boot_seq=0` + 百工 19/19 `ok` + 55 条落盘；boot2 回填 boot1 文件后 `audit_boot_seq=55` + 19/19 `ok` + 续到 110 条；boot3 改 1 字节后 `audit_boot_seq=-1`、首条授权 `ret=-4 v=1 reason=audit log unavailable`、`result=FAIL`（预期），且篡改文件 `sha256` 未变 | **重启不丢 + 不可信即拒成立**；**不声明不可伪造**：无签名、无 WORM、无外部锚定，本地 root 可整链重算重写；`fdatasync` 不覆盖目录项，异常掉电可能截断最后一条（`Load` 只容忍最后一行无换行） |

| **INV-13** | 审计写入必须**有界且限速**：单条上限、段上限与单档轮转、每 uid 配额；超限必须显式拒绝，不得静默丢弃 | `AuditLog`（`kDefaultMaxBytes = 4 MiB`、`bytes_` 由 `fstat` 初始化、`Append` 超限先 `Rotate()`：`unlink .1`→`rename`→重开，磁盘上界 `2 × maxBytes`；单条超上限不轮转，避免死循环）；`LoadBoundary()`（`pread` `.1` 末 64 KiB 取末条）；`AuditChain::RestoreFromBoundary`/`VerifySegment`（边界只验自身哈希，当前段要求 `seq+1` 与 `prevHash` 衔接）；`AuditRateLimiter`（8 桶，默认 60 条/60 秒/uid，uid `0`/`1000` 豁免）；`LegacyPreAuthorizeBridge::Audit(record, &throttled)`；`JingzhiService::Audit` 超限 → `SHUYUAN_ERR_PERMISSION_DENIED(-4)` + HiLog Warn（**不入链、不落盘**） | host `115/115`（`TestAuditRotation` 15 项：轮转触发、`.1` 存在、当前段有界、边界可加载、段间 seq/hash 衔接、跨轮转恢复后链有效、边界改一位即拒、段错位即拒、桥接层轮转恢复、部分历史变少但仍有效；`TestAuditThrottle` 7 项：首条允许、窗口内继续、超限拒、被限流记录不入链、root 豁免、system 豁免、按 uid 分桶）；QEMU `system_audit_throttle21.img`：guard（uid 2000）`flood_allowed=59 first_denied_at=59 unexpected=0`、`audit_flood_throttled=ok`、`guard_rc=0`，9 个服务全 `exit 0`，`/shuyuan/jingzhi/` 只有 `audit.log`（114 行、74,204 B），无 `.1` | **“写不爆 + 限得住”成立**；**不声明不可稀释**：非特权 60 条/分钟仍可在约 45 分钟内挤掉 4 MiB 窗口，每主体独立流/配额隔离未做；轮转仅在 host 触发（设备 4 MiB 需 6000+ 条，单次 QEMU 300 s 内不可达）；轮转后历史只剩边界末条 + 当前段 |

| **INV-14** | 审计必须**分道**：受信主体（root/system）与非受信主体的记录物理隔离、各自独立哈希链与轮转；非特权洪水不得改变受信证据；限流表不得因身份轮换而重置配额；超长记录不得静默截断 | `LegacyPreAuthorizeBridge` 双道（`auditChain_/auditLog_` 与 `trustedChain_/trustedLog_`，受信路径 `<path>.trusted`）；`IsTrustedAuditUid`（0/1000）；`ToolCallRequest::callerUid`（只用于分道，不进效果摘要）；`AuditTail` 合并双道并标注 `lane`（行内字段压平控制字符）；`VerifyAudit` 双道校验；`AuditRateLimiter` 64 桶、只回收过期窗口、满则拒绝新 uid；`Audit` 拒绝 >1024 字节记录；`JingzhiService::Audit` 超长 → `-3` | host `security 194/194`（覆盖 `TestAuditLanes`、`TestRootAuditLane` 与尾读控制字符注入 4 项）；两文件创建、受信写入路由、洪水后受信文件字节数不变、双道回放、双道链校验、尾读带 lane、受信道篡改 fail-closed、不受信轮转不动受信文件；桶表满拒绝新 uid 且保留已限流配额；超长记录拒绝且不入链）；QEMU `system_audit_lane22.img`：百工 20/20 `ok`（`baigong_audit_lane_routed=ok lane=trusted`）、guard 29/29 `ok`、`guard_rc=0`；`audit.log` 60 条含 59 条洪水，`audit.log.trusted` 54 条、**0 条洪水** | **“受信证据不被非特权洪水淹没”成立**；**不声明每主体隔离**：所有非特权 uid 仍共用一条道，一个 uid 仍可淹没其他非特权主体的证据；受信文件仍可被 root 改写、无 WORM；空文件与被删不可区分；磁盘上界变为 16 MiB（两道各 4 MiB × 当前段+历史段；CR-020 起受信面再拆 root/system，见 INV-17） |

| **INV-15** | 任何**由非特权调用方驱动的注册表**都必须有容量上界与回收规则：满时不得无界增长，也不得让终态历史永久占位 | `lingtai_task_capacity.h`（纯函数四态：`ADMIT` / `EVICT_OWN_THEN_ADMIT` / `EVICT_ANY_THEN_ADMIT` / `REJECT_OWNER_QUOTA` / `REJECT_TABLE_FULL`）；`LingtaiService::SubmitIntent` 先统计属主占用与可回收终态再准入；`TaskRecord::seq` 提供插入序；全局 4096、单属主 64；拒绝返回 `SHUYUAN_ERR_CONFLICT(-6)` | host `14/14`（四态、两个上界、自定义上界、边界值、枚举名完备）；QEMU `system_task_quota23.img`：guard 31/31 `ok`、`intent_quota_allowed=63 denied_at=63 unexpected=0`、`task_table_still_serves=ok`、`guard_rc=0`；百工 20/20 `ok` | **“任务表不再可被单属主无界撑爆”成立**；不声明公平：全局 4096 可被 64 个 uid 各占 64 条填满；回收只在插入时发生、无后台清理；只限条数不限单条大小；令终 `TaskLedger`/WAL 仍无上界（非特权侧被灵台配额间接限住，特权侧不受限） |

| **INV-16** | 注册表类结构必须**有属主、有长度上界、有条数配额**；跨属主注销必须拒绝 | `LingtaiService::RegisterAgent` / `UnregisterAgent`；`AgentRecord{name, capabilities, ownerUid}`；`LingtaiCapacity::ValidateAgentPayload`（名称 ≤64 B、能力串 ≤1024 B → `-3`）与 `EvaluateAgentAdmission`（属主 16 / 全局 256 → `-6`）；注销校验属主或 root/system（跨属主 `-4`） | host `24/24`（长度边界、属主配额优先于全局余量、表满、枚举名完备）；QEMU `system_task_agent24.img`：guard 35/35 `ok`，`agent_oversize_ret=-3`、`agent_long_name_ret=-3`、`agent_quota_allowed=16 denied_at=16 unexpected=0`、`agent_cross_owner_ret=-4`；百工 20/20 `ok` | **“注册表不可被单属主无界撑爆、代理不可被跨属主摘除”成立**；不声明可审计：注册/注销不入审计链，只有 HiLog；注册表无淘汰（256 满后只能注销腾位）；不限注册频率；注销不回滚在途任务 |

| **INV-17** | 审计的**受信面内部**也必须分道：root 与 system 的记录不得共用一条链/一个文件；一方洪水轮转不得删除另一方的证据；三道必须各自回放、校验并标道 | `LegacyPreAuthorizeBridge` 三道（`auditChain_/auditLog_`、`trustedChain_/trustedLog_`、`rootChain_/rootLog_`，路径 `<path>` / `<path>.trusted` / `<path>.root`）；`AuditLane{UNTRUSTED,SYSTEM,ROOT}` + `AuditLaneForUid`（0 / 1000 / 其余）；`AppendAudit`、`Audit`、`ConfigureAuditLog`、`VerifyAudit`、`AuditTail`（`lane` 三值，输出字段经 `SanitizeAuditTailField` 压平换行/制表/控制字符）、`ConfigureAuditLogMaxBytes`、`AuditRecordCount`（三道求和）、`RootAuditRecordCount`；`Audit` 仅对 `UNTRUSTED` 走 `AuditRateLimiter` | host `security 194/194`（`TestRootAuditLane` 含 system 洪水后 root 文件字节不变、root 道回放、轮转期不产生 `.root.1`、root 篡改即 `faulty`；另 4 项 `audit_tail_*`）；QEMU `system_audit_root25.img` 两次启动：boot1 guard 35/35 `ok`、百工 20/20 `ok`（`lane=root`）、三道 60/33/21；boot2 guard 35/35 `ok`、百工 20/20 `ok`、三道 120/48/42（三道回放+验链成功）；纯净性 11/11 `PASS` | **“system 洪水删不掉 root 证据”成立**；**不声明文件级隔离**：三道文件同为 `0600 uid 1000`，以 1000 运行的进程可绕过知止直接改写 `audit.log.root`；受信两道不限流（自伤轮转）；仍按身份类别而非每主体分道；磁盘上界 24 MiB；百工以 root 运行，其记录落 root 道 |

| **INV-18** | 任务状态写入必须**闭集 + 权限分档 + 迁移表**：未知状态字符串不得落库；普通属主与 root 属主不得自批；终态不得迁出；非属主特权只能写审批态（CR-024 起 system 不再能写终态，见 INV-21）；system(1000) 属主可写审批三态（知止服务以 system 运行，否则 system 属主任务永远无法进入审批锁）；`approved → pending_approval` 允许同一任务在首张凭证消费后再次申请审批 | `lingtai_status_policy.h`（`IsKnownTaskStatus` 11 态、`IsTerminalTaskStatus`、`IsLegalStatusTransition`、`EvaluateTaskStatusWrite`）；`LingtaiService::UpdateTaskStatus` 只做取状态与落库，判定顺序 权限`-4` → 闭集`-3` → 迁移表`-7` | host `24 + 39`（`status_policy_test`：闭集、终态集合、属主不能自批、system 非属主与属主均可写审批态、root 属主仍不能自批、root 受状态机约束、`approved→pending_approval` 关键迁移边）；QEMU `system_status_policy26.img`：guard 40/40 `ok`（`status_unknown_rejected=-3`、`status_self_approve_denied=-4`、`status_dispatched_to_running=0`、`status_running_to_done=0`、`status_terminal_reopen_denied=-7`）、百工 21/21 `ok`、配额 `allowed=64 denied_at=64` | **“任意字符串落库、属主自批、终态复活”三条闭合**；**跨属主终态写入已由 CR-024 / INV-21 收口**（system 终态豁免撤销、令终改为 root）；仍不声明：两步伪造 `pending_approval→approved` 可绕过 PENDING 锁，但执行前仍要真实凭证；只覆盖灵台，令终 `TaskLedger` 状态机未合并；状态写入不入审计链 |
| **INV-19** | 审批凭证 TTL 必须**可配置且可证伪**：默认 300 s，配置范围 `[1, 86400]`，只影响此后签发的凭证；过期凭证被清理后再消费必须报 `expired`，不得退化成 `unknown`；非 root 不得改 TTL | `LegacyPreAuthorizeBridge::ConfigureApprovalTtl` + `IssueApprovalLocked` 改写 `ttlSeconds`；过期墓碑 `expiredApprovals_`（256 条）供 `ConsumeApprovalForRequest` / `Approve` 区分“过期”与“伪造”；`JingzhiService::ConfigureApprovalTtl` 只接受 `uid 0`（`CONFIGURE_APPROVAL_TTL = 9`，尾部追加） | host `security 188/188`（新增 `TestApprovalTtl` 13 项：1 s 到期即拒、`Approve=EXPIRED`、墓碑后仍 `expired`、伪造仍 `unknown`、恢复 300 s 正常、上下界夹取、过期入链可校验）；QEMU `system_approval_ttl27b.img`：guard 41/41 `ok`（`configure_ttl_non_root_denied=-4`）、百工 25/25 `ok`（`baigong_ttl_expired`：`v=1 reason=approval expired`） | **“TTL 只有主机证据”“过期被清理后退化成 unknown”两条闭合**；不声明：TTL 不追溯已批准凭证；墓碑 256 条上限之外退化为 `unknown`；root 可把 TTL 调到 1 秒制造审批饥饿（root 已是审批人）；降级伪造矩阵未扩 |
| **INV-20** | 灵台任务读接口必须**按属主门禁**：非属主读状态/属主一律 `-4`；任务不存在时非特权同样 `-4`（不得用 `-2/-4` 差异做存在性探针）；属主自读放行；root/system 可读全部（A 主线服务身份） | `lingtai_read_policy.h`（`ReadDecision{ALLOW,DENY_PERMISSION,DENY_NOT_FOUND}`、`EvaluateTaskRead(callerUid, found, ownerUid)`、`IsReadPrivilegedUid`）；`LingtaiService::GetTaskStatus` / `GetTaskOwner` 按判决返回 `0`/`-2`/`-4` 并打 `LingRead` Warn | host `lingtai` 新增 `read_policy_test total=17`（属主/特权放行、陌生 uid 拒绝、不存在时 `-2`/`-4` 分档、枚举名）；QEMU `system_read_acl28.img`：guard 47/47 `ok`、`guard_rc=0`（`read_owner_cross_denied=-4`、`read_status_cross_denied=-4`、两条 missing 均 `-4`、`read_owner_own_ok=0`、`read_status_own_ok=0`），百工 25/25 `ok` | **“任意 uid 可读任意任务属主/状态”闭合**；不声明：只覆盖灵台两个读接口（令终侧原本已有门禁）；root/system 仍可读全部，uid 1000 共享身份下分不清具体进程；读拒绝只打 HiLog、不落审计；状态写入与注册表读写仍不入审计链；降级伪造矩阵未扩 |
| **INV-21** | 终态写入必须**只有属主本人或 root** 能做：system(1000) 非属主不得写任何终态；令终的收口通知身份必须是 root（`uid: root`），不得退回共享的 system | `lingzhong/services/etc/init/lingzhong_service.cfg`（`uid/gid` root）；`lingtai_status_policy.h`（system 非属主仅审批三态）；`qemu-inject-shuyuan.sh` / `qemu-verify-image.sh` 注入并校验 init cfg | host `lingtai status_policy 32`（`approved→done` 与 `running→done` 两条 system 路径均 `DENY_PERMISSION`）、`read_policy 17`、`capacity 24`；`security 188/188`；QEMU `system_close_acl29.img`：guard 49 项 `ok`、`guard_rc=0`（`system_close_probe ret=-4`、`system_terminal_cross_denied=ok`），百工 25/25 `ok`（百工任务属主为 root，若令终仍为 system，新策略会拒其收口通知，百工不可能 PASS——这条同时证明身份已切换） | **“任意 system 进程可把别人任务标成终态”闭合**；不声明：**令终 root 化放大了该进程自身缺陷的影响面**（未做内存安全加固）；root 仍是唯一审批人；终态写入不进审计链；system 仍可写审批三态，两步伪造仍能骗过 PENDING 锁但执行仍要真实凭证；令终先落本地账本再通知灵台，通知失败靠重试幂等 |
| **INV-22** | 令终入口的 `taskId` / `resultSummary` / `resourceId` / 状态流转证据字段必须有**字节上界**，且判决先于属主/存在性检查：`taskId` ≤128 B、`resultSummary` ≤64 KiB、`errorCode`/`resourceReceipt` ≤64 KiB、`resourceId` ≤64 B；`taskId`/`resourceId` 空值拒绝，`resultSummary`/证据字段允许为空，`reconcileDeadlineEpoch` 不得为负 | `lingzhong_input_policy.h`（`kMaxTaskIdBytes`、`kMaxResultSummaryBytes`、`kMaxEvidenceFieldBytes`、`kMaxResourceIdBytes`、`EvaluateTaskId`/`EvaluateResultSummary`/`EvaluateEvidenceField`/`EvaluateResourceId`、`InputDecision{ALLOW,DENY_EMPTY,DENY_TOO_LONG}`、`ToString`）；`LingzhongService::CheckTaskIdInput` / `CheckResultSummaryInput` / `CheckEvidenceFieldInput` / `CheckResourceIdInput` 接入 `AttachTask`/`AttachTaskWithApproval`/`FinishTask`/`FinishTaskWithApproval`/`AcquireResource`/`ReleaseResource` 及 `TransitionTask`/`TransitionTaskWithApproval`，统一 `-3` | host `lingzhong/closure` `input_policy_test total=19`（空串、等于上界、上界 +1、超长内容，含 `errorCode`/`resourceReceipt` 三项）`PASS`；QEMU 旧证据 `system_input_bounds30.img`：guard 50/50 `ok`、百工 26/26 `ok`（`baigong_result_oversize_denied=ok ret=-3`，失败发生在写账本之前）；本轮未重建设备镜像 | **“单条超长字符串撑大常驻内存与 WAL”闭合**（含 `TransitionTask` 旁路）；不声明：只加单条字符串上界，`TaskLedger` 记录总数与 WAL 总量仍无上界（CR-018 遗留）；本轮 `lingzhong_service.cpp` 仅源码修改、未重新交叉编译/设备验证；root 仍是唯一审批人；状态写入不进审计链 |
| **INV-23** | 资源租约必须有**单位数与条数上界**，且判决先于插入租约表：单次 units ≤1,000,000、单条累计 ≤1,000,000、单任务 32 条、全局 4096 条、int64 溢出保护；非正/单次超限 `-3`，累计/配额/溢出 `-6`；**WAL 回放同样受配额约束**，旧版本或伪造 WAL 的超限记录必须拒绝加载；回放 `X`（任务级释放）必须命中已加载任务、`resourceId` 为空、`units > 0` 且精确等于该任务当前所有租约 units 之和，否则返回 IO 并丢弃已加载表 | `shuyuan_resource_policy.h`（`kMaxUnitsPerLease`、`kMaxLeasesPerTask`、`kMaxLeasesGlobal`、`AcquireDecision`、`EvaluateAcquire`、`ErrorCode`）；`ResourceLedger::AcquireLocked` 先判决再 `leases_[taskId][resourceId]`；`ResourceLedger::LoadLocked` 重放 `A`/`R`/`X` 时同步校验并维护单条、单任务与全局租约计数，`X` 另校验目标任务存在与总和精确匹配（防 `X(...,0)`/错总和静默少算全局配额） | host `resource_policy_test result=PASS total=54 failed=0`（纯函数 17 + 实时账本 13 + WAL 回放 24：单条/累加超 units、单任务 33 条、全局 4097 条均拒绝，`R`/`X` 释放后配额可重新使用；新增 10 项 `replay_x_*` 覆盖错总和、0、未知任务、重复 X 拒绝与精确总和回收后其余任务保留）；QEMU 旧证据 `system_resource_quota31.img`：百工 28/28 `ok`、guard 50/50 `ok`，本轮未重建设备镜像 | **“一次 INT64_MAX 借空资源池 / 无限换 resourceId 撑大租约表 / 回放绕过配额 / 伪造 X 抹租约少算配额”闭合**；不声明：回放配额与 `X` 语义仅 host 证据，设备未重跑；旧版本已落盘的超限或错总和 WAL 会被判 IO 并走服务层路径回退，需要手工迁移或清理；资源借还不进审计链；root 仍是唯一审批人 |
| **INV-24** | 鉴权/审批入口的标识字段必须有**字节上界**，防止单条审计记录撑爆单段并破坏启动边界回放：结构化 `AuthorizeToolCall`：`subject` ≤128 B、`taskId` ≤128 B、`action` ≤128 B、`resource` ≤512 B；旧 IPC `PreAuthorize` / `RequestApproval` / `PreAuthorizeWithApproval`：`subject` ≤128 B、`action` ≤256 B（覆盖 `dispatch:` + 128 B taskId），且服务层必须在 `NormalizeAction` 与 HiLog 之前拒绝；`approvalId` 在 `Approve` / `PreAuthorizeWithApproval` / 结构化 `AuthorizeToolCall` 统一 ≤128 B（核心生成 `apr_`+64 hex=68 B），服务层在审批/哈希查找与 HiLog 之前拒绝，非特权 `AuthorizeToolCall` 拒绝日志不得打印调用方可控 `subject`；空值或超限返回 `false`（`verdict=DENY`）且不发凭证、不追加审计；另 `TaskLedger` WAL 重放必须校验 `hasResult` 仅 `"0"/"1"`、`taskId` 非空、同任务版本严格 +1 且状态变更符合迁移表；`AuditLog::Load` 容忍最后一条完整记录缺末尾换行 | `LegacyPreAuthorizeBridge`（`kMaxStructuredSubjectBytes` 等、`kMaxLegacySubjectBytes=128`、`kMaxLegacyActionBytes=256`、`kMaxApprovalIdBytes=128`、`LegacyFieldsWithinBounds`）；`JingzhiService::PreAuthorize` / `RequestApproval` / `PreAuthorizeWithApproval` / `Approve`；`TaskLedger` `ParsePayload` / `ParseWalContent`；`AuditLog::Load` | host `security 214/214`（新增 5 项 `approvalId` 边界：128 B 等号进入正常查找、129 B 拒绝且审计条数不增、结构化超长拒绝并清空 issued/effect；另含 `legacy_bounds_*` 8 项、`structured_oversized_*` 5 项、`audit_log_final_line_without_newline_*` 2 项、`audit_log_partial_final_line_rejected`）；令终 `closure 191/0` 新增 `wal_malformed_*` 9 项：`hasResult=yes/空`、空 taskId、重复版本、非法跳态均拒，合法 v1→v2 链正常回放 | **“单条审计无界膨胀（结构化 + 旧 IPC）/ 审批 ID 哈希与日志放大 / 损坏 WAL 静默接受 / 完整尾记录缺换行被误判”闭合**（旧路径的 system/root 受信边界不变，但字段上界已补齐）；WAL 损坏仍走原有 IO 失败路径而非自动修复；服务层改动未重新交叉编译/设备验证 |
| **INV-25** | 和鸣协作实例表必须有**条数上界、失败回收与读侧属主门禁**：条目 ≤4096，满时 FIFO 淘汰最早记录（状态仅查询视图，派发资格仍以灵台 `dispatchCollab` 为准）；预占失败必须 `Cancel` 并移出顺序队列；同一进程 `OnStop→OnStart` 不复用 `collabId`；`GetCollabStatus` 只允许任务属主或 root/system，不能查询他人 collab，不存在与无权统一返回 `-2`；`planId`/`approvalId` ≤128 B，先拒超长再进 HiLog/敬止 | `heming_collab_table.h`（`HemingCollabTable`、`kMaxEntries=4096`、`kMaxCollabIdBytes=64`）；`HemingService::{OnStop,DispatchPlan,DispatchPlanWithApproval,GetCollabStatus}`；`i_heming_service.h`（`HEMING_MAX_PLAN_ID_BYTES`、`HEMING_MAX_APPROVAL_ID_BYTES`） | host `heming-collab-test 22/22 PASS`（状态流转、属主/跨属主/特权读、空/超长/不存在 ID、Cancel 释放且 ID 不复用、Clear 保留序号、4096 FIFO 淘汰、5000 次预占即取消零残留）；全仓既有 `lingtai/closure/security` host 测试不受影响；本轮未重新交叉编译 OHOS 服务、未跑 QEMU guard | **“重复建任务→派发循环撑爆和鸣内存 / 顺序 collabId 跨属主枚举”主机闭合**；只验证纯表逻辑与 host 单测，服务层未重新交叉编译/设备验证；淘汰只保证内存有界，被淘汰的旧 ID 查询返回 `-2`；进程重启后序号归零，旧 collabId 不再可查（灵台任务表同样在内存） |
| **INV-26** | 安装 U 盘工具必须**校验 GPT 备份头与备份分区表项**，Windows 整盘写入前置条件 fail-closed：四端校验器统一要求主分区表位于主头可用区之前、`2 <= firstUsableLBA <= lastUsableLBA < altLBA`、备份头自身 CRC 通过后 `b_alt_lba == 1` 且备份可用区/分区项数量与大小/`entriesCrc` 与主头一致、备份分区表项位于备份可用区之后且不越过 `alt_lba`、备份表项重算 CRC 等于声明值且字节与主表项一致；Windows `GetSystemDiskIndex` 查询失败不再返回 `-1`、`GetUsbDisks` 失败向 UI 报错并禁用写入；`GetVolumesOnDisk` 对卷枚举/打开/磁盘范围查询错误 fail-closed（仅空读卡器 `NOT_READY`/`NO_MEDIA` 跳过）；`Write` 要求打开卷、5 次 `FSCTL_LOCK_VOLUME`、`FSCTL_DISMOUNT_VOLUME` 全部成功，写前源长度等于 `ImageSize`、按剩余字节封顶、写满且在 `Flush(true)` 前源 SHA-256 仍等于期望值 | `shuyuan-verify-image.py`、`shuyuan-verify-image.pl`（macOS app 内置副本同步）、`ShuyuanUsbMaker.cs`（`ImageValidator`、`DiskEnumerator::{GetSystemDiskIndex,GetUsbDisks}`、`UsbWriter::{GetVolumesOnDisk,Write}`、`MainForm.RefreshDisks`）、`ImageVerifier.ets`、`qemu_install_smoke.py`（`inspect_target_image`） | GPT fixture 12 例（合法 + 11 负例）Python/Perl 校验器与 Windows C# harness 均 `12/12 PASS`；真实镜像 Python/Perl/Windows CLI 全部通过；`qemu_install_smoke.inspect_target_image` 对 valid/坏备份 `alt`/坏备份表项的 `(backup_alt_lba, backup_entries)` 符合预期；Windows 临时 exe 71,680 B 编译通过，`--disks` 返回 `systemDisk=4 usbCount=1 error=<null>`；OpenHarmony `assembleHap` `BUILD SUCCESSFUL` | **“备份 GPT/备份分区表损坏或与主表不一致仍被当作可写镜像 / 系统盘或卷枚举异常时误判为可写 / 写入被截断或写中换源未被发现”闭合**；不声明：下载物（Windows v2.0.5、三端 v2.1.1）仍在旧版，本轮未重打包/发 Release；管理员卷锁定/卸载与真实 U 盘整盘写入未重跑；非管理员下卷打开错误 5 属 fail-closed 预期；OpenHarmony 新 HAP 仅编译未运行；QEMU 冒烟未重跑 |

| **INV-27** | 安装载荷、失败日志入库、真机抓取目录与 GPT 分区表重读必须 fail-closed：安装器 `verify_payload_manifest()` 要求 `SHA256SUMS` 存在且非空、每行严格 `64 位小写 hex + images/ 安全单一路径`（拒多字段/非法校验和/绝对路径/`..`/`.`/`//`/重复），逐文件验存在与 SHA-256，`write_part()` 只允许写 `payload_image_verified()` 命中的镜像；`upload-install-log.sh` repo 后端必须 `git commit --only -- "$REL"`，不得夹带仓库其他已暂存改动；`hw-trial-capture.py` 的 `--run-id` 必须是单级安全目录名（`^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$`），argparse 与 `unique_run_dir()` 双重拒绝路径分隔符/绝对路径/`.`/`..`；`sy-gpt.c` 分区大小先在剩余扇区上界内判再乘法（防溢出）、备份分区表项数组读回校验 CRC、`BLKRRPART` 失败返回非零并拒绝在旧分区节点上继续 | `init.sh`（`verify_payload_manifest`、`payload_image_verified`、`write_part`）；`upload-install-log.sh` repo 分支；`hw-trial-capture.py`（`RUN_ID_RE`、`validate_run_id`、`_run_id_arg`、`unique_run_dir`）；`sy-gpt.c`（分区上界、备份 entries CRC 读回、`BLKRRPART` 返回码） | upload-install-log 临时 git 仓库：修复前无关 `unrelated.txt` 被提交且暂存清空，修复后提交仅 4 个报告文件且 `unrelated.txt` 仍为 `A` 暂存；init 函数提取 harness `12/12 PASS`、`sh -n init.sh` 通过；hw-trial-capture 6 个非法 run-id rc=2 无目录逃逸、合法 ID 生成报告、`--self-test` ALL PASS；`sy-gpt.c` 龙芯交叉 gcc 编译通过（8,048 B） | **“空/裁剪/伪造载荷清单绕过写入前校验 / 日志提交夹带并推送其他暂存改动 / 抓取 run-id 逃出输出根目录 / 分区大小溢出或 BLKRRPART 失败后按旧节点写盘”闭合**；不声明：未重建安装镜像、未重跑 QEMU/3A6000，`sy-gpt` 仅交叉编译未实跑负例，`upload-install-log` 仅验证本地 commit 未验证真实 push，临时 harness 未入库 |
| **INV-28** | 令终 `TaskLedger` / `ResourceLedger` 的 WAL 重开与尾行必须停在记录边界：打开（含空路径/打开失败）先关闭旧 fd 并清空旧 `records_`/`leases_` 与 `WalPath()`，不得残留上一个 WAL 的状态；`TaskLedger::LoadLocked` 发现文件不以换行结尾（崩溃半行）时先 `ftruncate` 到最后一条完整换行（无换行则 0）并 `fsync`，再解析/允许后续追加，截断/落盘失败返回 IO；Windows `collect-install-log.ps1` 必须把 U 盘报告目录当作不可信输入：目录名匹配 `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`、四件套（`meta.txt`/`install.log`/`dmesg.txt`/`probe.txt`）必须大小写精确匹配且为非空普通文件、拒绝任意重解析点（junction/symlink）、拒绝 >20 MiB 或 >198 个子项（对齐接收器 200 成员），先复制到 `.staging-*` 校验通过再原子改名，全部无效时非零退出；临时盘符在 `finally` 中移除 | `TaskLedger::OpenWal`/`LoadLocked`、`ResourceLedger::OpenWal`、`scripts/installer/windows/collect-install-log.ps1`（`Test-ReparsePoint`/`Get-ReportPlan`/`Test-ReportComplete`/`try-finally` 清理） | 令终 host `closure 202/202`（新增 `task_wal_partial_tail_*` 4 项、`task_wal_open_empty_*`/`task_wal_memory_mode_*`/`task_wal_failed_open_*` 4 项、`resource_open_empty_*`/`resource_failed_open_*` 3 项；修复前复现：半行后追加返回 0 但重开 `t1=0 t2=0`，`OpenWal("")` 后 `size=1 walpath` 仍旧；修复后：重开 `t1=1 t2=1 size=2`，空路径/失败打开后 `size=0 walpath=''`），WAL 故障注入 18 模式 148 项全 PASS；Windows `pwsh` 解析通过，临时源目录混合合法报告 + 空格名 + 缺 `probe.txt` + 宿主秘密目录 junction + 21 MiB 超限 + 大写四件套 6 类，仅合法报告入库、`secret.txt` 未复制，仅非法目录时退出码 1 且无残留目录 | **“半行尾后继续追加把整段任务 WAL 写坏 / 重开为空路径或打开失败仍残留上一个 WAL 的记录与路径 / Windows 收集器跟随 junction 复制宿主文件、收进上传必拒的无效/超限报告、异常退出泄漏临时盘符”闭合**；不声明：OHOS 服务未重新交叉编译/未跑 QEMU/3A6000，`collect-install-log.ps1` 临时盘符分配/移除路径未在管理员真实 U 盘复测（仅代码审查），WAL 修复只做主机测试未做真实掉电注入 |

| **INV-29** | 任务挂接与安装失败证据链必须避免“返回失败却留下不可恢复状态”：`TaskLedger::Attach` 在 `CREATED` 已成功 `fsync` 后，`ADMITTED` 追加失败不得从内存删除 `CREATED` 记录，重试必须从同一 `CREATED v1` 继续（禁止再追加重复 `CREATED v1` 导致 WAL 重放版本不单调）；安装器 `write_report()` 必须要求非空 `REPORT_ID`，日志缓冲不可写时写非空兜底 `install.log`，`dmesg`/`probe`/`meta`/`README` 任一写失败删除半成品目录返回 1，成功前复验五件套均为普通非空文件且 `meta.txt` 前两行精确匹配 `report_id=`/`result=`；ESP 挂载必须先只读挂载并读到 `SY-INSTALL-TAG` 才 `remount,rw`（失败可回退整次 rw 挂载），`PAYLOAD_DEV` 分支与兜底扫描共用该路径；Linux 日志收集器须拒绝四件套缺失/为空/大小写不符、`collected.json` 非普通文件、来源 >198 子项或 >20 MiB，逐报告复制到 staging 后补写 `collected.json` 并按最终体积复检，再原子改名，单个坏报告跳过不阻断后续合法报告；`hw-trial-capture.py --replay` 必须在创建运行目录前校验全部输入为普通文件，中途读/写 `OSError` 清理运行目录并返回 3 | `TaskLedger::Attach`、`scripts/installer/init.sh`（`write_report`、`try_mount_esp_rw`、`mount_esp_rw`）、`scripts/installer/collect-install-log.sh`（`required_files_ok`、staging/`mv -T`、跳过计数）、`scripts/installer/hw-trial-capture.py`（`run_replay`）；测试 `wal_fault_test.cpp`/`wal_fault_inject.c` 新增 `task_attach_retry_fsync_after_one` | 令终 host `closure 202/202`、`input_policy 19/19`、`resource_policy 54/54`、WAL 故障注入 19 模式 154 项全 PASS（修复前新增短 WAL 用例：重试 `Attach` 返回 OK 但重开 `Get=-2`；修复后实时 `Get=CREATED v1`、重试 `ADMITTED v2`、重开 `ADMITTED v2`）；`init.sh` 提取 harness 修复前 1/11、修复后 11/11 PASS（正常五件套、`LOG_BUF=/dev/null` 兜底、probe 失败兜底、meta/README 写失败清理、空 REPORT_ID 守卫、只读+tag+remount、无 tag 拒绝、rw 回退/失败、扫描跳过无 tag）；`hw-trial-capture.py` 回归修复前 4/7、修复后 7/7 PASS（缺失/目录回放 rc=3 且无运行目录，合法回放出 summary/报告，`--self-test ALL PASS`）；Linux 收集器临时仓库回归修复前 2/5、修复后 5/5 PASS（混合 8 类坏报告只收 `good1`/`good2`、宿主 secret 未复制、仅坏报告 rc=2 无残留、空来源 rc=3、`collected.json` 目录被跳过） | **“Attach 提交失败后内存/磁盘分叉且重试写坏整份 WAL / 安装失败报告留下空 install.log 或半成品目录却被当成功 / ESP 扫描短暂把非安装盘挂成可写 / Linux 收集器放行上传必拒报告并留半成品 / replay 缺文件留空运行目录”闭合**；不声明：未重新编译 OHOS 服务、未跑 QEMU/3A6000，未重建安装镜像与四端下载物，`init.sh` 挂载用 mock 测试未接真实 ESP/U 盘，Linux 收集器测试为 ext4 临时目录非 FAT32 U 盘，WAL 未做真实掉电注入 |

| **INV-30** | 审批锁与安装/日志写盘链路必须 fail-closed：① 知止/敬止 `AuthorizeToolCall` 在策略直接 `ALLOW`（如公开 `file.read`）时若调用方携带非空 `approvalId`（伪造/过期/遗留），必须返回 `DENY`（`policy.approval.not_applicable`）并记审计，不得忽略 `approvalId` 返回 `ALLOW`；否则服务层 `needsLock = verdict==PENDING || (verdict==ALLOW && !approvalId.empty())` 会把它当成“持凭证消费后的 ALLOW”把灵台任务从 `pending_approval` 回写 `approved`，清掉 PENDING 锁绕过审批派发。② Linux `make-install-usb.sh` 设备安全检查：`lsblk` 设备类型/挂载点/文件系统/系统根设备链任一查询失败即 `die`；挂载点输出先完整捕获再 here-string 匹配，禁止 `| grep -q` 因 SIGPIPE(141) 在 `pipefail` 下误判“未挂载”；`findmnt /` 失败或为空即拒绝；去掉 btrfs 子卷后缀（`/dev/sda[/@]`），块设备根用 `lsblk -s -nr -o NAME,TYPE` 回溯到整盘与目标设备比较，非块根（overlay/NFS）打印警告并依赖挂载检查兜底。③ `log-receiver.py` 拒绝含 NUL、单组件 >255 B、归一化成员路径 >4000 B 的归档成员，`makedirs/open` 的 `ENAMETOOLONG` 映射为 `400`（不得落成 `500` 诱发上传端重试）；`upload-install-log.sh` 报告目录内条目 >199（`tar -czf -C parent -- NAME` 额外含顶层目录，总成员 >200）时提前 exit 1。④ macOS `shuyuan-usb-maker` 的 `elevated_write()` 写盘前必须复检 `check_image_not_on_target`（防 GUI 到提权之间 TOCTOU 或独立入口绕过），`diskutil unmountDisk force` 必须捕获退出码与输出，失败即 `die` 中止，禁止 `|| true` 后继续 `dd` | `LegacyPreAuthorizeBridge::AuthorizeToolCall`（`shuyuan_security_bridge.cpp` 自动 ALLOW 分支）；`make-install-usb.sh::check_device`；`log-receiver.py::{store_bundle,MAX_MEMBER_PART_BYTES,MAX_MEMBER_PATH_BYTES}` 与 `upload-install-log.sh` 校验段；macOS `shuyuan-usb-maker::elevated_write` | 知止 host `security 215/215 PASS`（新增 `structured_public_read_spurious_approval_denied`；旧桥 harness 对公开读 + 伪造 `apr_forged_not_issued` 返回 `old_service_marks_approved=YES verdict=ALLOW`，新桥 `NO verdict=DENY reason=approval id supplied but action does not require approval`）；`make-install-usb.sh` mock `lsblk/findmnt/blockdev` 对比 harness `12/12 PASS`（旧版 6 个 fail-open 场景均 `allow`→新 `block`，LUKS/整盘/父盘正负例与 overlay/btrfs 其他盘放行保留）；WSL 日志链路 harness `9/9 PASS`（300 B 组件与 >4000 B 嵌套路径旧 500→新 400，合法基线/嵌套 201，幂等 200；真实 tar 199 条目=200 成员接收器 201、200 条目=201 成员接收器 400；旧上传器 200 条目 rc0→新 rc1、199 条目两者 rc0）；macOS WSL mock harness `5/5 PASS`（正常旧新 rc0/dd=yes；卸载失败与镜像在目标盘旧 rc0/dd=yes→新 rc1/dd=no 且日志含原因） | **“公开读携带伪造审批号把 pending_approval 抬成 approved 绕过 PENDING 锁 / 安装 U 盘脚本在 lsblk·findmnt 失败或输出较大时误放行已挂载盘、系统根盘、LUKS 成员 / 超长日志成员路径返回 500 且上传端放行必被拒的 200+ 条目报告 / macOS 提权阶段卸载失败或镜像在目标盘上仍继续 dd”闭合**；不声明：安全桥仅 host 证据未重跑 QEMU/3A6000 探针，未重新交叉编译 OHOS 服务；Linux U 盘脚本仅 mock 设备 `--dry-run` 未接真实 U 盘，日志链路仅 WSL 临时 HTTP/临时 git 仓库未部署生产接收端，macOS 仅 WSL mock 未在真实 macOS 运行；未重建安装镜像与四端 U 盘工具下载物 |

### 3.1 不变量与代码的对应

- `LingtaiService::RegisterAgent()` / `UnregisterAgent()`（INV-16）：注册前先校验名称与能力串长度（超长 `-3`），再在锁内统计该属主已注册条数，按“属主优先”的顺序判配额（`-6`）；每条记录带 `ownerUid`，注销时非属主且非 root/system 一律 `-4`。注册表没有终态概念，因此不做回收，只做上限。

- `LingtaiService::SubmitIntent()` / `EvictOldestTerminalLocked()`（INV-15）：准入前在锁内统计 `taskStatus_` 的总数与调用方名下条数，并分别记录“名下是否有终态”“全表是否有终态”；判决由 `LingtaiCapacity::EvaluateTaskAdmission` 给出，属主配额优先于全局余量；需要回收时按 `TaskRecord::seq` 挑最旧终态删除，再插入新记录。拒绝一律 `SHUYUAN_ERR_CONFLICT(-6)`，不静默丢弃、不阻塞调用方。

- `CheckTaskOwnership()`：先取调用方 UID；特权 UID 直接放行；否则向灵台查 `ownerUid`，查询失败原样返回，属主不匹配返回 `SHUYUAN_ERR_PERMISSION_DENIED`（-4）。
- `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState`：空 taskId → `-3`；属主校验失败 → 原错误码；通过后才读账本。
- `EnforceWriteOwnership()`（CR-010）：`attach` / `deadline` / `transition` / `resource` 四个写动词的统一入口。先 `CheckTaskOwnership`；非特权直接放行；特权则再查灵台属主：属主本人放行，属主不同且 `approvalId` 为空 → `-4`，有凭证则按 `subject=uid:<caller>`、`action=<verb>:<taskId>` 调 `PreAuthorizeWithApproval`，非 `ALLOW` → `-4`。旧接口不携带 `approvalId`，因此特权跨属主在旧接口上一律 fail-closed；灵台返回 `NOT_FOUND` 的纯本地任务（只有特权能创建）直接放行，已登记任务仍严格校验。
- `JingzhiService::AuthorizeToolCall`：空 `approvalId` 只评估策略；`NEEDS_APPROVAL` 签发 `apr_*`，非空时消费凭证；`taskId/action/resource/argsDigest/dataLabel/callerUid` 全部进效果摘要。策略评估前，`LegacyPreAuthorizeBridge` 通过注入的 `TaskOwnerLookup` 查灵台 `GetTaskOwner`：查询失败、任务不存在、`ownerUid != callerUid` 一律 `DENY`，该查询在桥锁外执行。`shell.exec` / `process.exec` 在策略层 `DENY`，审批不能升级；非特权调用方直接 `VERDICT_DENY`。接口方法必须追加在 `IJingzhiService` 最后一个虚方法之后，不能插在 `IsReady` 与 `RequestApproval` 之间，否则旧客户端虚表错位（CR-011）。
- `PolicyEngine::Evaluate`：`task.dispatch` / `task.finish` 不再返回 ALLOW，改为 `NEEDS_APPROVAL`；`LegacyPreAuthorizeBridge` 把它映射为 `VERDICT_PENDING`，没有审批令牌就不执行。
- `LingtaiService::VerifyDispatch`（INV-10）：空参 → `-3`；非特权 → `-4`；任务不存在 → `-2`；`dispatchCollab != collabId` 或状态为终态 → `-7`；否则 `0`。**不按 `status == "dispatched"` 判**：知止消费审批后回写 `approved`，派发关系由 `dispatchCollab` 独立表达。
- `LingtaiService::AbortDispatch`（INV-10 补强）：空参 → `-3`；非特权 → `-4`；任务不存在 → `-2`；`dispatchCollab != collabId` 或状态不是 `dispatched` → `-7`。**只允许回滚仍停留在预占态的任务**：终态不得复活，`pending_approval` 不得借回滚解锁，`approved/running` 不得回退；不能绕过 `UpdateTaskStatus` 的状态机门禁。
- `shuyuan_baigong::ExecuteRead`（INV-10）：先 `VerifyDispatch`，失败即返回（stage=1，不触碰凭证）；再 `AuthorizeToolCall`（stage=2）；最后 `ReadFile`（stage=3）。错误 collab 的尝试不会消耗已批准凭证。
- `JingzhiService::Audit` / `GetAuditTail`（INV-11）：`Audit` 先拒 `uid:` 开头（防伪造章，`-4`），再把 `uid:<callerUid> pid:<callerPid> ` 前缀拼到原文前写入哈希链；任何 uid 都能写，但只能写“自己的”记录。`GetAuditTail(limit)` 只接受 root，`limit<=0` → `-3`，上限截到 64 条，返回 `<seq> <hash 前 16 位> <decision> <resource>` 按行拼接。两者都追加在 `IJingzhiService` 末尾（`GET_AUDIT_TAIL = 8`），不改既有槽位。
- `AuditLog` / `AuditChain::Restore` / `ConfigureAuditLog`（INV-12）：`AuditLog` 以 `O_APPEND|O_CREAT|O_WRONLY`、`0600` 追加写，每条 `fdatasync`；一条记录序列化为 14 个字段各做十六进制编码、`\t` 分隔单行（十六进制是为了让分隔符/换行/控制字符进不了记录边界）。`Load` 只允许最后一行没有换行（掉电截尾），其余视为损坏。`Restore` 先 `VerifyRecords`（seq 连续 + prevHash 衔接 + 逐条哈希）再替换内存链。`ConfigureAuditLog(path)` 三态：文件不存在=全新设备（清链）；读回且校验通过=回放；读不了或校验不过=`auditFaulty_ = true` 且**不覆盖原文件**。`auditFaulty_` 为真时四个授权入口一律 `DENY + reason="audit log unavailable"`，不抛异常，服务层照常回 `OK+DENY`。
- `AuditLog::{Append,Rotate,LoadBoundary}` / `AuditChain::{RestoreFromBoundary,VerifySegment}` / `AuditRateLimiter` / `JingzhiService::Audit`（INV-13）：`Append` 维护 `bytes_`（`Open` 用 `fstat` 初始化），`bytes_ > 0 && bytes_ + line.size() > maxBytes_` 时先 `Rotate()`（`unlink(path.1)` → `rename(path,path.1)` → 重开新段，`bytes_ = 0`）；单条本身超过 `maxBytes_` 时不轮转，避免“写一条删一条”的活锁。`LoadBoundary` 用 `pread` 读 `.1` 末尾 64 KiB 取最后一条完整记录；`RestoreFromBoundary` 只验边界自身哈希（不回溯 GENESIS），当前段要求首条 `seq == boundary.seq + 1`、`prevHash == boundary.hash` 且**首条自身哈希必须匹配**（否则只改首条载荷、保留旧 hash 可绕过回放检查），其余交给 `VerifySegment`。`ConfigureAuditLog` 四态：无当前段无 `.1` → 清链；有 `.1` → 边界 + 当前段（允许 `empty audit log` 的刚轮转空段）；只有当前段 → `Restore`（首条 `seq` 必须为 0）。`AuditRateLimiter` 8 桶、默认 60 条/60 秒/uid，uid `0`/`1000` 直接放行；超限 `Audit` 置 `throttled=true` 并返回 false（不入链、不落盘），服务层映射为 `-4` + HiLog Warn。
- `LegacyPreAuthorizeBridge::ConfigureAuditLog` / `AppendAudit` / `Audit` / `AuditTail` / `VerifyAudit`（INV-14，CR-020 起扩展为 INV-17 的三道）：桥持三道，`ConfigureAuditLog(path)` 用同一个 `ConfigureAuditLane` 配 `path`（不受信）、`path + ".trusted"`（system）、`path + ".root"`（root），任一失败即 `auditFaulty_` 并关闭三道；`AppendAudit` 与 `Audit` 都按 `callerUid` 分道（0 → root，1000 → system，其余 → 不受信）；`AuditTail` 三道各取尾部按 `timestamp` 合并，行内加 `lane` 标记，并在输出前把 `decision`/`resource` 中的换行、CR、制表与 C0/DEL 控制字符压平（旧 `Audit()` 原文任意 uid 可写且允许换行，原样拼接可伪造额外尾读行）；`VerifyAudit` 三道分别 `Verify`，失败时在 reason 里标明道。`AuditRateLimiter` 64 桶，只回收窗口已过期的桶，全部有效时拒绝新 uid（旧实现复用最旧桶会让换身份的调用方重置配额），且只作用于不受信道。`Audit` 拒绝超过 1024 字节的记录，不再静默截断。

- `LegacyPreAuthorizeBridge::AuditLaneForUid` / `RootAuditRecordCount` / `ConfigureAuditLogMaxBytes`（INV-17）：分道判据是 IPC 盖章后的 caller UID，不是调用方自报字段；`RootAuditRecordCount` 单独暴露 root 道条数，避免“总数为真但某一类为零”的假绿；`ConfigureAuditLogMaxBytes` 同时设置三道段上限，否则改小上限时只有一道生效、另两道仍可写到 4 MiB。
- `LegacyPreAuthorizeBridge::{PreAuthorize,RequestApproval,PreAuthorizeWithApproval}` + `JingzhiService::PreAuthorize/RequestApproval/PreAuthorizeWithApproval`（INV-24）：旧 IPC 三个入口统一先查 `subject ≤128 B`、`action ≤256 B`，超限置 `VERDICT_DENY` / `reason="legacy subject/action exceeds limit"` 并返回 `false`（服务层映射 `SHUYUAN_ERR_INVALID_PARAM`）；服务层在 `NormalizeAction` 与 HiLog 之前也做同一检查，避免超长输入先被复制/写日志再被桥拒绝。`RequestApproval` 拒绝前同时清空 `approvalId`/`effectDigest`；拒绝路径不追加审计记录。
- `LegacyPreAuthorizeBridge::{Approve,PreAuthorizeWithApproval,AuthorizeToolCall}` + `JingzhiService::{Approve,PreAuthorizeWithApproval}`（INV-24）：`approvalId` 统一上限 128 B（核心生成 68 B）；桥层与服务层在进入 `pendingApprovals_`/墓碑查找、`NormalizeAction` 与 HiLog 前拒绝超长 ID（`INVALID_PARAM`/`-3`、`verdict=DENY`、不追加审计）；结构化 `AuthorizeToolCall` 超长时同时清空 `issuedApprovalId`/`effectDigest`。非特权 `AuthorizeToolCall` 拒绝 HiLog 只记录 `caller uid/pid`，不再输出调用方可控的 `subject`。

- `LingtaiService::UpdateTaskStatus` + `lingtai_status_policy.h`（INV-18）：写前先把 `(callerUid, ownerUid, from, to)` 交给纯函数裁决，未知状态 `-3`、越权 `-4`、非法迁移 `-7`，只有 `ALLOW` 才落库；闭集与迁移表都在头文件里，主机可穷举，设备探针只需断言返回码。`system` 非属主只允许审批三态，终态由改为 root 运行的令终服务写入；`system` 属主对审批三态的写入同样放行（知止服务以 uid 1000 运行时，否则 system 自建任务无法进入审批），而 root/普通属主仍禁止直写审批三态。
- `LegacyPreAuthorizeBridge::ConfigureApprovalTtl` + `JingzhiService::ConfigureApprovalTtl`（INV-19）：TTL 从 `NeedsApproval()` 里的常量变成桥内单一配置点，夹到 `[1, 86400]`，`IssueApprovalLocked` 在入表前改写；IPC 只追加 `CONFIGURE_APPROVAL_TTL = 9`，服务层只认 `uid 0`。过期条目先记墓碑再清理，`ConsumeApprovalForRequest` / `Approve` 查表失败时先查墓碑，命中报 `policy.approval.expired` / `EXPIRED`，伪造 ID 仍报 `unknown`；消费路径补显式 TTL 判定，过期优先于 `consume_failed`。
- `LingtaiService::GetTaskStatus` / `GetTaskOwner` + `lingtai_read_policy.h`（INV-20）：两个接口原来只判“任务是否存在”，任何 uid 都能读走任意任务的属主与状态（任务 ID 可枚举）。现在先把 `(callerUid, found, ownerUid)` 交给 `EvaluateTaskRead`：不存在时 root/system 拿 `-2`、其余拿 `-4`（不给存在性探针）；属主本人放行；root/system 放行——知止属主查询、令终属主校验、和鸣派发判定都以 uid 1000 发起。服务层只做返回值翻译与 `LingRead` Warn 日志。
- `lingzhong_service.cfg` + `lingtai_status_policy.h`（INV-21）：令终 `uid/gid` 改为 root，收口通知由“system 非属主写终态”变成“root 写终态”；策略层同步撤掉 system 的终态分支，`EvaluateTaskStatusWrite` 对 system 非属主只放行审批三态。`uid` 在 init cfg 里，镜像注入必须同时替换 `/system/etc/init/lingzhong_service.cfg`，否则二进制换了、身份没换（首版即因此失败）。
- `LingzhongService::{AttachTask,AttachTaskWithApproval,FinishTask,FinishTaskWithApproval,AcquireResource,ReleaseResource,TransitionTask,TransitionTaskWithApproval}` + `lingzhong_input_policy.h`（INV-22）：入口先过 `CheckTaskIdInput` / `CheckResultSummaryInput` / `CheckEvidenceFieldInput` / `CheckResourceIdInput`，空值与超长统一 `-3`，然后再做属主/存在性判定——长度与空值不泄露任务是否存在；`TransitionTask*` 另拒负 `reconcileDeadlineEpoch`。`resultSummary`/`errorCode`/`resourceReceipt` 会原样进 `TaskRecord.evidence` 与 WAL，`resourceId` 是租约表键，都必须有上界。
- `ResourceLedger::AcquireLocked` / `LoadLocked` + `shuyuan_resource_policy.h`（INV-23）：实时 `AcquireLocked` 先算 `(units, heldUnits, taskLeaseCount, globalLeaseCount, taskHasLease)` 交给 `EvaluateAcquire`，`ALLOW` 才插入 `leases_[taskId][resourceId]`；`LoadLocked` 重放 `A` 时按同一组上限校验单条累计、单任务条数与全局条数，`R`/`X` 释放时同步扣减计数；`X` 必须 `resourceId` 为空、`units > 0`、目标任务存在且 `units` 精确等于该任务全部租约 units 之和（int64 求和溢出即拒），不符直接返回 `SHUYUAN_ERR_IO` 并丢弃已加载表。单次与单条累计均 1,000,000 units、单任务 32 条、全局 4096 条；非正/单次超限 `-3`，累计/配额/溢出 `-6`。旧实现先插入节点再判溢出，失败申请会留下空节点，反向占配额。
- `TaskLedger::Attach`（INV-4 补强 / INV-29）：新任务先 `records_.emplace` 再 `AppendLocked(CREATED)`，与 `Create` 同序，保证这条追加恰好触发 4 MiB 自动压缩时快照包含新任务；`ADMITTED` 追加失败时保留已成功 `fsync` 的 `CREATED` 记录并返回 IO（不得 `erase`），重试从 `CREATED→ADMITTED` 继续，重启回放主 WAL 仍能看到同一 `CREATED v1`，不会追加重复 `CREATED v1` 导致重放版本不单调。故障注入用例 `task_attach_compact_crash` 覆盖该窗口（12 项断言，含实时 `Get` 与重试/重放），`task_attach_retry_fsync_after_one` 覆盖短 WAL 非压缩路径（4 项）。
- `HemingService::DispatchPlan`（INV-25）：空 planId 或 `planId > HEMING_MAX_PLAN_ID_BYTES(128)` → `-3`；`steps` 超过 `HEMING_MAX_PLAN_STEPS_BYTES = 64 KiB` → `-3`；然后查灵台属主，任务不存在 → `-2`，非属主且非特权 → `-4`。`DispatchPlanWithApproval` 另拒 `approvalId > 128 B`（`-3`）；预占前 `HemingCollabTable::Reserve(ownerUid)` 生成 `collabId` 并记属主，失败 `Cancel`、成功 `MarkDispatched`，不再使用无界 `std::map`。`GetCollabStatus` 调 `HemingCollabTable::Get`，非属主且非 root/system 与不存在统一返回 `-2`。
- `HemingCollabTable`（INV-25）：纯头文件 host 可测表，上限 4096 条，满时 FIFO 淘汰最早记录；`Cancel` 同时移出顺序队列防已取消占位滞留；`Clear` 保留自增序号，同一进程 `OnStop→OnStart` 的 `collabId` 不复用；`Get` 检查 `collabId` 非空且 ≤64 B、属主或特权。
- 四端镜像校验器（`shuyuan-verify-image.py` / `.pl` / `ImageVerifier.ets` / `ShuyuanUsbMaker.cs::ImageValidator`，INV-26）：主头解析后要求主分区表 `entriesLba + ceil(entriesBytes/512) <= firstUsableLBA` 且 `2 <= firstUsableLBA <= lastUsableLBA < altLBA`；备份头 CRC 连 `b_alt_lba == 1`、`b_first/last_usable`、`b_num/entry_size/entries_crc` 与主头一致，备份 `entries_lba` 必须 `> lastUsableLBA` 且 `entries_lba + ceil(entriesBytes/512) <= altLBA`；再读备份分区表项校验其 CRC32 等于 `b_entries_crc` 且字节等于主分区表项。`qemu_install_smoke.inspect_target_image()` 只作为附加目标盘检查记录 `target_gpt_backup_alt_lba`/`target_gpt_backup_entries`，不是写入工具的安全边界。
- Windows `DiskEnumerator::{GetSystemDiskIndex,GetUsbDisks}` + `UsbWriter::{GetVolumesOnDisk,Write}` + `MainForm.RefreshDisks`（INV-26）：系统盘索引查询失败或缺失直接抛异常，不返回 `-1` 让 USB 枚举误把系统盘当候选；`GetUsbDisks(out error)` 失败时返回错误文本，窗体日志与底部状态显示“USB 设备枚举失败，已禁止写入”并保持 `btnWrite` 禁用。卷枚举中 `FindFirstVolumeW` 仅 `ERROR_NO_MORE_FILES(18)` 视为无卷；`FindNextVolumeW` 非 18 错误抛 `IOException`；`CreateFileW` 仅跳过空读卡器的 `ERROR_NOT_READY(21)`/`ERROR_NO_MEDIA_IN_DEVICE(1112)`；`DeviceIoControl` 长度/`count` 异常均抛。`Write` 对每个目标卷打开即登记释放，锁定重试 5 次仍失败或卸载失败均抛 `IOException`；源长度/总写入量必须等于 `ImageSize`，写循环不越界读取，边写边算源 SHA-256，不一致或不足在 `Flush(true)` 前失败。

- `init.sh::verify_payload_manifest` / `payload_image_verified` / `write_part`（INV-27）：清单解析拒绝空清单、64 位以下/以上/非小写十六进制、多字段、非 `images/*`、含 `..`/`.`/`//` 的路径与重复条目，逐项 `sha256sum` 比对；`write_part()` 在镜像文件存在时先要求 `payload_image_verified "$W_IMG"` 通过才 `dd`，未在清单中的镜像（即便文件存在）直接失败。测试脚本从 `init.sh` 原样提取两函数，12 个正/负例全通过。
- `upload-install-log.sh` repo 分支（INV-27）：`git add -- "$REL"` 后仍只对报告目录执行 `git commit --only -m ... -m ... -- "$REL"`；临时仓库实测预置的已暂存 `unrelated.txt` 在提交后保持暂存且不在日志提交文件列表中。`log-receiver.http` 与 `hw-trial-capture.upload_run_to_repo` 的同类路径限定此前已实现。
- `hw-trial-capture.py::validate_run_id` / `_run_id_arg` / `unique_run_dir`（INV-27）：`RUN_ID_RE` 限制单级安全目录名，argparse 类型回调非法值直接 exit 2；`unique_run_dir()` 再把 `out_root` 解析为绝对路径并校验 `run_id`，防止直接调用或旧调用点绕过参数校验；`--upload-existing` 目标名取 `run_dir.name` 仍是单级组件。
- `sy-gpt.c` 主流程（INV-27）：按 `(last_usable - cur + 1) / 2048UL` 判断 `size_mib` 上界后再计算扇区范围，`size_mib=0` 仍表示余下全部；写盘后除主分区表与主/备头 CRC 外，新增读取备份分区表项校验 CRC；`BLKRRPART` ioctl 失败时打印 `rereadpt=err:<errno>` 及拒绝继续提示并置 `rc=1`，`init.sh` 的 `[ "$GPT_RC" -eq 0 ] || fail` 会中止并落失败日志。
- `TaskLedger::OpenWal` / `LoadLocked` + `ResourceLedger::OpenWal`（INV-28）：`OpenWal` 在锁内先关闭旧 `walFd_` 并清空 `walPath_` 与内存表（任务 `records_` / 资源 `leases_`），再处理空路径或 `EnsureParentDirs`/`open`/`LoadLocked`；空路径与打开失败都回到干净的内存模式（`IsWalOpen()==false`、`Size()==0`、`WalPath().empty()`）。`TaskLedger::LoadLocked` 与资源账本同口径：读回内容若非空且末字节不是 `\n`，用 `find_last_of('\n')` 定位最后完整行边界并 `ftruncate` 到该边界（无换行则截到 0）后 `fsync`，失败返回 `SHUYUAN_ERR_IO`；解析与后续 `O_APPEND` 写入都从记录边界开始，避免旧实现“忽略半行但下一次追加直接接在半行后”把整段 WAL 污染成不可重放。
- `collect-install-log.ps1`（INV-28）：`Test-ReparsePoint` 在枚举报告目录及树内任意项时拒绝 `FileAttributes.ReparsePoint`；`Test-ReportComplete` 用 `Get-ChildItem -File` 逐个按 `-ceq` 精确匹配四件套并检查非空、非重解析；`Get-ReportPlan` 用显式栈遍历（不跟随链接），统计成员（≤198）与总字节（≤20 MiB），目录名先按 `REPORT_ID_RE` 同口径过滤；满足条件的报告先复制到目标目录下 `.staging-<guid>`，再复验四件套完整后写入 `collected.json` 并用 `Directory.Move` 原子落位，失败清理 staging 并跳过；`try/finally` 负责移除通过 `Add-PartitionAccessPath -AssignDriveLetter` 临时分配的盘符（记录 `DiskNumber`/`PartitionNumber`/`AccessPath`），无有效报告时抛出非零退出。
- `TaskLedger::Attach`（INV-29）：`CREATED` 追加失败才回滚并 `erase`；`CREATED` 成功后 `ADMITTED` 追加失败只回滚该次状态转换，保留内存中的 `CREATED v1` 并返回 IO，消除“磁盘已有 CREATED、内存查不到、重试再写 CREATED v1”的分叉与重放损坏。
- `init.sh::write_report` / `try_mount_esp_rw` / `mount_esp_rw`（INV-29）：`write_report` 生成五件套，`LOG_BUF` 空时写最小失败 `install.log`，`probe` 空时写最小兜底，写失败清理目录；末尾逐个 `-f && -s` 复验并用 `sed` 核对 `meta.txt` 第 1/2 行，stdout 只输出完整目录。`try_mount_esp_rw` 先 `ro,iocharset=utf8,codepage=437` 挂载读 `SY-INSTALL-TAG`，命中后 `mount -o remount,rw`，失败卸载再尝试整次 rw 挂载并设置 `ESP_DEV`；未命中只读卸载、不进入 rw；`PAYLOAD_DEV` 与无载荷扫描都通过它挂载。
- `collect-install-log.sh`（INV-29）：`required_files_ok` 遍历顶层 glob 按实际目录项名精确比对四件套小写名并检查非空普通文件；拒绝 `collected.json` 为目录、来源 >198 子项或 >20 MiB；合法候选复制到 `DEST_ROOT/.staging.XXXXXX`，复验四件套、覆盖写 `collected.json`、按 staging 最终 `du -sk` 复检 ≤20480 KiB 后 `mv -T` 原子改名；`cleanup` trap 删除未落位 staging；坏报告打印 `ERROR` 并 `SKIPPED++` 继续，全部无效 exit 2、空来源 exit 3。
- `hw-trial-capture.py::run_replay`（INV-29）：进入 `unique_run_dir`/`mkdir` 之前遍历 `--replay` 路径，`is_file()` 失败直接 rc=3 且不创建目录；目录创建后用 `with` 打开两日志文件，捕获 `OSError` 打印错误、删除运行目录并 rc=3，读文件失败同样删除空壳目录后 rc=3。
- `LegacyPreAuthorizeBridge::AuthorizeToolCall`（INV-30）：策略评估为 `ALLOW` 时若 `approvalId` 非空，构造 `DENY` 决策（`policyId="policy.approval.not_applicable"`、`reason="approval id supplied but action does not require approval"`）并 `AppendAudit`，返回 `true` + `DENY`；空 `approvalId` 仍按原 `ALLOW` 返回。该分支阻止服务层把未消费凭证的公开读误认为“持凭证消费后的 ALLOW”而回写灵台 `approved`；真实私有读的签发→批准→消费→`ALLOW` 路径不变，新增 host 断言 `structured_public_read_spurious_approval_denied`。
- `make-install-usb.sh::check_device`（INV-30）：设备类型/挂载点/文件系统/系统根设备链查询均以命令退出码判定，失败 `die`；挂载点用 `mountpoints="$(lsblk ...)"` + `grep ... <<<"${mountpoints}"` 避免管道 SIGPIPE；`findmnt -n -o SOURCE /` 失败或空即 `die`，`root_src="${root_src%%\[*}"` 去掉 btrfs 子卷后缀；块设备根经 `readlink -f` 后用 `lsblk -s -nr -o NAME,TYPE` 取首个 `disk` 成员并与 `DEVICE` 比较；非块根打印 `WARN` 由挂载/文件系统检查兜底。mock 对比 harness 12/12（旧版 6 个 fail-open 场景均 `allow`→新 `block`）。
- `log-receiver.py::store_bundle` + `upload-install-log.sh`（INV-30）：接收器在成员循环中先拒 `\x00`，按 UTF-8 字节校验 `MAX_MEMBER_PART_BYTES=255`/`MAX_MEMBER_PATH_BYTES=4000`，并在外层 `except OSError` 将 `errno.ENAMETOOLONG` 转 `ApiError(400)`；上传脚本在 `find` 检查链接/特殊文件后统计 `find "$ABS" -mindepth 1 -printf '.'` 条目数，`>199` 即 `ERROR` 退出 1（GNU tar 打包额外加入顶层报告目录，合计 ≤200 成员，与接收器 `MAX_MEMBERS=200` 对齐；收集器因补写 `collected.json` 来源上限仍为 198）。WSL 对比 harness 9/9。
- macOS `shuyuan-usb-maker::elevated_write`（INV-30）：容量/镜像大小校验后、创建 raw 路径前执行 `if ! check_image_not_on_target; then die "${VERIFY_ERR}"; fi`；卸载改为 `if ! unmount_out="$(/usr/sbin/diskutil unmountDisk force "${DEVICE}" 2>&1)"; then die ...; fi`，失败不执行 `dd`。WSL mock `diskutil/df/dd/head`（配 `mkusb_gpt.py` 生成的真实 GPT fixture）验证正常/卸载失败/镜像在目标盘三场景及两条失败日志原因，共 5/5。

- `TaskLedger::RestoreWalFile`：归档缺失/校验失败/空归档/复制/`link`/`rename`/父目录 `fsync` 失败均返回错误；失败时尽量保留旧主 WAL；调用方必须先停服务/关闭账本。

---

## 4. 缺陷分类与关闭证据

| 类别 | 典型问题 | 最低严重度 | 关闭证据 |
| :--- | :--- | :--- | :--- |
| `AUTHZ-READ` | 跨 UID 读任务结果/版本/终态 | High | 非属主负向测试 + 属主正向测试 + QEMU guard |
| `AUTHZ-WRITE` | 跨 UID 改状态、挂接、收口、借还资源 | High | 同上；必须覆盖每个写入口 |
| `AUTHZ-PRIV` | 特权 UID 越权被当成普通路径 | High | 明确受信管理面；不得用它证明租户隔离 |
| `INPUT-BOUND` | 无界字符串、超大 `steps`、未校验 IPC 参数 | Medium | 上限常量 + 超限拒绝 + 负向测试 |
| `PERSIST-ATOMIC` | 半写、`rename`/`fsync` 失败、恢复覆盖主 WAL | High | `LD_PRELOAD` 故障注入 + 重开校验 + 恢复测试 |
| `AUDIT-DURABLE` | 审计只在内存、可被 root 改 | High | 落盘/WORM/外部锚定；仅内存时只能标“未成立” |
| `EXPOSURE-LAN` | 裸 SA 过网、无租户标识、无网关 | High | 网关 + 认证 + 租户隔离 + 渗透测试 |
| `RACE-LOCK` | 跨对象锁拆分、终态与释放竞态 | Medium | 并发 race test；分布式池上线前必须补 |
| `DOC-CLAIM` | 文档把“代码存在”写成“边界成立” | Low | 文档与 `17`/本文件对齐，删除超范围断言 |
| `SUPPLY-CHAIN` | 构建不可复现、无 SBOM、补丁体不可导出 | High | 可复现构建 + SBOM + 签名比对 |

**规则：没有负向测试的授权修复，不得标“已关闭”；只有主机测试、没有 QEMU guard 的授权修复，最多标“主机通过”。**

---

## 5. 已裁决事项

### 5.1 暴露面

- 当前：`system` 内 SA IPC + 测试客户端。
- 目标：`system` + 未来 LAN 池；LAN 只经认证网关，不裸暴露 9901–9905。
- 禁止：把 SAMGR 可达当成“网络可达”；把 `GetTaskOwner` 公开读当成“可对外查询”。

### 5.2 `task.*`

- 政策目标：`task.dispatch` / `task.finish` / 跨 Agent 委托统一走 `agent.delegate` 审批；审批绑定任务、目标、参数摘要、一次性令牌。
- 当前实现：`LegacyPreAuthorizeBridge` 仍把 `task.dispatch` / `task.finish` 映射为 ALLOW；`jingzhi_service` 的旧 `PreAuthorize` 仍是字符串 + UID 白名单。
- 裁决：**保留旧行为作为兼容层，但不能把它写成 INV-3 已成立。** 关闭 CR-003 前，任何“任务派发已经审批”的表述都不成立。

### 5.3 审计与 `/data/local/tmp`

- 审计：`AuditChain` 有哈希链与篡改定位，2026-12-14 起已落盘并在启动时校验回放（`/data/shuyuan/jingzhi/audit.log`，每条 `fdatasync`，不可信即拒授权）；仍没有 WORM、没有签名、没有外部锚定、没有轮转，本地 root 可整链重写。**Unresolved：WORM/外部锚定/签名是否作为 P0 阻塞项，尚未拍板。**
- `/data/local/tmp` WAL 回退：真实存在，`0600`，仅在主路径失败后使用。**Unresolved：是否允许作为产品回退路径，尚未拍板；当前只能标“最后回退”，不能标“已批准”。**

### 5.4 特权 UID

- `root` / `system` 可跨属主；这是系统管理面，不是租户隔离。
- 任何多租户/LAN 池方案，必须新增独立主体标识与租户边界，不能复用 `IsPrivilegedUid()` 作为隔离手段。

---

## 6. 当前问题登记

| ID | 类别 | 状态 | 证据 / 说明 |
| :--- | :--- | :--- | :--- |
| CR-001 | `AUTHZ-READ` | **已关闭（代码）** | 三个读接口补 `CheckTaskOwnership`；guard `read_result/read_version/read_state` 均 `-4`，`victim_state_intact=ok` |
| CR-002 | `INPUT-BOUND` | **已关闭（代码）** | `steps` 上限 64 KiB，超限 `-3`；guard `oversized_steps_rejected=ok`；仍不持久化步骤内容，接口注释已改为“兼容字段” |
| CR-003 | `AUTHZ-PRIV` / `task.*` | **部分关闭（策略层 + 审批 IPC + 执行层 fail-closed）** | `task.dispatch` / `task.finish` → `NEEDS_APPROVAL`；新增 `REQUEST_APPROVAL` / `APPROVE` / `PRE_AUTHORIZE_WITH_APPROVAL` 三个 IPC，令牌绑定精确效果、一次性、5 分钟 TTL、待审批表上限 64；审批人固定 root（1000 只能申请，不能自批）。执行层：和鸣 `DispatchPlan` / 令终 `FinishTask` 对特权跨属主直接 `-4`（CR-006），CR11 起 `attach` / `deadline` / `transition` 走统一网关并支持凭证。host 56/56；guard 25 项；CR09 跨属主探针 3 项；CR10 V2 六项；CR11 CR-010 十项。仍无审批 UI、审批存储仅内存 |
| CR-004 | `RACE-LOCK` | **已验证（QEMU）** | guard 4 轮双线程 `FinishTask`/`AcquireResource` 并发：终态均 `done`，资源借入返回 `0` 或 `-7`，余额均 0；未做真机长时间压力 |
| CR-005 | `AUTHZ-WIRE` | **部分闭环（QEMU，两处执行点已接）** | 新增尾部追加的 `DispatchPlanWithApproval` / `FinishTaskWithApproval`（iproxy/stub/service 全链路），服务侧在“特权且非属主”时以 `subject=uid:<caller>`、`action=dispatch:<planId>` / `finish:<taskId>` 调敬止 `PreAuthorizeWithApproval`，非 `ALLOW` 即 `-4`；属主本人仍走旧路径。CR10 实测：system 申请两张凭证 → root `Approve` → system 派发 `ret=0 collab=C-3003`、收口 `ret=0 state=done`；同凭证打别的任务 `-4`（digest 不匹配）、两处重放均 `-4`；无凭证跨属主仍 `-4`。CR11 已把 `attach` / `deadline` / `transition` 接到同一网关（见 CR-010）；资源借入/释放只有 fail-closed。**未接的执行点**：灵台状态机宏观拦截未做；审批人仍只有 root；审批存储仍内存；TTL 300s 过期已在 clean10 设备侧验证（`ret=-4`）；降级伪造未跑 |
| CR-010 | `AUTHZ-EXEC-PRIV` | **已关闭（QEMU，统一网关 + 凭证）** | 新增私有 `EnforceWriteOwnership(taskId, verb, approvalId)`，`AttachTask` / `SetTaskDeadline` / `TransitionTask` / `AcquireResource` / `ReleaseResource` 全部先过它；`ILingzhongService` 尾部追加 `ATTACH_TASK_WITH_APPROVAL=13` / `SET_TASK_DEADLINE_WITH_APPROVAL=14` / `TRANSITION_TASK_WITH_APPROVAL=15`，旧接口主体抽成 `*Internal` 供审批通过后复用。敬止白名单与 `MapLegacyVerb` 扩到 `attach` / `deadline` / `transition` / `resource`，`PolicyEngine` 对六类 `task.*` 统一 `NEEDS_APPROVAL`（host 56/56 仍 PASS）。CR11 实测（`system_CR11.img` + 由 `userdata.img` 新复制的 `userdata_CR11_clean7.img`）：旧 `AttachTask` 对 T3 无凭证 `-4`；拿 attach 凭证改 T2 截止时间 `-4`；`AttachTaskWithApproval(T3)` `0` 且重放 `-4`；`SetTaskDeadlineWithApproval(T1)` `0` 且重放 `-4`；`TransitionTaskWithApproval(T3)` 持凭证 `0`（`PLANNING`）且重放 `-4`，旧闭环客户端 `TransitionTask` 空凭证 `-4`、拿 transition 凭证打 T1 `-4`（clean8 补齐）；V2 六项仍全 `ok`，`result=PASS`；demo/closure/typed/guard/approver/cross_owner 六条均 `exit 0`，guard 25/25。边界：资源动作没有 `*WithApproval` 变体，特权跨属主仍直接 `-4`；灵台未登记的纯本地任务对特权放行（无跨属主受害者）；TTL 300s 过期已在 clean10 设备侧验证（等 320s 后消费 `-4`）；降级伪造未跑 |
| CR-006 | `AUTHZ-EXEC-PRIV` | **已验证（QEMU，fail-closed）** | `CheckTaskOwnership` 对 `IsPrivilegedUid` 直接返回 OK，等于 root/system 可代任何任务派发、收口且不留审批。已在和鸣 `DispatchPlan` 与令终 `FinishTask` 收窄为“特权跨属主一律 `-4`”；CR09 实测 system 对 root 任务派发/收口均 `-4`，root 收口自己的任务仍 `0`/`done` |
| CR-011 | `ABI-VTABLE` | **已关闭（QEMU 回归）** | `AuthorizeToolCall` 首版插在 `IsReady` 后，旧 `shuyuan_status` 虚表槽位错位并在 `libutils.z.so` segfault；移到 `IJingzhiService` 末尾后，保留旧二进制的 QEMU 运行不再 segfault，`shuyuan_guard_test exit 0`。证据 `qemu-baigong-prefix.log` / `qemu-baigong-fix.log` |
| CAP-001 | `CAPABILITY-FILE-READ` | **部分闭环（QEMU）** | 百工 `file.read` 主链路 `result=PASS`；仅 `/data/shuyuan/baigong/`、`O_NOFOLLOW`、普通文件、<=64 KiB；回执含内容 SHA-256；四组负向全 `ok`；host 73/73（含调用方 UID 错配、任务属主错配/未接线）；owner10 已证 system 申请 → root 批准 → system 消费，审批人不能替 system 执行；owner11 已证 `pending_approval` 时属主派发 `-4`、审批消费后派发 `0`，同轮百工 `result=PASS`、`shell.exec` 硬拒绝与 `file.read` 伪装负向均 `ok`，typed/guard exit 0。边界：审批人仅 root、无多级/双人、审批仅内存、无 typed receipt、无写/删/网络；PENDING 锁只封 `pending_approval`；派发资格已由灵台 `BeginDispatch` 在锁内原子判定（双派发 `-7`、错配回滚 `-7`），但审批消费与预占仍跨两个 SA，无两阶段提交 |
| SEC-005 | `AUTHZ-READ` | **未关闭** | `LingtaiService::GetTaskOwner` / `GetTaskStatus` 公开；按系统内元数据接受，未做属主校验 |
| SEC-006 | `AUDIT-DURABLE` | **未关闭** | 审计在内存；无 WORM/外部锚定；重启丢失 |
| SEC-007 | `EXPOSURE-LAN` | **未实现** | 无 access token、无网关、无租户隔离；LAN 池未上线 |
| SEC-008 | `EXPOSURE-LAN` | **Unresolved** | `/data/local/tmp` WAL 回退是否保留，未拍板 |
| SEC-009 | `AUTHZ-PRIV` | **已接受风险** | root/system 可跨属主；受信管理面，不是租户边界 |
| SEC-010 | `SUPPLY-CHAIN` | **未关闭** | `/root/oh` 非 git、移植补丁体无法导出、Rust 哈希硬编码、CI 无全量 GN/ninja |

---

## 7. 验收基线

### 7.1 主机

```bash
cd "src/foundation/shuyuan/lingzhong/closure"
bash tests/run_host_tests.sh
```

当前：`182/182 PASS`；17 个 WAL 模式 138 项检查全 PASS；`task_archive_restore_file` 20 项。

### 7.2 QEMU x86_64

2026-12-13 CR09 基线使用 `system_CR09.img` + 由 `userdata.img` 新复制的 `userdata_CR09_clean5.img`：

- `shuyuan_demo_test`：`exit code 0`
- `shuyuan_closure_test`：`exit code 0`
- `shuyuan_closure_typed_test`：`exit code 0`
- `shuyuan_guard_test`：`exit code 0`；`guard_rc=0`；25 项全 `ok`、无 `FAIL`
- `shuyuan_approver`（root，`shuyuan_status --approval-probe`）：`exit code 0`；`request_pending` / `unconfirmed_still_pending` / `approve_ok` / `consume_allow` / `replay_denied` 五项全 `ok`；`approver_rc=0`
- `shuyuan_cross_owner`（system 1000，`--cross-owner-probe`）：`exit code 0`；`cross_owner_dispatch_denied` 与 `cross_owner_finish_denied` 均为 `-4`、`result=PASS`
- root 侧 `--create-root-task`：`owner_finish_ok=ok`（属主本人收口仍返回 0）

guard 关键负向与并发证据：

```text
read_result_ret=-4       read_result_denied=ok
read_version_ret=-4      read_version_denied=ok
read_state_ret=-4        read_state_denied=ok
resource_acquire_ret=-4  resource_acquire_denied=ok
resource_units_ret=-4    resource_units_denied=ok
resource_release_ret=-4  resource_release_denied=ok
update_ret=-4            update_denied=ok
attach_ret=-4            attach_denied=ok
finish_ret=-4            finish_denied=ok
dispatch_ret=-4          dispatch_denied=ok
dispatch_missing_ret=-2  dispatch_missing_rejected=ok
oversized_dispatch_ret=-3 oversized_steps_rejected=ok
race_task_setup=ok       terminal_acquire_race=ok
terminal_race_units_zero=ok
approval_request_untrusted_denied=ok
approve_ret=-4           approval_approve_non_root_denied=ok
approval_consume_untrusted_denied=ok
victim_state_intact=ok   result=PASS
```

证据：`/root/oh/qemu_CR09_clean5.log`、`userdata_CR09_clean5.img` 的 `/local/tmp/shuyuan_guard.log`、`/local/tmp/shuyuan_approver.log`、`/local/tmp/shuyuan_cross_owner.log`、`/data/shuyuan_cross_owner_probe.log`、`/data/shuyuan_cross_diag.log`。前四轮 `system_CR05`（22 项）、`system_CR06`（22 项）、`system_CR07`（25 项）、`system_CR08`（25 项 + 审批五项）也各有 PASS 记录；上表 guard 计数以 CR09 为准，CR10 的 V2 证据见本节末尾的 CR-005 条目。

CR05（22 项）对应提交 `4342d42`、`compliance` #153（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49020584250`）；CR06（22 项）对应 `df173f7`、`compliance` #155（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49022277688`）；CR07（25 项）对应 `640c17a`，`compliance` #157（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49095335715`）与 `host-tests` #12（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49095335637`，closure + security 两个 job）均 success；CR08（审批人工具）对应当前提交，CI 状态以推送后的 run 为准。

2026-12-13 CR-003 策略层收窄使用 `system_CR06.img` + 由 `userdata.img` 新复制的 `userdata_CR06_clean.img`：`system_CR06` 由 `system_CR05.img` 替换重建的 `libjingzhi_service.z.so`，把 `task.dispatch` / `task.finish` 从 ALLOW 改为 NEEDS_APPROVAL。demo/closure/typed/guard 四条仍均 `exit code 0`，guard 22 项全 `ok`、`guard_rc=0`；知止安全核心 `44/44 PASS`，`bridge_dispatch_pending` / `bridge_finish_pending` 通过。QEMU 进程在 100 秒超时被终止，原因是 `watchdog_service` 重启循环（四条测试在 41 秒前均已退出 0），不是测试失败。证据：`/root/oh/qemu_CR06_clean.log`、`userdata_CR06_clean.img` 的 `/local/tmp/shuyuan_guard.log`、`/tmp/jingzhi_security_cr003.log`。对应提交 `df173f7`；`compliance` #155（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49022277688`）success。

2026-12-13 CR-007 审批人工具落地使用 `system_CR08.img` + 由 `userdata.img` 新复制的 `userdata_CR08_clean2.img`：`system_CR08` 由 `system_CR07.img` 替换重建的 `shuyuan_status`，并注入 `shuyuan_approver.cfg`（`uid: root`、`once`）与 `shuyuan_approver_delay.sh`。`shuyuan_status --approval-probe` 以 root 跑完整回路：`request_pending`（`PENDING` + `apr_16831fa162b603ee` + 64 字节摘要）、`unconfirmed_still_pending`、`approve_ok`、`consume_allow`（`reason=approval consumed, approver uid=0`）、`replay_denied`（`unknown approval id`），五项全 `ok`、`approver_rc=0`；demo/closure/typed/guard 四条仍 `exit code 0`，guard 25 项全 `ok`、无 `FAIL`。边界：这是 **root 自请自批**，只证明审批 IPC 与一次性凭证在设备上成立，不是跨 UID 审批；执行路径仍未接线（CR-005 仍开放）。首版探针曾因参数扫描从 `argv[1]` 开始而漏掉 `--approval-probe`，`approver_rc=69`（usage），改为从 `argv[0]` 扫描后通过。证据：`/root/oh/qemu_CR08_clean2.log`、`/tmp/shuyuan_approver_cr08b.log`、`/tmp/shuyuan_guard_cr08b.log`。

2026-12-13 CR-006 执行层特权跨属主收窄使用 `system_CR09.img` + 由 `userdata.img` 新复制的 `userdata_CR09_clean5.img`：`system_CR09` 由 `system_CR08.img` 替换重建的 `liblingzhong_service.z.so`、`libheming_service.z.so`、`shuyuan_status`，并注入 `shuyuan_cross_owner.cfg`（`uid: 1000`、`once`）与两个延时脚本。行为变化：和鸣 `DispatchPlan` 与令终 `FinishTask` 对“特权 UID 且非任务属主”的调用直接返回 `-4`（此前 `IsPrivilegedUid` 会让 root/system 跳过属主校验），属主本人路径不变。设备侧证据：root 建任务并收口自己的任务返回 `0`/`done`（`owner_finish_ok=ok`）；system 对 root 的任务派发与收口均 `-4`（`cross_owner_dispatch_denied=ok`、`cross_owner_finish_denied=ok`）；demo/closure/typed/guard 四条 `exit code 0`，guard 25 项全 `ok`。边界：这是 **fail-closed**，带凭证的放行通道（`DispatchPlanWithApproval` / `FinishTaskWithApproval`）尚未实现，因此不能写成“审批已生效”。镜像注入踩了两个坑：init 的 `path` 必须落 `/system/bin/`（放 `/system/etc/init/` 报 `pathArgs invalid`）；`/data/local/tmp` 属主是 2000，system 写不进去，system 侧日志必须落 `/data` 根。证据：`/root/oh/qemu_CR09_clean5.log`、`/tmp/shuyuan_cross_clean5.log`、`/tmp/shuyuan_guard_cr09clean5.log`。
2026-12-13 CR-003 审批 IPC 落地使用 `system_CR07.img` + 由 `userdata.img` 新复制的 `userdata_CR07_clean.img`：`system_CR07` 由 `system_CR06.img` 替换重建的 `libjingzhi_service.z.so`、`libjingzhi_interfaces.z.so`、`shuyuan_status`、`shuyuan_demo_client`。新增 `REQUEST_APPROVAL=4` / `APPROVE=5` / `PRE_AUTHORIZE_WITH_APPROVAL=6` 三个 IPC；审批方法追加在 `IJingzhiService` 末尾以保持既有虚表槽位，避免旧客户端错位调用（首轮试跑曾因方法插在中间导致 demo `exit 139`，重排后消除）。demo/closure/typed/guard 四条均 `exit code 0`，guard 25 项全 `ok`、无 `FAIL`（新增 `approval_request_untrusted_denied`、`approval_approve_non_root_denied`（`-4`）、`approval_consume_untrusted_denied`）；知止安全核心 `56/56 PASS`。设备侧只验证了非特权身份的负向路径：正向链路（root 审批 → system 消费）只在主机测试覆盖，尚未在 QEMU 里跑通，不得据此声称“审批已在设备上闭环”。证据：`/root/oh/qemu_CR07_clean.log`、`userdata_CR07_clean.img` 的 `/local/tmp/shuyuan_guard.log`、`/tmp/shuyuan_guard_cr07.log`、`/tmp/jingzhi_security_cr003.log`。

2026-12-13 CR-005 V2 放行通道使用 `system_CR10.img` + 由 `userdata.img` 新复制的 `userdata_CR10_clean2.img`：`system_CR10` 由 `system_CR09.img` 替换重建的 `libheming_service.z.so`、`libheming_interfaces.z.so`、`liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`shuyuan_status`，并更新两个延时脚本。代码侧：`IHemingService` 尾部追加 `DISPATCH_PLAN_WITH_APPROVAL=4`，`ILingzhongService` 尾部追加 `FINISH_TASK_WITH_APPROVAL=12`，两侧服务在“特权且非属主”时先查属主、再以 `uid:<caller>` + `dispatch:<planId>` / `finish:<taskId>` 调 `PreAuthorizeWithApproval`，非 `ALLOW` 一律 `-4`；属主本人回退旧接口。令终把原 `FinishTask` 主体抽成 `FinishTaskInternal`，V2 通过审批后复用它，避免再撞“特权跨属主”守卫。设备三段式（root 20s 建 T1/T2、system 32s 申请 + 无凭证负向、root 轮询批准、system 消费）：`request action=dispatch:… verdict=2`、`finish` 同；`approve ret=0` ×2；`mismatch dispatch T2 ret=-4`、`approved dispatch T1 ret=0 collab=C-3003`、`replay dispatch ret=-4`、`approved finish ret=0 state=done`、`replay finish ret=-4`，六项全 `ok`、`result=PASS`；`no_token_probe_rc=0`、`request_rc=0`、`consume_rc=0`；approver 自检仍五项 `ok`；demo/closure/typed/guard 四条 `exit code 0`，guard 25 项全 `ok`、0 `FAIL`、`own_dispatch_ret=0`。边界：只接了两处执行点，灵台 `SubmitIntent` 宏观拦截未做；审批人仍只有 root；审批存储仍内存；TTL 过期、`shell.exec` 伪装 `file.read` 的设备侧负向仍未跑。另复现旧坑：直接复用 `userdata_CR09_clean5.img` 时 typed 测试 `exit 32`，改用由 `userdata.img` 新复制的 `clean2` 后四条全 0。证据：`/root/oh/qemu_CR10_clean2.log`、`userdata_CR10_clean2.img` 的 `/local/tmp/shuyuan_guard.log`、`/local/tmp/shuyuan_approver.log`、`/local/tmp/shuyuan_cross_owner.log`、`/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_owner_probe.log`、`/data/shuyuan_cross_diag.log`。

2026-12-13 CR-010 统一网关使用 `system_CR11.img` + 由 `userdata.img` 新复制的 `userdata_CR11_clean7.img`（transition 断言另跑 `userdata_CR11_clean8.img`，镜像与库相同）：`system_CR11` 由 `system_CR10.img` 复制后替换 `liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`libjingzhi_service.z.so`、`shuyuan_status`。代码侧：令终新增 `EnforceWriteOwnership(taskId, verb, approvalId)`，`attach` / `deadline` / `transition` / `resource` 四个动词先过网关；`CheckTaskOwnership` 对特权直接 OK，所以网关必须再查一次灵台属主——属主本人放行；属主不同且无凭证 `-4`；有凭证按 `subject=uid:<caller>`、`action=<verb>:<taskId>` 调 `PreAuthorizeWithApproval`，非 `ALLOW` 一律 `-4`。接口只在 `FINISH_TASK_WITH_APPROVAL=12` 之后尾部追加 13/14/15（`ATTACH` / `SET_DEADLINE` / `TRANSITION`），旧接口主体抽成 `*Internal` 避免审批后二次撞守卫。敬止侧补齐 `attach` / `deadline` / `transition` / `resource` 的白名单与 `task.*` 映射，`PolicyEngine` 六类 `task.*` 统一 `NEEDS_APPROVAL`，host 安全核心仍 `56/56 PASS`。设备侧 clean7 六项 CR-010 断言全 `ok`：旧 `AttachTask` 对 T3 无凭证 `-4`；拿 attach 凭证改 T2 截止时间 `-4`；`AttachTaskWithApproval(T3)` `0`、重放 `-4`；`SetTaskDeadlineWithApproval(T1)` `0`、重放 `-4`；clean8 再用同一镜像补 transition 四项：旧闭环客户端 `TransitionTask(T3)` 空凭证 `-4`；拿 transition 凭证打 T1 `-4`；`TransitionTaskWithApproval(T3)` `0`（`state=PLANNING`）、重放 `-4`；V2 六项（digest 错配、派发、派发重放、收口、收口重放）仍全 `ok`，`result=PASS`；`no_token_probe_rc=0`、`request_rc=0`、`consume_rc=0`；approver 五条批准 `ret=0`；demo/closure/typed/guard/approver/cross_owner 六条均 `exit 0`，guard 25/25。调试版曾在 `TransitionTask` 写 `/data/shuyuan_transition_debug.log` 定位 typed `exit 28`，clean7 已移除该日志并复验（日志文件不存在）。边界：资源借入/释放用同一网关但无 `*WithApproval` 变体，特权跨属主恒 `-4`；灵台未登记的纯本地任务（`NOT_FOUND`）对特权放行，属于明确的受信管理面边界。证据：`/root/oh/qemu_CR11_clean7.log`、`/root/oh/qemu_CR11_clean8.log`、`userdata_CR11_clean8.img` 的 `/local/tmp/shuyuan_guard.log`、`/local/tmp/shuyuan_cross_owner.log`、`/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_diag.log`。

2026-12-13 审批 TTL 过期使用 `system_CR11.img` + 由 `userdata.img` 新复制的 `userdata_CR11_clean10.img`：root 建 T4 并挂接，system 申请 `deadline:T4` 凭证，root 批准后 system 等 320 秒（> 300 秒 TTL）再调 `SetTaskDeadlineWithApproval(T4)`，返回 `-4`，断言 `ttl_expired_approval_denied=ok`、`[shuyuan-ttl] result=PASS`；同轮十项 CR-010 与六项 V2 仍全 `ok`，approver 六条批准 `ret=0`，demo/closure/typed/guard/approver/cross_owner 六条 `exit 0`（cross_owner 365 秒退出）。期间修了两个探针问题：① `status_client.cpp` 未转发 `--ttl-expiry-probe`，被当成普通状态查询直接返回 0（首个 clean9 轮 `ttl_probe_rc=0` 但无断言）；② root 批准循环原从固定下标 4 开始，加了 T4 后第 5 行是 `subject`，导致 `approve id=uid:1000 ret=-2`；改为按 `apr_` 前缀筛选凭证后通过。证据：`/root/oh/qemu_CR11_clean10.log`、`userdata_CR11_clean10.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_diag.log`。

### 7.3 构建

x86_64 与 LoongArch64 的 `liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`libheming_service.z.so`、`libheming_interfaces.z.so`、`libjingzhi_service.z.so`、`shuyuan_status` 均构建通过。

### 7.4 授权修复的关闭门槛

- 新增/修改任务读接口：必须有非属主负向 + 属主正向测试；
- 新增/修改资源借入/查询/释放接口：必须有非属主负向测试；
- 新增/修改终态释放顺序：必须有终态与借入并发的回归测试；
- 新增/修改 `task.*`：无审批令牌不得自动 ALLOW；新增审批 IPC 必须有“未确认不放行、效果不匹配拒绝、重放拒绝、队列有上限”四类 host 用例，并在设备侧至少跑一条负向（非特权申请/审批/消费均不通过）；
- 新增/修改属主校验：必须覆盖“特权身份跨属主”负向（CR09 `--cross-owner-probe` 三项）与“属主本人”正向（`owner_finish_ok`），两者同时成立才算不回归；
- 新增 IPC 字符串参数：必须定义上限并测试超限；
- 新增持久化路径：必须有半写/失败注入或明确标注未验证。

### 7.5 百工 file.read 受治理闭环（2026-12-13）

`system_baigong3.img` 由 `system_CR15_wg3d.img` 复制，替换知止服务/接口库（`libjingzhi_service.z.so` 123,928 B、`libjingzhi_interfaces.z.so` 25,168 B），注入 `shuyuan_baigong`（51,744 B）与 cfg；userdata 从 `userdata_CR15_clean0.img` 新复制。

设备结果：`[shuyuan-baigong] result=PASS`；任务 `T-1797179011818660-151-1`、collab `C-3001`、approval `apr_1a0d7c4b0e0a5c1e`；私有文件 34 B、内容 SHA-256 `26a0da88f2bb75e50279f194d7b8609170c7988bf90be9d8afb2b2f927d741c7`。`baigong_public_read_allow` / `private_request_pending` / `unconfirmed_pending` / `approve_ok` / `execute_allow` / `receipt_digest` / `finish_done` / `no_approval_pending` / `replay_denied` / `shell_denied` / `mismatch_denied` / `disguise_denied` / `audit` 全 `ok`。主机安全核心当轮 `70/70 PASS`；2026-12-14 补任务属主与未接线用例后 `73/73 PASS`。

任务属主绑定（2026-12-14）：`LegacyPreAuthorizeBridge` 增加 `TaskOwnerLookup`，`JingzhiService::OnStart` 注入 `samgr -> LINGTAI_SA_ID(9901) -> GetTaskOwner`；策略评估前校验 `ownerUid == callerUid`，查询失败/任务不存在/属主不同一律 `DENY`；**未注入 lookup 也 `DENY`**，不再因漏接线而静默跳过。`system_baigong5.img` + 干净 `userdata_baigong_owner4.img` 上，百工仍 `result=PASS`（任务 `T-1797181595664726-157-2`、approval `apr_e529e8e757db29eb`）；system 对 root 的 T1 调 `AuthorizeToolCall(file.read,T1)` 得到 `ret=0 verdict=1 reason=task owner mismatch`，`structured_cross_owner_denied=ok`，`owner-root rc=0`、`owner-system rc=0`、`shuyuan_guard_test exit 0`。证据 `evidence/2026-12-14-structured-task-owner/`。

审批人分离（2026-12-14）：`system_baigong8.img` + 干净 `userdata_baigong_owner10.img` 上，system(1000) 建自己所属任务并申请私有 `file.read`，自批返回 `-4`；root(0) 独立 `Approve` 返回 `0`；root 用自己的 UID 消费 system 的已批准凭证返回 `verdict=DENY reason=task owner mismatch`；system 消费返回 `verdict=ALLOW reason=approval consumed, approver uid=0`，读取 34 B、SHA-256 `26a0da88...`，重放 `DENY`。三段式 `structured_request_pending` / `structured_system_self_approve_denied` / `structured_root_approve_ok` / `structured_root_cannot_consume_other_task` / `structured_cross_uid_approval_allow` / `structured_cross_uid_read_ok` / `structured_cross_uid_replay_denied` 全 `ok`，`owner-root rc=0`、`owner-system rc=0`、guard exit 0。同轮百工 `result=PASS`、`baigong_shell_denied=ok`、`baigong_disguise_denied=ok`，干净 userdata 下 typed exit 0。证据 `evidence/2026-12-14-structured-approver-separation/`。

派发预占（2026-12-14）：上一条留下的“状态查询与派发两次 IPC”确实可被利用。`system_dispatch_atomic14.img` + 干净 `userdata_dispatch_atomic20.img` 上，`ILingtaiService` 尾部追加 `BeginDispatch` / `AbortDispatch`（只对 root / system 开放），在同一互斥锁内完成“检查 + 置 `dispatched` + 记 `collabId` + 记预占前状态”，`AbortDispatch` 按 `collabId` 精确回滚；和鸣删除状态预检，改为“本地占位 → 原子预占 → 失败撤回”，派发资格的唯一判定点变成灵台。设备断言 `dispatch_reserve_ok`（`0`）、`dispatch_double_reserve_denied`（`-7`）、`dispatch_wrong_abort_denied`（`-7`）、`dispatch_abort_ok`（`0`）、`structured_pending_dispatch_denied`（`-4`）、`structured_post_approval_dispatch_ok`（`0`/`C-3005`）、`structured_redispatch_denied`（`-7`）全 `ok`；百工 `result=PASS`、v2 / CR-010 全 `ok`、各服务 `exit 0`、无 `Kernel panic`。证据 `evidence/2026-12-14-lingtai-dispatch-reservation/`。

派发锚定（2026-12-14）：预占解决了“谁能派发”，但没有解决“派发是不是必须存在”。核对发现百工的 `PrepareTask` 丢弃了 `DispatchPlan` 返回的 `collabId`，执行路径只问知止，因此跳过和鸣也能执行。`system_dispatch_verify15.img` + 干净 `userdata_dispatch_verify21.img` 上，`ILingtaiService` 尾部追加 `VerifyDispatch`（不存在 `-2`、`collabId` 空 `-3`、非特权 `-4`、预占不匹配或已终态 `-7`、匹配 `0`）；百工执行收敛到 `ExecuteRead`，顺序固定为 `VerifyDispatch` → 知止授权 → 读文件。设备断言 `baigong_undispatched_execute_denied`（只立案+挂接不派发，`-7` stage=1）、`baigong_wrong_collab_denied`（`-7` stage=1）、`baigong_execute_allow`（错 collab 之后仍读到 34 B、`26a0da88...`，说明凭证未被误耗）、`dispatch_verify_ok`（`0`）、`dispatch_verify_wrong_denied`（`-7`）全 `ok`；百工 17 项全 `ok`，v2 / CR-010 / 结构化消费全 `ok`，各服务 `exit 0`，无 `Kernel panic`。实现陷阱：不能按 `status == "dispatched"` 判——知止消费审批后会把状态改写成 `approved`，派发关系由 `dispatchCollab` 独立表达。证据 `evidence/2026-12-14-dispatch-verify-anchor/`。

ABI 回归：首版把 `AuthorizeToolCall` 插在 `IsReady` 后，旧 `shuyuan_status` 虚表错位并 segfault；移到 `IJingzhiService` 末尾后，保留旧 `shuyuan_status` 二进制的运行不再 segfault，`shuyuan_guard_test exit 0`。证据 `evidence/2026-12-13-baigong-file-read/qemu-baigong-prefix.log` 与 `qemu-baigong-fix.log`。

审计身份盖章（2026-12-14）：核对 CR-014 时发现上一版写错了——非特权调用方在 `AuthorizeToolCall` 入口就被 `untrusted caller uid=` 拒掉，真正裸奔的是 `Audit(record)`：只做空串检查，任何 uid 都能往哈希链追加任意文本。本轮改为服务端按 `GetCallingUid/Pid` 盖章，拒 `uid:` 自报前缀（`-4`），并追加 root-only 的 `GetAuditTail`（消息码 8）。设备 `system_audit_stamp17.img` + 干净 `userdata_audit17.img`：`baigong_audit_stamped=ok ret=0 lines=8`，尾部末行 `598b91b5412d2a9b recorded uid:0 pid:135 baigong probe task=T-...-181-3 result=PASS`；guard（uid 2000）三项新断言走退出码 57/58/59，`exit 0` 即全过。同轮做**旧客户端 + 新库 ABI 回归**：`system_abi_regress16.img`（新库 + `atomic14` 里的旧 `shuyuan_status` 97,216 B / 10 槽虚表），七个客户端进程全 `exit 0`、无 `segfault`、`structured` / `cross-owner` / `v2` 三份探针 `result=PASS`。证据 `evidence/2026-12-14-audit-identity/`。

审计落盘与启动回放（2026-12-14）：INV-11 只解决了“谁写的”，没解决“重启还在不在”。此前审计链纯内存，攻击者重启一次就白拿。本轮 `AuditLog` 以 `0600` 追加写、每条 `fdatasync`，记录序列化成 14 个字段各做十六进制编码、`\t` 分隔单行（分隔符与换行都进不了记录边界）；`AuditChain::Restore` 先 `VerifyRecords` 再替换内存链；`ConfigureAuditLog` 把“文件不存在（全新设备，清链）”与“存在但校验不过（`auditFaulty_`，不覆盖原文件）”分开，后者让四个授权入口一律 `DENY reason="audit log unavailable"`。host `89/89`（`TestAuditPersistence` 15 项）。设备同一张 `system_audit_persist19.img` 跑三次：boot1 干净 userdata → `audit_boot_seq=0`、百工 19/19 `ok`、落盘 55 条（seq 0–54，37,026 B）；boot2 把这份 `audit.log` 原样回填新干净 userdata → `audit_boot_seq=55`、19/19 `ok`、续到 110 条（`55` 正好是 boot1 最后一条 54 的下一条，证明回放的是磁盘那条链而不是新起一条）；boot3 改掉第 1 条 `resource` 首字符一位 → `audit_boot_seq=-1`、首条授权 `ret=-4 v=1 reason=audit log unavailable`、`result=FAIL`（预期），篡改文件 `sha256` 未变（没被服务覆盖）。证据 `evidence/2026-12-14-audit-persistence/`。

边界：5.1 的百工探针仍是 root 单进程自批；5.2 已补 system 申请 / root 批准 / system 消费，但审批人仍只有 root 一个 UID，无多级审批、双人规则、审批 UI 与持久化/外部锚定；凭证仅内存；任务属主绑定不等于证书身份，`subject` 仍是自报值——但非特权在入口即被拒，自称只存在于 root/system 受信面内（CR-014 已收窄，不再是“任意进程可冒充”）；审计已按调用方 UID 盖章（INV-11）并落盘回放（INV-12），但原文仍是自由文本、无签名/无 WORM/无外部锚定，本地 root 可整链重算重写，取证价值受 INV-5 限制；百工只实现 `file.read`，回执是字符串而非 typed receipt；派发锚定只覆盖百工这一个执行入口；未做真实掉电/内核崩溃、3A6000 真机。完整说明见 [`42-百工首个受治理能力闭环.md`](42-百工首个受治理能力闭环.md)。

---

## 8. 非目标与未决问题

**非目标（本文件不授权）：**

- 不把 TEE、安全启动、HVB/dm-verity 写成已实现；
- 不把 SELinux 写成已 enforcing；真机 `build_selinux=false`；
- 不把内存审计链写成 WORM；
- 不把 `root` 跨属主写成租户隔离；
- 不把 QEMU x86_64 结果写成 3A6000 真机结果。

**未决问题：**

1. 审计 WORM/外部锚定/签名是否作为 P0 阻塞项（落盘与启动回放已于 2026-12-14 落地，见 INV-12）；
2. `/data/local/tmp` WAL 回退是否保留；
3. `task.*` 已 fail-closed 到 `NEEDS_APPROVAL`，签发/确认/一次性消费 IPC 已在代码中闭环，审批人工具已在 QEMU 上跑通 root 自批；CR10 已跑通跨 UID 三段式（system 申请 → root 审批 → system 持凭证）。仍待定：审批 UI、审批存储持久化、独立 approver UID（示例 1050）、审批超时/撤销策略；
4. CR-004 的 QEMU 4 轮并发是否足够，是否补真机/多轮压力；
5. CR-005 的执行层接线已落地到五个任务写动作（和鸣 `DispatchPlanWithApproval`、令终 `FinishTaskWithApproval` / `AttachTaskWithApproval` / `SetTaskDeadlineWithApproval` / `TransitionTaskWithApproval`，均尾部追加虚方法）；资源借入/释放只有统一网关的 fail-closed，尚无 `*WithApproval` 变体。灵台 PENDING 锁已落地：`AuthorizeToolCall` 回写 `pending_approval` / `approved`，和鸣派发前拒绝 `pending_approval`；派发资格判定已收进灵台 `BeginDispatch` 的锁内（双派发 / 错配回滚 `-7`），QEMU owner11 与 dispatch-atomic 均已验证。仍待定：审批消费与预占是否做跨 SA 两阶段提交（当前失败只作废凭证、不误放行）、`SubmitIntent` 的能力声明/白名单、完整合法状态转移表、`PENDING→EXECUTING` 的宏观拦截；降级伪造（`shell.exec` 伪装 `file.read`）已在百工设备探针跑通（`baigong_disguise_denied=ok`），但只覆盖 `file.read` 执行器，不是全局策略证明；
6. LAN 池的网关、租户标识、WAL 目录隔离方案；
7. 3A6000 真机 SELinux enforcing 与性能预算。

---

## 9. 变更控制

1. 任何新增 SA IPC 方法，必须在本文件第 3 节增加/更新不变量，并给出负向测试 ID。
2. 任何授权修复，必须在 `17-漏洞与Bug审计.md` 留下“代码位置 + 测试证据 + 未覆盖边界”。
3. 任何“已关闭”结论，必须同时满足：代码、主机测试、QEMU guard（授权类）、文档四处一致。
4. 不允许用“主机测试通过”替代 QEMU 授权证据；也不允许用“QEMU 一次通过”替代真实掉电/崩溃证据。
5. 本文件与 `26` 冲突时：`26` 是目标态，本文是当前可验收边界；不得用本文限制 `26` 的长期目标，也不得用 `26` 的目标态给当前实现背书。
