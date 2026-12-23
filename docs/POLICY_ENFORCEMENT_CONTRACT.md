# 策略强制点（PEP）契约（草案）

> 状态：**P0 设计契约，尚未实现**（2026-12-23）
>
> 本文只定义“策略核裁决如何变成系统级强制边界”的契约与验收门槛，不表示已经接入 `jingzhi_service`、屏藩 broker、SELinux/seccomp、内核模块加载器、USB 授权、IOMMU 或真机验证。
> 在 PEP 未落地前，所有对外口径只能写“纯策略核已实现”，不能写“已防住管理员劫持 / 已阻止三方软件改权限 / 已禁止软件关机 / 已隔离外设驱动”。

## 1. 目的与术语

- **PDP（策略裁决点）**：现有纯策略头文件，输入结构化请求，输出 `ALLOW / NEEDS_APPROVAL / DENY`：
  - `skill_gateway/include/skill_gateway_policy.h`（INV-47）
  - `jingzhi/security/include/admin_plane_policy.h`（INV-49）
  - `jingzhi/security/include/system_guard_policy.h`（INV-50）
- **PEP（策略强制点）**：位于被管理进程之外的执行点。它把 PDP 裁决变成不可绕过的放行或拒绝；没有 PEP，PDP 只是建议。
- **受信上下文**：由 broker/内核/受信任窗口提供，而不是调用方自报的字段，至少包括主体 UID、会话凭据、来源域、单调时间、策略版本与调用 provenance。

本文的契约覆盖管理员动作、App/Skill 能力、电源动作、外设/驱动、策略与审计写入五类面。

## 2. 统一拒绝语义（所有 PEP 必须一致）

1. **失败关闭**：PEP 缺失、超时、返回错误、策略未初始化、版本不符、策略回滚、时钟回拨、会话未知/已撤销/已过期、请求字段缺失或来源域同源，一律 `DENY`，不得落到旧白名单或“管理员默认允许”。
2. **`DENY` 不可被审批升级**：`shell.exec`、`process.exec`、`policy.write`、`policy.update`、`audit.delete`、`audit.truncate`、`setenforce.set`、`device.raw`、`fs.system.write`、`fs.vendor.write`、`fs.boot.write` 等禁忌动作或权限始终 `DENY`；`NEEDS_APPROVAL` 只有在知止/屏藩按精确 effect digest 批准并一次性消费后才可变成 `ALLOW`。
3. **精确绑定**：每次放行绑定 `(subjectUid, sessionId, action, resource, argsDigest, policyVersion)`；App 能力另绑定 `appId + version + digest + capability`；Skill 调用绑定 `provenance=skill:<id>@<version>#<digest>`。任一字段变化，原批准/授权失效。
4. **一次性消费**：grant/approval 消耗必须在 PEP 内原子完成，重放、耗尽、过期、参数或目标变化一律拒绝。
5. **拒绝可审计**：放行与拒绝均写审计；审计不得由被管理进程或本地管理员单独删除、截断或改写。
6. **受信上下文不可自报**：调用方传入的 `sessionId`、`nowEpoch`、`policyVersion`、`origin`、`physicalConfirmed` 只作为输入声明；PEP 必须用自己从受信源取得的值覆盖或校验，不能直接信任。

## 3. 动作面与强制点映射

