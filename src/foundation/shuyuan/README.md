# 枢元智能体操作系统 · 子系统源码骨架（foundation/shuyuan）

本目录镜像 OpenHarmony 源码树中的部件布局。五个部件骨架均已落地，结构同构；`lingtai/` 为参照样板，其余四层按相同骨架替换了 SA ID、进程名与接口。

公共错误码集中在 `interfaces/innerkits/include/shuyuan_common.h`（`SHUYUAN_OK`、IPC/查找/参数/权限错误码，以及闭环用的 `TIMEOUT / CONFLICT / STATE_INVALID / DEAD_LETTER`），各层接口头经 `#include` 引用，不在层内重复定义；串通测试客户端位于 `tools/shuyuan_demo_client/`，五层状态查询工具位于 `tools/shuyuan_status/`。

## 部件与 SA 分配

| 层 | 部件目录 | SA ID | 进程名 | 动态库 | SELinux 域 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| 灵台（调度中枢） | `lingtai/` | 9901 | `lingtai_service` | `liblingtai_service.z.so` | `u:r:lingtai_service:s0` | 骨架已落地 |
| 监观（感知层） | `jianguan/` | 9902 | `jianguan_service` | `libjianguan_service.z.so` | `u:r:jianguan_service:s0` | 骨架已落地 |
| 和鸣（协作机制） | `heming/` | 9903 | `heming_service` | `libheming_service.z.so` | `u:r:heming_service:s0` | 骨架已落地 |
| 令终（任务闭环） | `lingzhong/` | 9904 | `lingzhong_service` | `liblingzhong_service.z.so` | `u:r:lingzhong_service:s0` | 状态机核心主机 182/182；WAL、4 MiB 快照压缩、压缩前保留 `.archive.1/.archive.2` 两代归档、`ReadArchive` 只读校验、`RestoreWalFile` 离线恢复、TTL、UNKNOWN 对账、死信列表已接；资源账本支持可选 WAL 与终态/TTL/对账超时自动清退，已接 IPC 9/10/11；启动资源对账已接，QEMU fixture 验证终态残留/孤儿租约释放；周期对账代码已接，未单独注入验证；x86_64/LoongArch64 构建链接通过；QEMU `system_Q` 两次启动三条测试均 exit 0，`system_S` 资源/TTL 版本三条均 exit 0；资源/任务 WAL 单探针与压缩已验证；真实掉电/内核崩溃未验；资源 `ReleaseAll` 的 X 追加/fsync 失败已注入 |
| 敬止（治理） | `jingzhi/` | 9905 | `jingzhi_service` | `libjingzhi_service.z.so` | `u:r:jingzhi_service:s0` | 骨架已落地 |

五层均已在 `qemu-x86_64-linux-min` 与 `qemu-loongarch64-linux-min` 上实测发布并通过跨 SA 验收；SELinux 域/标签仍只在源码骨架中，尚未接入产品策略构建（见项目根目录 `17-漏洞与Bug审计.md`）。

非 SA 策略模块：九皋（Skill 网关）P0 纯策略核心位于 `skill_gateway/`，主机测试 `skill_gateway_policy_test 64/64`；只做 manifest/摘要/版本锁定/撤销/能力白名单判定，未接服务 IPC、真实签名链、静态扫描或运行时沙箱，详见 `skill_gateway/README.md`。

## 各层接口速览

| 部件 | IPC 方法 |
| :--- | :--- |
| 灵台 9901 | `RegisterAgent` / `UnregisterAgent` / `SubmitIntent` / `GetTaskStatus` / `UpdateTaskStatus` / `GetTaskOwner` / `IsReady` / `GetBootStatus` |
| 监观 9902 | `GetSnapshot` / `IsReady` |
| 和鸣 9903 | `DispatchPlan` / `DispatchPlanWithApproval` / `GetCollabStatus` / `IsReady` |
| 令终 9904 | 旧接口 `AttachTask` / `FinishTask` / `GetTaskFinalState` / `GetTaskResult` / `IsReady`；新增 IPC 6/7 `TransitionTask` / `GetTaskVersion`，IPC 8 `SetTaskDeadline`，IPC 9/10/11 `AcquireResource` / `ReleaseResource` / `GetResourceUnits`（方法在 Stub 层，接口 vtable 不变） |
| 敬止 9905 | `PreAuthorize` / `Audit` / `IsReady` / `RequestApproval` / `Approve` / `PreAuthorizeWithApproval` / `AuthorizeToolCall` / `GetAuditTail`；消息码 `AUDIT=2` 的写入会由服务端按 IPC UID 盖章，`GET_AUDIT_TAIL=8` 只对 root 开放；D1070（CR-043）追加 root-only 只读 `GetApprovalInfo`（`GET_APPROVAL_INFO=10`）：返回凭证绑定的 `requesterUid` / `subject` / `action` / `taskId` / `resource` / `argsDigest` / `dataLabel` 与 `state`（0 未找到 / 1 待确认 / 2 已确认 / 3 已过期），不消费、不清理、不写审计，供 root 审批前核对申请事实 |

