/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 9905 旧 IPC 到 P0 安全核心的过渡桥。
 *
 * 旧接口只有 subject + 字符串动作 + 调用方 UID，没有证书、委托链或结构化参数。
 * 本桥用 UID 生成“占位身份”，把旧动作映射成安全核心能理解的请求，先让 9905
 * 的放行路径真正经过 PolicyEngine，而不是继续维护两套独立策略。
 *
 * 重要：占位身份不是身份认证。真正的 Agent 身份要等 L0 证书/委托链接入后替换。
 */
#ifndef SHUYUAN_SECURITY_BRIDGE_H
#define SHUYUAN_SECURITY_BRIDGE_H

#include "shuyuan_security.h"

#include <cstdint>
#include <mutex>
#include <string>

namespace OHOS {
namespace Shuyuan {
namespace Security {

class LegacyPreAuthorizeBridge {
public:
    LegacyPreAuthorizeBridge() = default;

    /**
     * 处理旧 PreAuthorize 请求。
     * @return false 仅当 action 为空；其余情况返回裁决并由调用方映射为 VERDICT_*。
     */
    bool PreAuthorize(const std::string& subject, const std::string& action,
        int32_t callerUid, Verdict& verdict, std::string& reason);

    /** 旧 Audit 文本入口：包装成结构化审计记录后进入哈希链。 */
    bool Audit(const std::string& record);

    /** 校验审计链完整性。 */
    bool VerifyAudit(std::string& reason) const;

    /** 测试/OnStop 用：清空任务污点、审批和审计链。 */
    void Reset();

private:
    ToolCallRequest MakeRequest(const std::string& subject, const std::string& action,
        int32_t callerUid);
    void AppendAudit(const ToolCallRequest& request, const PolicyDecision& decision);

    mutable std::mutex mutex_;
    PolicyEngine policy_;
    ApprovalStore approvalStore_;
    AuditChain auditChain_;
    uint64_t requestSeq_ = 0;
};

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_SECURITY_BRIDGE_H
