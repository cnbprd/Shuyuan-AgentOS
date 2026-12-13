/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "heming_service.h"
#include "lingtai_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001803, "ShuyuanHeming"};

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
}

REGISTER_SYSTEM_ABILITY_BY_ID(HemingService, HEMING_SA_ID, true);

HemingService::HemingService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

void HemingService::OnStart()
{
    HiLog::Info(LABEL, "HemingService::OnStart enter.");
    bool ret = Publish(this);
    if (!ret) {
        HiLog::Error(LABEL, "HemingService Publish to samgr failed.");
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = true;
    }
    HiLog::Info(LABEL, "HemingService published as SA %{public}d.", HEMING_SA_ID);
}

void HemingService::OnStop()
{
    HiLog::Info(LABEL, "HemingService::OnStop enter.");
    std::lock_guard<std::mutex> lock(mutex_);
    ready_ = false;
    collabStatus_.clear();
}

int32_t HemingService::DispatchPlan(const std::string& planId, const std::string& steps,
    std::string& collabId)
{
    if (planId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    // steps 是第一版兼容字段：超过上限直接拒绝，避免无界文本进入协作实例；
    // 未超限也只记录长度，不持久化、不执行。
    const size_t stepsBytes = steps.size();
    if (stepsBytes > HEMING_MAX_PLAN_STEPS_BYTES) {
        HiLog::Error(LABEL,
            "DispatchPlan rejected: plan=%{public}s steps_bytes=%{public}s limit=%{public}s.",
            planId.c_str(), std::to_string(stepsBytes).c_str(),
            std::to_string(HEMING_MAX_PLAN_STEPS_BYTES).c_str());
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    // 第一版 planId 就是灵台任务 ID。先查任务是否存在、属于谁，再决定是否放行；
    // 特权身份可以代编排层下发，但那是越权动作，必须先拿审批凭证（当前 fail-closed）。
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    int32_t ownerUid = -1;
    const int32_t ownerRet = QueryTaskOwner(planId, ownerUid);
    if (ownerRet != SHUYUAN_OK) {
        HiLog::Error(LABEL, "DispatchPlan denied: plan=%{public}s owner lookup ret=%{public}d.",
            planId.c_str(), ownerRet);
        return ownerRet;
    }
    if (!IsPrivilegedUid(callerUid) && callerUid != ownerUid) {
        HiLog::Error(LABEL, "DispatchPlan denied: plan=%{public}s caller=%{public}d owner=%{public}d.",
            planId.c_str(), callerUid, ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    // CR-005 执行层收窄：特权身份代别人派发，是“越权动作”，不能像属主本人那样直接放行。
    // 审批通道（DispatchPlanWithApproval）还没接，这里先 fail-closed，宁可拒绝也不静默放行。
    if (IsPrivilegedUid(callerUid) && callerUid != ownerUid) {
        HiLog::Error(LABEL,
            "DispatchPlan denied: plan=%{public}s caller=%{public}d owner=%{public}d "
            "privileged cross-owner dispatch requires approval (CR-005).",
            planId.c_str(), callerUid, ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    collabSeq_++;
    collabId = "C-" + std::to_string(3000 + collabSeq_);
    collabStatus_[collabId] = "dispatched";
    HiLog::Info(LABEL,
        "Plan %{public}s accepted as collab %{public}s, caller uid=%{public}d owner=%{public}d steps_bytes=%{public}s.",
        planId.c_str(), collabId.c_str(), callerUid, ownerUid,
        std::to_string(stepsBytes).c_str());
    return SHUYUAN_OK;
}

int32_t HemingService::GetCollabStatus(const std::string& collabId, std::string& status)
{
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = collabStatus_.find(collabId);
    if (it == collabStatus_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    status = it->second;
    return SHUYUAN_OK;
}

int32_t HemingService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    ready = ready_;
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