强制边界的约定（P0-2 第一版）：`SubmitIntent` 记录调用方 UID 作为任务属主，任务表本身有上界（CR-018：全局 4096、单属主 64，满时先回收最旧终态，全活则 `-6`）；`UpdateTaskStatus` / `AttachTask` / `FinishTask` / `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 只放行属主或特权 UID（root / system），跨属主返回 `SHUYUAN_ERR_PERMISSION_DENIED`（-4）。`AcquireResource` / `ReleaseResource` / `GetResourceUnits` 同样先过 `CheckTaskOwnership`；guard 已覆盖非属主借入/查询/释放 `-4`。`DispatchPlan` 先向灵台查 `planId` 对应任务的属主，只放行属主或特权 UID；任务不存在返回 `SHUYUAN_ERR_NOT_FOUND`（-2）；`steps` 超过 `HEMING_MAX_PLAN_STEPS_BYTES`（64 KiB）返回 `SHUYUAN_ERR_INVALID_PARAM`（-3），第一版不持久化步骤内容。**派发资格由灵台 `BeginDispatch` 在锁内原子判定**（不再由和鸣“先查状态、再派发”）：`pending_approval` 返回 `-4`、终态与一任务双派发返回 `SHUYUAN_ERR_STATE_INVALID`（-7），`AbortDispatch` 按 `collabId` 精确回滚，且只允许仍在 `dispatched` 预占态时回滚（终态/pending_approval/approved/running 返回 -7，防“回滚复活终态”或顺手解锁审批锁）；两个方法只对 root / system 开放，且只在 `ILingtaiService` 尾部追加，不改既有虚表槽位。**执行端还要再过一道 `VerifyDispatch`**：百工在动文件前向灵台确认“本任务确实派发给本 `collabId` 且未收口”，顺序固定为 `VerifyDispatch` → 知止授权 → 读取；判定看 `dispatchCollab` 而不是 `status == "dispatched"`（知止消费审批后会把状态改写成 `approved`，派发关系并没有消失）。百工路径解析自 CR-038（D1065）起改为 dirfd 锚定 + 逐级 `openat(O_NOFOLLOW)`：`/data/shuyuan/baigong` 必须是 root 属主、组/其他不可写的真目录（`/data/shuyuan` 仍按 init 口径 `0775 system:system`，只要求是真目录），读取逐段 `openat(O_DIRECTORY|O_NOFOLLOW)`、末级只认 root 属主普通文件；夹具与 `result.log` 写入同样走 dirfd，不再 `fopen("w")` 跟随符号链接。`PreAuthorize` 的放行由服务端动词白名单 + 特权 UID 共同决定，调用方自填的 `allow:` 只是请求，不是判决；`task.dispatch` / `task.finish` 在 `PolicyEngine` 中已改为 `NEEDS_APPROVAL`，无审批凭证时返回 PENDING、不自动放行。审批走 `RequestApproval` → root `Approve` → `PreAuthorizeWithApproval`：凭证绑定精确效果、一次性、TTL 300 秒、待审批表上限 64；审批人固定 root（uid 0），system（uid 1000）只能申请不能自批；这三个方法追加在 `IJingzhiService` 末尾，不改变既有虚表槽位。当前 guard 35 项，含终态/资源借入 4 轮并发回归、审批链路三项负向、审计入口三项（伪造 `uid:` 前缀 `-4`、普通写 `0`、非 root 尾读 `-4`）、任务表配额两项（`intent_quota_denied`、`task_table_still_serves`）与代理注册表四项（超长能力串/超长名称 `-3`、属主配额 `-6`、跨属主注销 `-4`）；`Audit` 写入由服务端按 IPC UID 盖章，`GetAuditTail` 只对 root 开放。**审计链已落盘**：`AuditLog` 以 `0600` 追加写、每条 `fdatasync`，记录序列化为 14 字段十六进制单行；`OnStart` 建 `/data/shuyuan/jingzhi` 并配置 `/data/shuyuan/jingzhi/audit.log`，启动时 `AuditChain::Restore` 校验回放；文件存在但校验不过即 `auditFaulty_`，四个授权入口一律 `DENY reason="audit log unavailable"`（fail-closed，不覆盖原文件）；`AuditTail` 输出字段压平换行/制表/C0 控制字符，防旧 `Audit()` 原文伪造尾读行。**持久层边界**：令终 `TransitionTask*` 与旧入口一样对 `taskId`/`resultSummary`/`errorCode`/`resourceReceipt` 做长度上界；`ResourceLedger` 回放 WAL 时重新执行 1,000,000 units / 32 条 / 4096 条配额；`TaskLedger::Attach` 先入内存再追加 `CREATED`，避免追加触发 4 MiB 压缩时快照漏掉新任务。安全边界与未决项见根目录 [`SECURITY_MODEL.md`](../../../SECURITY_MODEL.md)。

镜像验收的部署口径：增量 `ninja` 产出的服务库在 `out/<product>/shuyuan/<part>/` 下，`packages/phone/system/lib64/` 是上一次整包产物的旧副本，不会随增量构建自动回写。向 QEMU 镜像注入敬止库时，必须用 `out/qemu-x86_64-linux/shuyuan/jingzhi/libjingzhi_service.z.so` 这类新产物；否则会出现“源码已修、镜像仍在跑旧策略”的假回归。

## 复制一个新部件的步骤

1. 复制 `lingtai/` 整目录，改名为目标层拼音标识。
2. 全局替换：进程名、库名、SA ID、命名空间类名、接口描述符字符串、HiLog 标签。
3. 按 `interfaces/innerkits/include/` 中的接口草案重写业务方法（见项目根目录 `03-工程骨架规划.md` 第 4 节）。
4. 同步修改 `sa_profile/990X.json` 的 `process`、`systemability[].name`、`libpath`。
5. 在产品配置 `subsystems` 中登记 `shuyuan` 子系统及本部件。

## 样板文件清单（以灵台为例）

```
lingtai/
├── BUILD.gn                                  # 动态库 + 接口库目标
├── bundle.json                               # 部件登记（sub_component / inner_kits）
├── interfaces/innerkits/
│   ├── include/
│   │   ├── i_lingtai_service.h                # IPC 接口 + SA ID（错误码见公共头）
│   │   └── lingtai_service_proxy.h            # 客户端代理 + BrokerDelegator 注册
│   └── src/
│       └── lingtai_service_proxy.cpp          # Proxy 实现，编入 *_interfaces
├── services/
│   ├── include/
│   │   ├── lingtai_service_stub.h
│   │   └── lingtai_service.h
│   ├── src/
│   │   ├── lingtai_service_stub.cpp
│   │   └── lingtai_service.cpp
│   └── etc/
│       ├── BUILD.gn
│       └── init/
│           ├── lingtai_service.cfg
│           └── lingtai_service.rc
└── sa_profile/
    ├── BUILD.gn
    └── 9901.json
```

子系统级（与各部件目录平级）：

```
interfaces/innerkits/include/shuyuan_common.h   # 公共错误码 + 就绪参数名常量
init/shuyuan_boot.cfg                           # 子系统级统一启动时序（同 job 按序拉起五层）
init/BUILD.gn                                   # 统一时序 cfg 安装目标
sepolicy/                                       # SELinux 策略（五域 sadomain + sa_<层> 标签 + 9901–9905 映射）
tools/shuyuan_demo_client/                      # 跨 SA 串通测试客户端
tools/shuyuan_status/                           # 五层 SA 状态查询（最小产品替代 hidumper）
```

> 骨架中的 GN 依赖目标名、Parcel 序列化 API、系统属性写入接口等，需在真实源码树中核对（见 `07-阶段一自研手册.md` 的待核实项）。