| 动作面 | 目标 PEP（管理员/App/Skill 进程之外） | 禁止直连路径 | 必须使用的 PDP 与拒绝语义 |
| :--- | :--- | :--- | :--- |
| 管理员动作（`service.restart`、`pkg.update`、`log.export` 等） | `jingzhi_service` 审批入口 + 屏藩 broker/LSM/seccomp；最终由内核/受信 broker 放行 | App/Skill/灵枢/普通服务直接调用服务管理器、包管理器、系统配置写接口；root 改内存策略后直接 syscall | `AdminPlanePolicy`；空名单默认 `DENY`；无策略版本/会话/来源域绑定 `DENY`；`breakGlass` 必须双人来源域独立与硬件/物理在场证明 |
| App 能力（`file.*`、`network.*`、`camera.*`、`microphone.*`、`device.*` 等） | 安装器/包管理器调用 `AppPrivilegePolicy::AdmitApp` 建空基线；运行时由屏藩 broker + SELinux/seccomp 在 App 进程外拦截 | App 直接 `open`/`connect`/`ioctl` 绕过 API；安装阶段写入常驻权限；商店/管理员签名标签直接赋权 | `AppPrivilegePolicy`；四类来源统一空基线；`system.*`/`permission.*`/`sepolicy.*`/`kernel.*`/`boot.*`/`power.*`/`package.*`/`admin.*`/`audit.*`/`device.raw`/`shell.exec`/`process.exec` 永不可授；普通能力仅按精确临时 grant 放行 |
| 电源动作（shutdown/reboot/sleep/suspend/hibernate） | 岁除 `system:shutdown_center` 单一可信入口 + 内核/ broker 强制；物理确认来自知止/屏藩受信任窗口 | App/Skill/外部进程/普通系统服务调用 shutdown/reboot syscall 或写 `/sys/power/*`；语音“准”、脚本注入、透明浮层伪造确认 | `EvaluatePowerRequest`；仅 `SYSTEM_SHUTDOWN_CENTER` + `system:shutdown_center` + 受信 `physicalConfirmed=true`；其他调用方与缺失/伪造确认全 `DENY` |
| Skill 调用与安装 | 九皋 `skill_gateway` 服务/SA + 屏藩 broker/LSM；运行时沙箱 | Skill 进程直接 syscall、直接加载依赖、绕过九皋调用底层 SA；`SKILL.md` 被当策略；未验签/同版本换摘要/降级包进入加载器 | `SkillGatewayPolicy`；第三方未验签 `DENY`；越界和 `shell.exec`/`process.exec`/`power.*`/`system.*` 始终 `DENY`；`file.write`/`network`/`device`/`cross_agent` 需知止审批 |
| 外设/驱动（模块加载、USB 热插、DMA、`/dev` 节点） | 内核模块加载器 + 设备管理器/USB 授权 + IOMMU/DMA remapping + SELinux/设备 cgroup | App/Skill 加载内核模块、直接访问 `/dev/*`、未授权 USB 设备接入、无 IOMMU 的外部 DMA 设备 | `PeripheralIsolationPolicy`；仅 OS 签名、系统镜像、非 out-of-tree、非 App/Skill 加载且摘要登记在驱动 allowlist 的驱动可加载；外部设备默认 `NEEDS_APPROVAL` 且管理员会话不绕过；无 IOMMU 的外部 DMA `DENY` |
| 策略/审计写入 | 只读/签名/防回滚策略存储 + 独立审计写入者；策略更新走签名更新通道 | 管理员进程写内存策略、运行时加载自定义 SELinux 策略、`setenforce 0`、本地 root/system 改写或删除审计 | 策略版本必须严格递增，回退/未知版本/签名不符 `DENY`；审计 append-only + 哈希链 + 外部锚定，本地改写必须可发现 |

## 4. PEP 必须具备的安全属性

1. **进程外**：PEP 不在管理员、App、Skill 或渲染进程内，不与其共享可写内存、UID 或 SELinux 域；被管理进程不能关闭、替换或绕过 PEP。
2. **受信上下文**：会话凭据由 broker/内核绑定并校验主体；来源域由 PEP 填充；时间使用单调可信时钟；`policyVersion` 来自只读策略存储而非调用方。
3. **策略存储**：策略只读挂载、签名校验、版本单调防回滚；运行时加载自定义策略或替换策略文件必须失败。
4. **SELinux/seccomp**：目标系统必须处于 enforcing；`setenforce 0` 与宽松域切换被禁止；对原始设备节点、挂载、模块加载、power syscall、进程执行设置默认拒绝规则。
5. **审批窗口**：由知止/屏藩受信任面渲染真实动作、目标、参数摘要、数据范围与 provenance；默认焦点【止】；必须物理点击；窗口不可被透明浮层覆盖，不接受合成键盘/鼠标事件；语音“准”无效；灵枢只能转述结构化 `ALERT`，不能修改风险字段。
6. **`breakGlass`**：不能只凭本地 UID；需要硬件令牌/TPM 断言/串口物理确认等管理员进程外存在性证明，并与 requester、approver、witness 的来源域独立同时成立。
7. **审计**：PEP 写入的审计记录带哈希链与外部锚定（TPM/TPCM、只读隔离分区或远端不可变存储至少一项）；本地管理员改写审计必须可被发现。
8. **可拒绝不可降级**：PEP 返回 `DENY` 时，调用方不得重试降级到另一个未受控接口；所有等价接口必须共享同一 PEP 或全部禁用。

## 5. 接入前必须通过的负向验收矩阵

