/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "lingzhong_service.h"
#include "lingtai_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001804, "ShuyuanLingzhong"};

// 向灵台查任务属主。灵台不可达或任务不存在时返回错误，调用方据此拒绝，
// 采用 fail-closed：查不到归属不等于“无主可动”。
int32_t QueryTaskOwner(const std::string& taskId, int32_t& ownerUid)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    return proxy->GetTaskOwner(taskId, ownerUid);
}

// 归属校验：特权身份直接放行；其余调用方必须与灵台登记的属主一致。
int32_t CheckTaskOwnership(const std::string& taskId, const char *operation)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (IsPrivilegedUid(callerUid)) {
        return SHUYUAN_OK;
    }
    int32_t ownerUid = -1;
    int32_t ret = QueryTaskOwner(taskId, ownerUid);
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "%{public}s denied: task=%{public}s owner lookup ret=%{public}d.",
            operation, taskId.c_str(), ret);
        return ret;
    }
    if (ownerUid != callerUid) {
        HiLog::Error(LABEL, "%{public}s denied: task=%{public}s caller=%{public}d owner=%{public}d.",
            operation, taskId.c_str(), callerUid, ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    return SHUYUAN_OK;
}
}

REGISTER_SYSTEM_ABILITY_BY_ID(LingzhongService, LINGZHONG_SA_ID, true);

LingzhongService::LingzhongService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

void LingzhongService::OnStart()
{
    HiLog::Info(LABEL, "LingzhongService::OnStart enter.");
    bool ret = Publish(this);
    if (!ret) {
        HiLog::Error(LABEL, "LingzhongService Publish to samgr failed.");
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = true;
    }
    HiLog::Info(LABEL, "LingzhongService published as SA %{public}d.", LINGZHONG_SA_ID);
}

void LingzhongService::OnStop()
{
    HiLog::Info(LABEL, "LingzhongService::OnStop enter.");
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = false;
        taskLedger_.Reset();
    }
}

