/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_CLOSURE_PROXY_H
#define SHUYUAN_LINGZHONG_CLOSURE_PROXY_H

#include "iremote_object.h"
#include "shuyuan_common.h"

#include <cstdint>
#include <string>

namespace OHOS {
namespace Shuyuan {

/**
 * 令终结构化闭环客户端。
 *
 * 不复用 ILingzhongService 的 vtable：旧接口只保留 Attach/Finish/查询，
 * 新能力走 IPC 6/7。这样旧客户端加载新接口库不会因虚函数插入而错位，
 * 新客户端仍能拿到类型化封装。
 *
 * 用法：
 *   auto remote = samgr->GetSystemAbility(LINGZHONG_SA_ID);
 *   LingzhongClosureProxy closure(remote);
 *   closure.TransitionTask(taskId, version, ...);
 */
class LingzhongClosureProxy {
public:
    explicit LingzhongClosureProxy(const sptr<IRemoteObject>& remote);
    ~LingzhongClosureProxy() = default;

    bool IsValid() const
    {
        return remote_ != nullptr;
    }

    int32_t TransitionTask(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        std::string& finalState);

    int32_t GetTaskVersion(const std::string& taskId, int64_t& version);

    /** 设置 epoch 秒截止时间；0 取消 TTL。服务侧会递增 version。 */
    int32_t SetTaskDeadline(const std::string& taskId, int64_t deadlineEpoch);

    int32_t AcquireResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, int64_t& totalUnits);
    int32_t ReleaseResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, std::string& receipt);
    int32_t GetResourceUnits(const std::string& taskId, int64_t& units);

private:
    sptr<IRemoteObject> remote_;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_CLOSURE_PROXY_H
