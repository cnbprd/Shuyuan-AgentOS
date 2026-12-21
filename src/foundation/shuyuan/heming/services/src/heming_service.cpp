/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "heming_service.h"
#include "lingtai_service_proxy.h"
#include "i_jingzhi_service.h"
#include "jingzhi_service_proxy.h"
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

// PENDING 锁与派发资格不再靠“先查状态、再派发”两次 IPC：改为调用灵台
// BeginDispatch，把校验与置位压进灵台同一把锁内，消除 TOCTOU 窗口。
// 任务不存在 / 审批中 / 终态 / 一任务双派发都由灵台在同一临界区内判定并返回。
int32_t RequestDispatchReservation(const std::string& taskId, const std::string& collabId)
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
    return proxy->BeginDispatch(taskId, collabId);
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
    collabTable_.Clear();
}

int32_t HemingService::DispatchPlan(const std::string& planId, const std::string& steps,
    std::string& collabId)
{
    if (planId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (planId.size() > HEMING_MAX_PLAN_ID_BYTES) {
        HiLog::Error(LABEL, "DispatchPlan rejected: planId bytes=%{public}zu limit=%{public}zu.",
            planId.size(), HEMING_MAX_PLAN_ID_BYTES);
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
    // 审批通道见 DispatchPlanWithApproval；这里 fail-closed，宁可拒绝也不静默放行。
    if (IsPrivilegedUid(callerUid) && callerUid != ownerUid) {
        HiLog::Error(LABEL,
            "DispatchPlan denied: plan=%{public}s caller=%{public}d owner=%{public}d "
            "privileged cross-owner dispatch requires approval (CR-005).",
            planId.c_str(), callerUid, ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    // 先本地分配 collabId 占位，再向灵台做原子派发预占。预占失败就撤回占位，
    // 不留下“有协作实例却没有派发资格”的孤儿记录。
    std::string candidate;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        candidate = collabTable_.Reserve(ownerUid);
    }
    // 派发资格的唯一判定点：审批中 / 终态 / 已派发别的协作实例都在灵台锁内被拒。
    const int32_t reserveRet = RequestDispatchReservation(planId, candidate);
    if (reserveRet != SHUYUAN_OK) {
        std::lock_guard<std::mutex> lock(mutex_);
        collabTable_.Cancel(candidate);
        HiLog::Error(LABEL, "DispatchPlan denied: plan=%{public}s reserve ret=%{public}d.",
            planId.c_str(), reserveRet);
        return reserveRet;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        collabTable_.MarkDispatched(candidate);
    }
    collabId = candidate;
    HiLog::Info(LABEL,
        "Plan %{public}s accepted as collab %{public}s, caller uid=%{public}d owner=%{public}d steps_bytes=%{public}s.",
        planId.c_str(), collabId.c_str(), callerUid, ownerUid,
        std::to_string(stepsBytes).c_str());
    return SHUYUAN_OK;
}

int32_t HemingService::DispatchPlanWithApproval(const std::string& planId,
    const std::string& steps, const std::string& approvalId, std::string& collabId)
{
    if (planId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (planId.size() > HEMING_MAX_PLAN_ID_BYTES) {
        HiLog::Error(LABEL,
            "DispatchPlanWithApproval rejected: planId bytes=%{public}zu limit=%{public}zu.",
            planId.size(), HEMING_MAX_PLAN_ID_BYTES);
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (approvalId.size() > HEMING_MAX_APPROVAL_ID_BYTES) {
        HiLog::Error(LABEL,
            "DispatchPlanWithApproval rejected: approvalId bytes=%{public}zu limit=%{public}zu.",
            approvalId.size(), HEMING_MAX_APPROVAL_ID_BYTES);
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const size_t stepsBytes = steps.size();
    if (stepsBytes > HEMING_MAX_PLAN_STEPS_BYTES) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    int32_t ownerUid = -1;
    const int32_t ownerRet = QueryTaskOwner(planId, ownerUid);
    if (ownerRet != SHUYUAN_OK) {
        return ownerRet;
    }
    // 属主本人不需要审批：与旧接口保持同一语义。
    if (callerUid == ownerUid) {
        return DispatchPlan(planId, steps, collabId);
    }
    // 跨属主代派发同样受 PENDING 锁约束；这里不再单独查状态，
    // 由下面的灵台 BeginDispatch 在锁内一次性判定，避免查与派之间的窗口。
    // 只有特权身份可以“代别人派发”，且必须持凭证；非特权仍直接拒绝。
    if (!IsPrivilegedUid(callerUid) || approvalId.empty()) {
        HiLog::Error(LABEL,
            "DispatchPlanWithApproval denied: plan=%{public}s caller=%{public}d owner=%{public}d "
            "approval=%{public}s.",
            planId.c_str(), callerUid, ownerUid, approvalId.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }

    // 向敬止消费凭证。主体/动作必须与申请时完全一致，任务绑定靠 action 串里的 taskId。
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(JINGZHI_SA_ID);
    if (remote == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto jingzhi = iface_cast<IJingzhiService>(remote);
    if (jingzhi == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    const std::string subject = "uid:" + std::to_string(callerUid);
    const std::string action = "dispatch:" + planId;
    int32_t verdict = VERDICT_DENY;
    std::string reason;
    const int32_t gated = jingzhi->PreAuthorizeWithApproval(subject, action, approvalId,
        verdict, reason);
    if (gated != SHUYUAN_OK || verdict != VERDICT_ALLOW) {
        HiLog::Error(LABEL,
            "DispatchPlanWithApproval denied: plan=%{public}s gated=%{public}d verdict=%{public}d "
            "reason=%{public}s.",
            planId.c_str(), gated, verdict, reason.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }

    // 凭证已消费（一次性），但派发资格仍要由灵台在锁内确认：预占失败就把刚消费的
    // 凭证对应的派发作废——不回滚已消费凭证（那会变成重放窗口），只保证不派发。
    std::string candidate;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        candidate = collabTable_.Reserve(ownerUid);
    }
    const int32_t reserveRet = RequestDispatchReservation(planId, candidate);
    if (reserveRet != SHUYUAN_OK) {
        std::lock_guard<std::mutex> lock(mutex_);
        collabTable_.Cancel(candidate);
        HiLog::Error(LABEL,
            "DispatchPlanWithApproval denied: plan=%{public}s approval=%{public}s reserve ret=%{public}d.",
            planId.c_str(), approvalId.c_str(), reserveRet);
        return reserveRet;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        collabTable_.MarkDispatched(candidate);
    }
    collabId = candidate;
    HiLog::Info(LABEL,
        "Plan %{public}s dispatched with approval %{public}s as collab %{public}s, caller uid=%{public}d "
        "owner=%{public}d.",
        planId.c_str(), approvalId.c_str(), collabId.c_str(), callerUid, ownerUid);
    return SHUYUAN_OK;
}

int32_t HemingService::GetCollabStatus(const std::string& collabId, std::string& status)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    // 非属主非特权：不存在与无权统一返回 -2，不暴露 collabId 是否属于别人。
    if (!collabTable_.Get(collabId, callerUid, IsPrivilegedUid(callerUid), status)) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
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
