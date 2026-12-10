/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_SERVICE_H
#define SHUYUAN_LINGZHONG_SERVICE_H

#include "lingzhong_service_stub.h"
#include "shuyuan_task_closure.h"
#include "system_ability.h"
#include <atomic>
#include <mutex>
#include <string>
#include <thread>

namespace OHOS {
namespace Shuyuan {

/**
 * 令终服务实现类。
 * 旧 AttachTask/FinishTask 保留兼容；任务状态由 Closure::TaskLedger 管理，
 * 新客户端走 TransitionTask + expectedVersion CAS。当前仍是内存态。
 */
class LingzhongService : public SystemAbility, public LingzhongServiceStub {
    DECLARE_SYSTEM_ABILITY(LingzhongService);

public:
    explicit LingzhongService(int32_t saId, bool runOnCreate);
    ~LingzhongService() override;

    void OnStart() override;
    void OnStop() override;

    int32_t AttachTask(const std::string& taskId) override;
    int32_t FinishTask(const std::string& taskId, const std::string& result,
        std::string& finalState) override;
    int32_t GetTaskFinalState(const std::string& taskId, std::string& state) override;
    int32_t GetTaskResult(const std::string& taskId, std::string& result) override;
    int32_t TransitionTask(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        std::string& finalState) override;
    int32_t GetTaskVersion(const std::string& taskId, int64_t& version) override;
    int32_t SetTaskDeadline(const std::string& taskId, int64_t deadlineEpoch) override;
    int32_t IsReady(bool& ready) override;

private:
    int32_t NotifyLingtaiStatus(const std::string& taskId, const std::string& state);
    static std::string LegacyStateName(Closure::TaskState state);
    void StartTtlScanner();
    void StopTtlScanner();
    void TtlLoop();

    std::mutex mutex_;
    Closure::TaskLedger taskLedger_;
    bool ready_ = false;
    std::atomic<bool> ttlStop_{false};
    std::thread ttlThread_;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_SERVICE_H
