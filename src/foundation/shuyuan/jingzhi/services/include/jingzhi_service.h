/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_JINGZHI_SERVICE_H
#define SHUYUAN_JINGZHI_SERVICE_H

#include "jingzhi_service_stub.h"
#include "shuyuan_security_bridge.h"
#include "system_ability.h"
#include <mutex>
#include <string>

namespace OHOS {
namespace Shuyuan {

/**
 * 敬止服务实现类。
 * 旧 IPC 保留兼容；放行路径经 LegacyPreAuthorizeBridge 进入 P0 安全核心，
 * 审计改为哈希链。真实身份、审批持久化与 broker 强制仍在后续版本。
 */
class JingzhiService : public SystemAbility, public JingzhiServiceStub {
    DECLARE_SYSTEM_ABILITY(JingzhiService);

public:
    explicit JingzhiService(int32_t saId, bool runOnCreate);
    ~JingzhiService() override = default;

    void OnStart() override;
    void OnStop() override;

    int32_t PreAuthorize(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& reason) override;
    int32_t RequestApproval(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& approvalId, std::string& effectDigest,
        std::string& reason) override;
    int32_t Approve(const std::string& approvalId, std::string& reason) override;
    int32_t PreAuthorizeWithApproval(const std::string& subject, const std::string& action,
        const std::string& approvalId, int32_t& verdict, std::string& reason) override;
    int32_t Audit(const std::string& record) override;
    int32_t GetAuditTail(int32_t limit, std::string& lines) override;
    int32_t ConfigureApprovalTtl(int32_t seconds) override;
    int32_t GetApprovalInfo(const std::string& approvalId, int32_t& state,
        int32_t& requesterUid, int32_t& dataLabel, std::string& subject, std::string& action,
        std::string& taskId, std::string& resource, std::string& argsDigest,
        std::string& reason) override;
    int32_t IsReady(bool& ready) override;
    int32_t AuthorizeToolCall(const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, const std::string& argsDigest,
        int32_t dataLabel, const std::string& approvalId, int32_t& verdict,
        std::string& issuedApprovalId, std::string& effectDigest, std::string& reason) override;

private:
    /**
     * 旧 IPC 的调用方门禁：动词白名单 + 特权 UID。
     * 返回 false 时 verdict/reason 已填好，调用方直接回给客户端（fail-closed）。
     */
    bool GateLegacyCaller(const std::string& normalized, int32_t callerUid,
        int32_t& verdict, std::string& reason);

    /**
     * 结构化授权的任务属主查询：调用灵台 GetTaskOwner。
     * 返回 false 表示灵台不可达/任务不存在；调用方必须 fail-closed。
     */
    bool LookupTaskOwner(const std::string& taskId, int32_t& ownerUid);

    std::mutex mutex_;
    Security::LegacyPreAuthorizeBridge securityBridge_;
    bool ready_ = false;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_JINGZHI_SERVICE_H
