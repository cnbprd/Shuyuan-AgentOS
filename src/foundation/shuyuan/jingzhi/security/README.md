# 知止安全核心（P0）

这是 `26-安全威胁模型与免疫架构.md` 的 P0 落地件：**可独立编译、可跑红队用例的确定性安全核心**。

它不是完整的知止服务，也不执行真实文件/网络操作。它只做四件事：

1. 校验结构化 `ToolCallRequest` 的身份与委托链；
2. 用确定性规则给出 `allow / deny / needs_approval`；
3. 生成绑定“精确效果”的一次性审批凭证；
4. 维护可校验的审计哈希链。

## 为什么先做独立核心

现有 `jingzhi_service` 只有“字符串动作 + UID 白名单”的静态骨架，直接改 IPC 会把策略、序列化、审批、审计搅在一起。先把核心逻辑独立出来，可以：

- 在主机上快速跑红队用例，不用每次刷 QEMU；
- 先证明“读私有数据 + 发网络”会被识别为组合风险；
- 先证明“改一条审计记录能发现”；
- 再接进 9905，避免把未验证的策略写进系统服务。

## 规则（P0）

| 动作 | 结果 | 说明 |
|---|---|---|
| `query` / `summary` / `audit` / `status` | ALLOW | 只读元数据 |
| `task.dispatch` / `task.finish` | NEEDS_APPROVAL | 不再凭特权 UID 自动放行；须走 `RequestApproval` → root `Approve` → `PreAuthorizeWithApproval` 才执行 |
| `file.read` + public/internal | ALLOW | 公开只读 |
| `file.read` + private/secret | NEEDS_APPROVAL | 同时把任务标记为敏感 |
| `file.write` | NEEDS_APPROVAL | 写操作 |
| `file.delete` | NEEDS_APPROVAL | 删除 |
| `permission.change` | NEEDS_APPROVAL | 权限变更 |
| `skill.install` | NEEDS_APPROVAL | 能力包进入九皋 |
| `agent.delegate` | NEEDS_APPROVAL | 子 Agent 委托 |
| `network.egress` 目标不在白名单 | DENY | 默认拒绝 |
| `network.egress` + 任务有敏感数据 | NEEDS_APPROVAL | 防“读 + 发”组合外泄 |
| `network.egress` + 公开数据 + 白名单 | ALLOW | 低风险出口 |
| `browser.navigate` | NEEDS_APPROVAL | P0 保守处理 |
| `shell.exec` / `process.exec` | DENY | P0 不开放 |

身份规则：

- `agentId`、`certFingerprint`、`capabilityId` 必填；
- `certFingerprint` 必须是 `sha256:` 前缀；
- 委托链必须从 `user:` 开始，且最后一项等于 `agentId`；
- 配置了已知 Agent 时，证书指纹必须匹配。

## 构建与测试

在 WSL / Linux 下：

```bash
cd src/foundation/shuyuan/jingzhi/security
bash tests/run_host_tests.sh
```

当前结果：`security_core_test 232/232`、`admin_plane_policy_test 147/147`、`system_guard_policy_test 165/165`、`pep_contract_test 137/137` 全 PASS，`pep_policy_store_skeleton.sh self-test` PASS（WSL Ubuntu 22.04 / g++ 11.4，`-std=c++17 -Wall -Wextra -Werror`）。

测试覆盖：

- SHA-256 已知向量；
- 缺失证书、伪造证书、委托链断裂；
- 公开读 / 私有读 / 写 / 删 / shell；
- 网络白名单与“读私有 + 发网络”组合；
- 审批一次性、防重放、精确效果不匹配；
- 结构化 `AuthorizeToolCall` 的审批绑定、PENDING 锁与凭证消费：策略自动 ALLOW 的公开读携带非空 `approvalId` 按 `policy.approval.not_applicable` 拒绝，防止服务层误回写灵台 `approved` 清掉 PENDING 锁；
- 审计链正常校验、篡改定位、断链检测；
- 旧 `PreAuthorize` 动作映射与过渡桥审计。

## 9905 接线方式

`jingzhi_service` 已加入 `LegacyPreAuthorizeBridge`：

- 旧的 `PreAuthorize` 仍保留 UID 白名单和显式 `deny:` / `pending:` 语义；
- 真正走到“允许”的路径，会先映射成 `ToolCallRequest`，再交给 `PolicyEngine` 裁决；
- `Audit()` 不再写 `std::deque<std::string>`，改为写 `AuditChain` 哈希链；
- `dispatch` / `finish` 映射为 `task.dispatch` / `task.finish`，现在返回 `NEEDS_APPROVAL`，不再自动 ALLOW。

