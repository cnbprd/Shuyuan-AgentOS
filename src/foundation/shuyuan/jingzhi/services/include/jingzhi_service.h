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
    int32_t Audit(const std::string& record) override;
    int32_t IsReady(bool& ready) override;

private:
    std::mutex mutex_;
    Security::LegacyPreAuthorizeBridge securityBridge_;
    bool ready_ = false;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_JINGZHI_SERVICE_H
