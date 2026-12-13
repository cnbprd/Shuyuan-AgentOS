/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_SERVICE_H
#define SHUYUAN_LINGZHONG_SERVICE_H

#include "lingzhong_service_stub.h"
#include "shuyuan_resource_ledger.h"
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
 * 旧 AttachTask/FinishTask 保留兼容；任务状态由 Closure::TaskLedger 管理并落 WAL，
 * 新客户端走 TransitionTask + expectedVersion CAS。资源租约由 Closure::ResourceLedger
 * 管理，类库支持可选追加式 WAL；服务启动时尝试打开 resource.wal，失败则降级为内存账本。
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
    int32_t AcquireResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, int64_t& totalUnits) override;
    int32_t ReleaseResource(const std::string& taskId, const std::string& resourceId,
        int64_t units, std::string& receipt) override;
    int32_t GetResourceUnits(const std::string& taskId, int64_t& units) override;
    int32_t IsReady(bool& ready) override;
    int32_t FinishTaskWithApproval(const std::string& taskId, const std::string& result,
        const std::string& approvalId, std::string& finalState) override;
    int32_t AttachTaskWithApproval(const std::string& taskId,
        const std::string& approvalId) override;
    int32_t SetTaskDeadlineWithApproval(const std::string& taskId, int64_t deadlineEpoch,
        const std::string& approvalId) override;
    int32_t TransitionTaskWithApproval(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        const std::string& approvalId, std::string& finalState) override;

private:
    int32_t EnforceWriteOwnership(const std::string& taskId, const char *verb,
        const std::string& approvalId);
    int32_t AttachTaskInternal(const std::string& taskId);
    int32_t SetTaskDeadlineInternal(const std::string& taskId, int64_t deadlineEpoch);
    int32_t TransitionTaskInternal(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        std::string& finalState);
    int32_t FinishTaskInternal(const std::string& taskId, const std::string& result,
        std::string& finalState);
    int32_t NotifyLingtaiStatus(const std::string& taskId, const std::string& state);
    static std::string LegacyStateName(Closure::TaskState state);
    void StartTtlScanner();
    void StopTtlScanner();
    void TtlLoop();
    void ReconcileResourceLeases(const char* phase);

    std::mutex mutex_;
    Closure::TaskLedger taskLedger_;
    Closure::ResourceLedger resourceLedger_;
    bool ready_ = false;
    std::atomic<bool> ttlStop_{false};
    std::thread ttlThread_;
    uint32_t resourceReconcileTicks_ = 0;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_SERVICE_H
