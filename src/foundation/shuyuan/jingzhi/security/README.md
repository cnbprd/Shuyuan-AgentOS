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
| `task.dispatch` / `task.finish` | NEEDS_APPROVAL | 不再凭特权 UID 自动放行；审批消费端/UI 未接前保持 fail-closed |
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

当前结果：**44/44 PASS**，编译参数 `-std=c++17 -Wall -Wextra -Werror`。

测试覆盖：

- SHA-256 已知向量；
- 缺失证书、伪造证书、委托链断裂；
- 公开读 / 私有读 / 写 / 删 / shell；
- 网络白名单与“读私有 + 发网络”组合；
- 审批一次性、防重放、精确效果不匹配；
- 审计链正常校验、篡改定位、断链检测；
- 旧 `PreAuthorize` 动作映射与过渡桥审计。

## 9905 接线方式

`jingzhi_service` 已加入 `LegacyPreAuthorizeBridge`：

- 旧的 `PreAuthorize` 仍保留 UID 白名单和显式 `deny:` / `pending:` 语义；
- 真正走到“允许”的路径，会先映射成 `ToolCallRequest`，再交给 `PolicyEngine` 裁决；
- `Audit()` 不再写 `std::deque<std::string>`，改为写 `AuditChain` 哈希链；
- `dispatch` / `finish` 映射为 `task.dispatch` / `task.finish`，现在返回 `NEEDS_APPROVAL`，不再自动 ALLOW。

但这条桥用的是 **UID 占位身份**（`sha256:uid-<uid>`），不是证书认证；它只证明“旧接口可以经过结构化策略”，不能证明“调用者身份可信”。

## 还没做的

- **没有结构化 IPC**：9905 对外仍是 `subject + action` 字符串，客户端拿不到完整 `PolicyDecision` / 审批凭证。
- **没有真实执行出口**：没有 broker/LSM/seccomp，拦不住 shell/浏览器绕过。
- **审批存储是内存**：重启即丢，真实版本要持久化 + 防重放。
- **审计链是内存且无上限**：没有 WORM、没有外部锚定，也没有轮转；长时间运行会持续占用内存。本地 root 仍可改内存/文件。
- **策略是代码**：还不是可配置策略文件，也没有策略签名/热更新。
- **身份是桩**：旧桥用 UID 占位，`knownAgents_` 还没有证书链/CA/TPM 注入。
- **没有审批 UI / 消费端**：`NEEDS_APPROVAL` 还没有“精确效果 + 一次性令牌”的展示、确认与消费入口；`task.dispatch` / `task.finish` 现在会停在 `NEEDS_APPROVAL`，在消费端接入前不可执行。

## 下一步接线

1. 给 `jingzhi_service` 增加 `AuthorizeToolCall(ToolCallRequest)` IPC，返回完整 `PolicyDecision`。
2. 旧 `PreAuthorize` 只做兼容层，新客户端全部走结构化接口。
3. 审计链先落只追加文件，再加 WORM/外部锚定。
4. `ApprovalStore` 落持久化，审批 ID 与精确效果摘要绑定，并接审批 UI。
5. 在 `lingtai` 任务结束时清理 `taskData_`，避免跨任务污点泄漏。
6. 接 broker/LSM 之前，不要对外宣称“不可绕过”。
