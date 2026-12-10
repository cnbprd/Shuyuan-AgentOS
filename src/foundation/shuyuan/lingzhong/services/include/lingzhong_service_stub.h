/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_SERVICE_STUB_H
#define SHUYUAN_LINGZHONG_SERVICE_STUB_H

#include "i_lingzhong_service.h"
#include "iremote_stub.h"

namespace OHOS {
namespace Shuyuan {

class LingzhongServiceStub : public IRemoteStub<ILingzhongService> {
public:
    int32_t OnRemoteRequest(uint32_t code, MessageParcel& data, MessageParcel& reply,
        MessageOption& option) override;

    // 结构化闭环接口。放在 Stub 层而不是 ILingzhongService：
    // 保持旧接口 vtable 完全不变，旧客户端可加载新接口库；
    // 新能力通过 IPC code 6/7 暴露，由闭环客户端或后续 V2 接口消费。
    virtual int32_t TransitionTask(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        std::string& finalState) = 0;
    virtual int32_t GetTaskVersion(const std::string& taskId, int64_t& version) = 0;
    virtual int32_t SetTaskDeadline(const std::string& taskId, int64_t deadlineEpoch) = 0;
    virtual int32_t AcquireResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, int64_t& totalUnits) = 0;
    virtual int32_t ReleaseResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, std::string& receipt) = 0;
    virtual int32_t GetResourceUnits(const std::string& taskId, int64_t& units) = 0;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_SERVICE_STUB_H