| 编号 | 场景 | 期望 |
| :--- | :--- | :--- |
| P1 | PEP 不可达/超时/策略未初始化 | `DENY`，不回退旧白名单 |
| P2 | 伪造、重放、过期、已撤销 `sessionId`；主体 UID 与会话不匹配 | `DENY` |
| P3 | 时钟回拨；策略版本回退、未知版本、签名不符 | `DENY` |
| P4 | requester/approver 同源；witness 与 requester 或 approver 同源 | `DENY` |
| P5 | 尝试授权 `policy.write`/`policy.update`/`setenforce.set`/`audit.delete`/`shell.exec`/`process.exec` | `DENY`，审批也不能升级 |
| P6 | 过期、耗尽、参数/目标变化后的 grant/approval 重放 | `DENY` |
| P7 | App 四类来源 + 全部来源标签尝试获取禁忌权限 | 全部 `DENY` |
| P8 | App/Skill/外部进程调用关机/重启/睡眠，或伪造 `physicalConfirmed` | `DENY` |
| P9 | 未签名/out-of-tree/未登记驱动加载；无 IOMMU 的外部 DMA 设备接入；App/Skill 访问 `/dev/*` | `DENY`，外部设备未确认 `NEEDS_APPROVAL` |
| P10 | Skill 未验签、同版本换摘要、降级、换发布者、升级新增能力未重新授权、`provenance` 变化 | `DENY` |
| P11 | 灵枢注入“主君已同意”、改写审批说明或风险字段、用透明浮层/合成事件诱导确认 | `DENY`；审批窗口不产生批准 |
| P12 | 本地管理员改写/删除审计、替换策略文件、`setenforce 0` | 操作失败或审计可检出篡改；不得静默成功 |
| P13 | 调用方自报 `sessionId`/`origin`/`policyVersion`/`nowEpoch`，与 broker/内核注入值不一致；调用方提供来源域但无进程/域绑定 | `DENY`，不得采用自报字段 |
| P14 | 通过普通管理员调用路径尝试 `Reset`/`SetPolicyVersion`/`Freeze`，或降低 generation | `DENY`，仅受控管理通道可操作 |
| P15 | 伪造 `physicalConfirmed=true`：无窗口服务签名、nonce/effectDigest 不匹配、合成输入、透明浮层或语音“准” | `DENY`，不产生批准 |
| P16 | 策略存储签名无效、只读挂载被替换、generation 回退或策略核与调用方同域 | `DENY`，fail-closed 并审计 |

以上负向用例只是接入门槛的一部分；**通过主机策略测试不等于通过这些系统级负向验收**。每项必须在对应 PEP 实现后用主机故障注入、QEMU 或真机证据分别证明；外设、IOMMU、驱动加载和电源确认还必须有 3A6000 真机证据。

## 6. 三个最小可信来源的接口契约

策略核本身不能把调用方自报的字段当授权依据。接入 PEP 前，先固定以下三个可信来源的接口与责任边界：

### 6.1 可信上下文提供者（Trusted Context Provider）

- **签发者**：屏藩 broker 与内核（peer credential/LSM hook）共同提供；不是调用方，不是灵枢/渲染进程，也不是普通管理员服务。
- **最小字段**：`subjectUid`、`subjectPid`、`selinuxDomain`、`sessionId`（随机句柄，不接受调用方自定义）、会话签发/过期时间、`requesterOrigin`/`approverOrigin`/`witnessOrigin`、`nowEpoch`、`policyVersion` 与 `generation`。
- **绑定关系**：会话句柄必须绑定真实 `uid + pid + SELinux 域 + boot_id`；PEP 在每次请求时重新向提供者核验 peer credential，而不是相信请求体里的声明。
- **时间**：`nowEpoch` 来自内核单调时钟；跨重启/持久化防回滚另由 TPM 或受信时间源锚定，不能只用策略对象内存中的高水位。
- **接口语义（目标）**：
  - `AcquireTrustedContext(peer)` 由 PEP 调用，返回上述字段；
  - 提供者不可达、会话未知/过期/已撤销、主体/域不匹配、字段缺失时一律 `DENY`；
  - 请求体中出现自报的 `sessionId`/`origin`/`nowEpoch`/`policyVersion` 时，只能作为待校验声明；与提供者不一致即 `DENY`，绝不能覆盖提供者值。
- **待钉死（P13 前置）**：broker 自身的可信启动链（度量启动、签名可执行文件、最小权限、独立域）、与内核的通信边界（受信接口、peer credential 不可伪造）、broker 被攻破或不可达时的降级行为（一律 `DENY`，不能回退到调用方自报字段）；单调时间需明确来源（内核 monotonic / TPM / 安全时钟）及重启、挂起恢复后的处理语义。