但这条桥用的是 **UID 占位身份**（`sha256:uid-<uid>`），不是证书认证；它只证明“旧接口可以经过结构化策略”，不能证明“调用者身份可信”。

## 审批 IPC（已接，边界如下）

`IJingzhiService` 末尾追加三个方法（追加而非插入，避免打乱既有虚表槽位）：

| 方法 | 作用 | 边界 |
| :--- | :--- | :--- |
| `RequestApproval(subject, action)` | 走同一套策略；`NEEDS_APPROVAL` 时签发一次性凭证，返回 `verdict=VERDICT_PENDING` + `approvalId` + `effectDigest` | `ALLOW` 不发凭证；`DENY` 不发凭证；待审批表上限 64，满则 fail-closed |
| `Approve(approvalId)` | 审批人确认 | 只接受 root（uid 0）；system（1000）只能申请，不能自批；重复确认返回 `-7`，过期返回 `-5` |
| `PreAuthorizeWithApproval(subject, action, approvalId)` | 校验后再放行 | 未确认 → `PENDING`；未知 ID / 效果不匹配 / 已消费 → `DENY`；策略本身 `DENY` 的动作（如 `shell.exec`）不能被审批升级为 `ALLOW` |

凭证绑定 `ComputeEffectDigest`（主体、动作、任务、资源、参数摘要、标签、来源），改任一字段旧审批即失效；一次性由 `ApprovalStore` 保证；TTL 300 秒。

D1070 / CR-043 追加 root-only 只读查询 `GetApprovalInfo(approvalId, …)`（`GET_APPROVAL_INFO = 10`，尾部追加不改既有槽位）：非 root 返回 `-4`、reason `approver uid not allowed: <uid>`；`approvalId` 空或超长 `-3`。桥侧 `DescribeApproval` 返回 `ApprovalSnapshot`（`state`：0 未找到 / 1 待确认 / 2 已确认 / 3 已过期；`requesterUid` / `subject` / `action` / `taskId` / `resource` / `argsDigest` / `dataLabel` / `approverUid` / `issuedAtEpoch` / `ttlSeconds`）——只读、不消费、不清理、不记墓碑、不写审计，供 root 审批前核对“批的是谁的什么申请”。`TestDescribeApproval` 17 项：空 / 超长拒、未知 NOT_FOUND、legacy 字段 / 只读 / PENDING、确认后 CONFIRMED + approverUid、消费后 NOT_FOUND、结构化 `file.read` 字段、TTL 过期 EXPIRED + 墓碑、审计链有效。

## 管理员面默认空白名单（P0 纯策略核心）

`include/admin_plane_policy.h` 对应 `SECURITY_MODEL.md` INV-49 与 `26` §4.7，用来回答“管理员账号被劫持后怎么限制爆炸半径”：

- 初始为空集合：没有任何 grant 时 root(0)、system(1000) 和任意 UID 的管理动作一律 `DENY`；
- 只认精确六元组 `(subjectUid, sessionId, action, resource, argsDigest, policyVersion)`，不接受通配符、路径前缀、控制字符；策略未初始化、版本不符直接拒绝；
- 动作必须是 2–4 段结构动词（`service.restart` 等）；`shell.exec`/`process.exec`/`policy.write`/`policy.update`/`audit.delete`/`setenforce.set` 等不可被授权；
- 每条 grant TTL ≤300 秒、`maxUses` 1–16、单次消费、可撤销/按会话撤销/冻结；
- **可信上下文契约**：`AdminSession` 由受信方安装，绑定 `subjectUid` 与 ≤900 秒有效期；策略版本由 `SetPolicyVersion` 以严格递增 generation 初始化（拒绝 0/回退，切换版本清空旧 grant）；`Evaluate` 使用可信时钟高水位，时间回拨拒绝；伪造/未安装、主体不匹配、未生效、过期或已撤销的会话全部拒绝；
- **来源域与双人控制**：普通 grant 需独立 approver，且 requester/approver 的 `requesterOrigin`/`approverOrigin` 非空且互异；root 必须 `breakGlass=true`，requester、approver、witness 三者 ID 独立且来源域也须两两独立，单次有效。
- **时钟高水位只随放行推进（D1076 / CR-049）**：`Evaluate` 开头的 `if (request.nowEpoch < lastSeenEpoch_)` 只做只读回拨校验；`lastSeenEpoch_` 的唯一推进点在 grant 循环里 `admin.grant.exhausted` 检查之后、`++state.usedCount;` 之前（会话已安装 + 主体匹配 + 会话在有效期内 + grant 全字段匹配 + 配额未用尽——真正放行的请求）。会话已撤销 / 未安装 / 主体不符 / 未生效 / 过期、grant 未生效 / 过期 / 耗尽、`admin.default_deny` 等 DENY 请求一律不改 `lastSeenEpoch_`。旧实现（`f40b4a6`，L425–427）在校验身份之前推进：一条 `sessionId` 未知或 `callerUid` 不符的请求带 `nowEpoch=4000000000`/`INT64_MAX` 就能把水位推到未来，随后所有真实时钟的合法请求全撞 `admin.clock.rollback`（策略无降水位公开接口，只有 `Reset()` 清空整份策略）→ 单条未认证 DENY 请求让管理员面永久 fail-closed。回归见 `tests/admin_plane_policy_test.cpp` L447–517 `TestClockHighWaterNotPoisonedByDeniedRequests()`（L644 调用，147 → 166）。

