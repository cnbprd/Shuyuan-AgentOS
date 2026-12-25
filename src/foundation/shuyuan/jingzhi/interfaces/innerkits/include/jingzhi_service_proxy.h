/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_JINGZHI_SERVICE_PROXY_H
#define SHUYUAN_JINGZHI_SERVICE_PROXY_H

#include "i_jingzhi_service.h"
#include "iremote_proxy.h"

namespace OHOS {
namespace Shuyuan {

class JingzhiServiceProxy : public IRemoteProxy<IJingzhiService> {
public:
    explicit JingzhiServiceProxy(const sptr<IRemoteObject>& impl);
    ~JingzhiServiceProxy() override = default;

    int32_t PreAuthorize(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& reason) override;
    int32_t RequestApproval(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& approvalId, std::string& effectDigest,
        std::string& reason) override;
    int32_t Approve(const std::string& approvalId, std::string& reason) override;
    int32_t PreAuthorizeWithApproval(const std::string& subject, const std::string& action,
        const std::string& approvalId, int32_t& verdict, std::string& reason) override;
    int32_t Audit(const std::string& record) override;
    int32_t IsReady(bool& ready) override;
    int32_t AuthorizeToolCall(const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, const std::string& argsDigest,
        int32_t dataLabel, const std::string& approvalId, int32_t& verdict,
        std::string& issuedApprovalId, std::string& effectDigest, std::string& reason) override;
    int32_t GetAuditTail(int32_t limit, std::string& lines) override;
    int32_t ConfigureApprovalTtl(int32_t seconds) override;
    int32_t GetApprovalInfo(const std::string& approvalId, int32_t& state,
        int32_t& requesterUid, int32_t& dataLabel, std::string& subject, std::string& action,
        std::string& taskId, std::string& resource, std::string& argsDigest,
        std::string& reason) override;

private:
    static inline BrokerDelegator<JingzhiServiceProxy> delegator_;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_JINGZHI_SERVICE_PROXY_H