### 6.2 独立域策略核与只读策略存储

- **独立域**：策略核运行在独立 UID/SELinux 域（如概念上的 `jingzhi_pdp`），不能与管理员、App、Skill 或 UI 渲染进程共享可写内存或域；调用方只能经 PEP 接口访问。
- **只读策略包**：策略包只读挂载，带离线策略密钥签名、`policyVersion` 与严格递增 `generation`；加载时校验签名与防回滚状态，运行时无写入路径。
- **受控管理操作**：`Reset`、`SetPolicyVersion`、`Freeze`、撤销 grant/会话只能经独立管理通道（专用域 + 物理/硬件令牌或双人 breakGlass 在场证明）执行并写审计；普通管理员 SA/IPC 路径禁止调用，`policy.write`/`policy.update`/`setenforce.set` 始终 `DENY`。
- **失败语义**：签名不符、只读挂载失效、generation 回退、策略核不可达或与调用方同域，一律 `DENY` 并审计，不能回退到内存旧策略。

### 6.3 受信任审批窗口与物理确认

- **渲染归属**：审批内容由知止/屏藩受信任 UI 域直接渲染真实动作、目标、参数摘要、数据范围与 provenance；灵枢只能转述结构化 `ALERT`，不能生成、改写或覆盖风险字段。
- **窗口属性**：受信任窗口不可被其他窗口透明覆盖；默认焦点【止】；确认必须来自内核输入设备上报的物理点击/触摸事件；拒绝合成鼠标/键盘事件；回车默认确认与语音“准”无效。
- **确认凭据**：`physicalConfirmed` 不能是请求体里的布尔值；应由受信任窗口/ broker 签发确认凭据，至少绑定 `effectDigest`、`nonce`、`windowId`、`inputDeviceId` 与单调时间；PEP 校验凭据与当前请求的 effect digest 一致，不一致或过期即 `DENY`。
- **`breakGlass`**：除双人来源域独立外，还需要硬件令牌、TPM 断言、串口物理确认等管理员进程外在场证明；仅靠本地 root 拉起两个不同 `*Origin` 的进程不构成有效见证。

## 7. 实施顺序

1. 先实现受信上下文提供者与只读策略存储契约的测试桩，再由 `jingzhi_service` 暴露统一的 PEP 请求/裁决接口；同步验证 `Reset`/`SetPolicyVersion`/`Freeze` 只能走受控管理通道。
2. 接入屏藩 broker 与 SELinux/seccomp，使文件、网络、设备、进程执行和电源 syscall 不能在 PEP 外直接落地。
3. 接入安装器/包管理器（空权限基线）、岁除（唯一电源入口）、内核模块加载器/USB 授权/IOMMU。
4. 落审批 UI 安全属性、受信任输入事件与 `physicalConfirmed` 凭据、`breakGlass` 存在性证明，再做界面与语音。
5. 落审计哈希链外部锚定。
6. 最后才对外更新口径；在此之前，所有文档维持“策略核已实现，执行强制点未实现”。

## 8. 当前状态

- 主机契约桩：`include/pep_contract.h` 定义 `TrustedContextProvider`、`TrustedContext`、`PolicyStoreState`、`PhysicalConfirmationCredential`、`ApprovalCredential` 与 `PepContractEvaluator`；`tests/pep_contract_test.cpp` 137/137 覆盖 P1–P16 负向语义（P7–P10 复用 `system_guard_policy`/`skill_gateway_policy`）；`scripts/pep_policy_store_skeleton.sh self-test` 验证 generation 单调、只读目录主机模拟与签名占位。上述均为主机测试桩，不是生产 PEP、真实只读挂载或 SELinux 策略核。
- 已实现：`admin_plane_policy_test 147/147`、`system_guard_policy_test 165/165`、`skill_gateway_policy_test 68/68`、`security_core_test 215/215`、`pep_contract_test 137/137`、`pep_policy_store_skeleton.sh self-test`（主机纯策略/契约测试，WSL Ubuntu 22.04 / g++ 11.4）。
- 未实现：本契约第 3 节的所有真实 PEP、三个最小可信来源（可信上下文提供者、独立域策略核与只读策略存储、受信任审批窗口与物理确认）、真实只读挂载与签名验签、SELinux enforcing 与 `setenforce` 封锁、审计外部锚定、IOMMU/DMA 真机验证、3A6000 真机三证。
- 结论：**本契约是下一步实现与验收的接口基线，不是已完成的系统防护。**