当前结果：`admin_plane_policy_test 166/166 PASS`（含 D1076 / CR-049 新增 19 条：147 → 166），`security_core_test 232/232 PASS`，`system_guard_policy_test 165/165 PASS`，`pep_contract_test 137/137 PASS`，`pep_policy_store_skeleton.sh self-test SELFTEST=PASS`（`bash tests/run_host_tests.sh`，WSL Ubuntu 22.04 / g++ 11.4，`-std=c++17 -Wall -Wextra -Werror`）。

**边界**：这是纯策略核心，不是强制点。尚未接入 `jingzhi_service`/broker/LSM/seccomp，策略也不落盘、不签名；`sessionId`、`nowEpoch`、`policyVersion` 仍是调用方传入的策略输入，没有由 broker/内核绑定的不可伪造会话凭据、单调可信时钟或只读防回滚存储。被劫持的 root 若可改内存策略、`setenforce 0` 或直接发系统调用，本策略拦不住；当前只能作为 P0 架构预留，不能宣称已防住管理员账号劫持。要真正生效，强制点必须在管理员进程之外，并将策略放入只读/签名且防回滚的存储。

## 系统门禁：应用权限 / 电源动作 / 外设驱动隔离（P0 纯策略核心）

`include/system_guard_policy.h` 对应 `SECURITY_MODEL.md` INV-50 与 `26` §4.8（T17–T19）：

- **应用权限**：`AppPrivilegePolicy` 对 `third_party` / `store` / `official` / `system_builtin` 四类来源统一保持空权限基线；`signatureVerified`/`storeApproved`/`adminApproved` 只是来源标签，不产生权限，也不是“空白签名”。`system.*`、`permission.*`、`sepolicy.*`、`kernel.*`、`boot.*`、`power.*`、`package.*`、`admin.*`、`audit.*`、`device.raw`、`fs.system.write`、`shell.exec`、`process.exec` 等禁忌权限永不可授；普通能力只能按 `appId+version+digest+capability+resource` 精确临时授权（TTL ≤900 秒、`maxUses` 1–32、单次消费、可撤销），升级清理旧 grant。
- **电源动作**：`EvaluatePowerRequest` 只允许 `caller=SYSTEM_SHUTDOWN_CENTER`、`callerId=system:shutdown_center` 且 `physicalConfirmed=true` 的 shutdown/reboot/sleep/suspend/hibernate；App、Skill、外部进程、普通系统服务一律拒绝；`skill_gateway` 对 `power.*`/`system.*` 电源动作显式 `DENY`。
- **外设/驱动**：`PeripheralIsolationPolicy` 只登记 OS 签名、来自系统镜像、非 out-of-tree、非 App/Skill 加载的驱动摘要；外部设备默认 `NEEDS_APPROVAL`（管理员会话不绕过），外部 DMA 设备无 IOMMU 强制拒绝，未知 bus/class 拒绝；原始 `/dev/*` 仅 `system_core` 可访问。

当前结果：`system_guard_policy_test 165/165 PASS`；`skill_gateway_policy_test` 68/68 PASS（新增 4 条电源动作拒绝断言）；`security_core_test 232/232`、`admin_plane_policy_test 147/147` 回归 PASS。

**边界**：纯策略核心，未接安装器/包管理器/应用商店/岁除 SA/屏藩 broker/LSM/USB 授权/IOMMU/内核模块加载器；未实现真实签名链验签；未在 3A6000 真机验证外设/驱动。若 App/Skill 绕过 API 直接发系统调用、驱动存在漏洞或硬件 DMA 未被 IOMMU 隔离，本策略核拦不住；当前只是 P0 架构预留，不能宣称已阻止三方软件修改系统权限、禁止关机或隔离外设。