int32_t LingzhongService::AttachTask(const std::string& taskId)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    int32_t check = CheckTaskOwnership(taskId, "AttachTask");
    if (check != SHUYUAN_OK) {
        return check;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.Attach(taskId, "uid:" + std::to_string(callerUid), record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "AttachTask task=%{public}s ledger ret=%{public}d.",
            taskId.c_str(), ret);
        return ret;
    }
    HiLog::Info(LABEL, "AttachTask task=%{public}s state=%{public}s version=%{public}s.",
        taskId.c_str(), Closure::ToString(record.state),
        std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::FinishTask(const std::string& taskId, const std::string& result,
    std::string& finalState)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    int32_t check = CheckTaskOwnership(taskId, "FinishTask");
    if (check != SHUYUAN_OK) {
        return check;
    }

    // 旧接口兼容：沿合法路径补到 SUCCEEDED，并写入 resultSummary。
    // 中间状态会逐条记入 TaskLedger，不是一步跳态。
    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.CompleteLegacy(taskId, result, record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "FinishTask task=%{public}s ledger ret=%{public}d.",
            taskId.c_str(), ret);
        return ret;
    }
    finalState = "done";

    // 不持锁发 IPC：本地终态已写入账本，再通知灵台更新调度视图。
    // 通知失败时本地终态保留；调用方重试 FinishTask 会走幂等路径并再次通知。
    int32_t notifyRet = NotifyLingtaiStatus(taskId, finalState);
    if (notifyRet != SHUYUAN_OK) {
        HiLog::Error(LABEL, "Task %{public}s finished locally but lingtai notify failed: %{public}d.",
            taskId.c_str(), notifyRet);
        return notifyRet;
    }
    HiLog::Info(LABEL, "Task %{public}s finished, result length=%{public}zu, version=%{public}s.",
        taskId.c_str(), result.size(), std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::GetTaskResult(const std::string& taskId, std::string& result)
{
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    if (!record.evidence.hasResult) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    result = record.evidence.resultSummary;
    return SHUYUAN_OK;
}

int32_t LingzhongService::TransitionTask(const std::string& taskId, int64_t expectedVersion,
    int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
    const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
    std::string& finalState)
{
    if (taskId.empty() || expectedVersion < 0 ||
        targetState < static_cast<int32_t>(Closure::TaskState::CREATED) ||
        targetState > static_cast<int32_t>(Closure::TaskState::UNKNOWN)) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = CheckTaskOwnership(taskId, "TransitionTask");
    if (check != SHUYUAN_OK) {
        return check;
    }

    Closure::TaskEvidence evidence;
    evidence.resultSummary = resultSummary;
    evidence.hasResult = (targetState == static_cast<int32_t>(Closure::TaskState::SUCCEEDED) &&
        !resultSummary.empty());
    evidence.errorCode = errorCode;
    evidence.resourceReceipt = resourceReceipt;
    evidence.auditSeq = auditSeq > 0 ? static_cast<uint64_t>(auditSeq) : 0;
    evidence.reconcileDeadlineEpoch = reconcileDeadlineEpoch;

    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.Transition(taskId,
            static_cast<uint64_t>(expectedVersion),
            static_cast<Closure::TaskState>(targetState), evidence, "ipc transition", record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "TransitionTask task=%{public}s target=%{public}d ret=%{public}d.",
            taskId.c_str(), targetState, ret);
        return ret;
    }

    finalState = Closure::ToString(record.state);
    if (Closure::IsTerminal(record.state)) {
        const int32_t notifyRet = NotifyLingtaiStatus(taskId, LegacyStateName(record.state));
        if (notifyRet != SHUYUAN_OK) {
            HiLog::Error(LABEL, "Task %{public}s terminal locally but notify failed: %{public}d.",
                taskId.c_str(), notifyRet);
            return notifyRet;
        }
    }
    HiLog::Info(LABEL, "TransitionTask task=%{public}s state=%{public}s version=%{public}s.",
        taskId.c_str(), finalState.c_str(), std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::GetTaskVersion(const std::string& taskId, int64_t& version)
{
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    version = static_cast<int64_t>(record.version);
    return SHUYUAN_OK;
}

std::string LingzhongService::LegacyStateName(Closure::TaskState state)
{
    switch (state) {
        case Closure::TaskState::CREATED: return "created";
        case Closure::TaskState::ADMITTED: return "attached";
        case Closure::TaskState::PLANNING: return "planning";
        case Closure::TaskState::AWAITING_APPROVAL: return "pending_approval";
        case Closure::TaskState::EXECUTING: return "executing";
        case Closure::TaskState::VERIFYING: return "verifying";
        case Closure::TaskState::SUCCEEDED: return "done";
        case Closure::TaskState::FAILED: return "failed";
        case Closure::TaskState::REJECTED: return "rejected";
        case Closure::TaskState::CANCELLED: return "cancelled";
        case Closure::TaskState::EXPIRED: return "expired";
        case Closure::TaskState::DEAD_LETTERED: return "dead_lettered";
        case Closure::TaskState::UNKNOWN: return "unknown";
        default: return "unknown";
    }
}

int32_t LingzhongService::NotifyLingtaiStatus(const std::string& taskId, const std::string& state)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: samgr unavailable.");
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: lingtai SA %{public}d not found.", LINGTAI_SA_ID);
        return SHUYUAN_ERR_NOT_FOUND;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: iface_cast to lingtai failed.");
        return SHUYUAN_ERR_IPC;
    }
    return proxy->UpdateTaskStatus(taskId, state);
}

int32_t LingzhongService::GetTaskFinalState(const std::string& taskId, std::string& state)
{
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    state = LegacyStateName(record.state);
    return SHUYUAN_OK;
}

int32_t LingzhongService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    ready = ready_;
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
