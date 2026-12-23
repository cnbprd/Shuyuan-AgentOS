# 九皋 · Skill 网关策略核心（P0）

> 对应命名：`01-命名体系.md` 的「九皋 / `skill_gateway`」；目标态见 `26-安全威胁模型与免疫架构.md` L4。
>
> 当前状态：**P0 纯策略核心已实现，主机测试 68/68；不是完整九皋服务，也没有接签名链、沙箱或真实 Skill 分发。**

## 已实现

`include/skill_gateway_policy.h` 提供与 IPC/文件系统/密码学无关的确定性策略：

- **准入（`AdmitSkill`）**：字段长度与字符集、语义化版本、`payload_digest` 格式、结构与能力语法校验；实际包摘要必须与 manifest 摘要一致；被撤销版本拒绝；未验签第三方包拒绝（`signatureVerified` 只能由未来平台验签器在 P2 填入）；第三方包每个能力键必须在 `userApprovedCapabilities` 中；同 `skill_id` 禁止换发布者、禁止降级、同版本不同摘要拒绝。
- **调用（`InvokeSkill`）**：按已安装 manifest 的精确白名单判定：`file.read` 命中允许范围内返回 `ALLOW`；`file.write` / `network` / `device` / `cross_agent` 命中允许范围返回 `NEEDS_APPROVAL`（必须再走知止审批）；越界或 `shell.exec` / `process.exec` 等未声明类别一律 `DENY`；`power.shutdown` / `power.reboot` / `power.sleep` / `power.suspend` / `power.hibernate` / `system.*` 等电源动作显式 `DENY`（仅系统岁除可请求）。被撤销版本拒绝。
- **溯源（provenance）**：`skill:<id>@<version>#<payload_digest>`，供知止的 `ToolCallRequest.provenance` 与精确效果摘要绑定；版本或摘要变化后旧审批不能复用。
- **撤销**：`Revoke(skillId, version)` 精确到版本；已安装旧版本不能执行、不能重新准入。

## 明确未实现 / 边界

- **不实现签名链**：`manifest.signature` 是 P2 预留字段，策略核心不验签；`signatureVerified=true` 在测试中模拟未来验签器，生产路径在 P2 前不得置位。
- 没有 Skill 服务 SA、IPC 接口、包加载器、注册表持久化、更新/分发通道。
- 没有静态扫描、SBOM、依赖漏洞扫描、运行时沙箱（SELinux/seccomp/network namespace）与 broker/LSM 强制点。
- `SKILL.md` 与自然语言描述不进入 manifest 结构，也不参与任何策略判断。
- 版本仅接受 `X.Y.Z` 数字语义版本，未支持预发布/构建元数据；路径白名单拒绝 `/system`、`/vendor`、`/proc`、`/sys`、`/dev`。

## 主机测试

```bash
bash tests/run_host_tests.sh
```

WSL Ubuntu 22.04 / g++ 11.4，`-std=c++17 -Wall -Wextra -Werror`，当前 `total=68 failed=0`。