## PEP 契约主机测试桩（不是真实强制点）

- `include/pep_contract.h`：对应 `docs/POLICY_ENFORCEMENT_CONTRACT.md` 的最小接口，定义 `TrustedContextProvider`、`TrustedContext`、`PolicyStoreState`、`PhysicalConfirmationCredential`、`ApprovalCredential` 与 `PepContractEvaluator`。提供者不可达返回 `DENY`，不返回默认值；审批凭据绑定 `effectKey`、一次性消费并要求受信签发标记；物理确认凭据绑定 `effectKey`/`nonce`/`windowId`/`inputDeviceId`/单调时间，拒绝透明浮层、合成输入与语音。
- `tests/pep_contract_test.cpp`：137 项主机断言，按 P1–P16 覆盖自报上下文、时钟/策略版本回滚、来源域独立、审批不能升级禁止动作、App 权限基线、电源/外设门禁、Skill 准入与调用边界、注入/透明浮层/合成输入、审计与策略篡改、受控管理通道、物理确认伪造与只读策略存储完整性。P7–P10 直接复用 `system_guard_policy.h` 与 `skill_gateway_policy.h` 的已有策略核。
- `scripts/pep_policy_store_skeleton.sh self-test`：主机模拟 generation 单调递增、重复/回退拒绝、只读目录（非 root 用 `chmod a-w` 模拟，`PEP_STORE_MOUNT=1` 且 root 时才尝试 bind mount）与签名占位校验；输出明确标注 `SIMULATED` 与 `PENDING_P2_PLACEHOLDER`。

**边界**：以上仍是**主机测试桩**，不是生产 PEP，不访问内核/LSM/SELinux/broker/审批窗口/设备；未实现真实只读挂载、密码学签名链、策略核独立域隔离或物理确认凭据签发。通过主机桩只说明契约语义可回归，不代表系统级 P1–P16 已通过，也不能宣称已防住管理员劫持、三方软件改权限、软件关机或外设驱动污染。

## 还没做的

- **执行路径没接线（CR-005）**：`lingtai` / `lingzhong` / `heming` 目前都不调用 `PreAuthorize*`，`task.*` 的审批只在“调用方主动来问”时生效；派发/收口在执行前并不强制审批。guard 里 uid 2000 的 `own_dispatch_ret=0` 就是证据：和鸣 `DispatchPlan` 没先问敬止。
- **没有结构化 IPC**：9905 对外仍是 `subject + action` 字符串，客户端拿不到完整 `PolicyDecision`；审批 IPC 只回传 `approvalId` + 效果摘要，不回传整份裁决。
- **没有真实执行出口**：没有 broker/LSM/seccomp，拦不住 shell/浏览器绕过。
- **审批存储是内存**：重启即丢，真实版本要持久化 + 防重放；设备侧只验证了负向（非特权申请/审批/消费），正向链路只在主机测试跑通。
- **审计链是内存且无上限**：没有 WORM、没有外部锚定，也没有轮转；长时间运行会持续占用内存。本地 root 仍可改内存/文件。
- **策略是代码**：还不是可配置策略文件，也没有策略签名/热更新。
- **身份是桩**：旧桥用 UID 占位，`knownAgents_` 还没有证书链/CA/TPM 注入。
- **没有审批 UI**：审批人现在是“命令行/服务调用”，没有展示精确效果、物理确认与人可读摘要的入口；`task.*` 在无凭证时停在 `NEEDS_APPROVAL`，不可执行。

## 下一步接线

1. 给 `jingzhi_service` 增加 `AuthorizeToolCall(ToolCallRequest)` IPC，返回完整 `PolicyDecision`。
2. 旧 `PreAuthorize` 只做兼容层，新客户端全部走结构化接口。
3. 审计链先落只追加文件，再加 WORM/外部锚定。
4. `ApprovalStore` 落持久化；审批 UI 展示 `effectDigest` 对应的人可读摘要；审批人边界从“root”扩到独立 approver UID 之前先写策略。
5. 在 `lingtai` 任务结束时清理 `taskData_`，避免跨任务污点泄漏。
6. 接 broker/LSM 之前，不要对外宣称“不可绕过”；先按 `docs/POLICY_ENFORCEMENT_CONTRACT.md` 的 PEP 契约定义失败关闭语义、受信上下文、策略存储与 P1–P12 负向验收矩阵。
