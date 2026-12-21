/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "lingtai_service.h"
#include "lingtai_read_policy.h"
#include "lingtai_status_policy.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"

#include <chrono>
#include <ctime>
#include <unistd.h>

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001800, "ShuyuanLingtai"};
}

REGISTER_SYSTEM_ABILITY_BY_ID(LingtaiService, LINGTAI_SA_ID, true);

LingtaiService::LingtaiService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

void LingtaiService::OnStart()
{
    HiLog::Info(LABEL, "LingtaiService::OnStart enter.");

    // 向 samgr 发布本 SA；发布成功后外部方可经 GetSystemAbility 获取代理。
    bool ret = Publish(this);
    if (!ret) {
        HiLog::Error(LABEL, "LingtaiService Publish to samgr failed.");
        return;
    }

    // IPC 接口已可响应，置内存就绪标志；对外就绪参数置位待系统属性 API 接入。
    // 加锁写入：IsReady 可能由其他 IPC 线程并发读取，避免数据竞争。
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = true;
    }
    // 就绪里程碑：此处置位 sys.shuyuan.lingtai.ready=1。
    // 系统属性写入 API（SetParameter 等）以目标源码树 headers 为准，阶段二接入。
    HiLog::Info(LABEL, "LingtaiService published as SA %{public}d.", LINGTAI_SA_ID);
}

void LingtaiService::OnStop()
{
    HiLog::Info(LABEL, "LingtaiService::OnStop enter.");
    std::lock_guard<std::mutex> lock(mutex_);
    ready_ = false;
    agentRegistry_.clear();
    taskStatus_.clear();
}

int32_t LingtaiService::RegisterAgent(const std::string& name, const std::string& capabilities,
    std::string& agentId)
{
    if (name.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    // CR-019：注册表原来没有属主、没有条数上界、没有长度上界——超长能力串或海量注册
    // 都能把灵台内存吃光，而且谁都能 UnregisterAgent 掉别人的代理。
    if (!LingtaiCapacity::ValidateAgentPayload(name.size(), capabilities.size(), agentLimits_)) {
        HiLog::Warn(LABEL, "RegisterAgent rejected payload nameBytes=%{public}zu "
            "capBytes=%{public}zu limits=%{public}zu/%{public}zu (CR-019).", name.size(),
            capabilities.size(), agentLimits_.maxNameBytes, agentLimits_.maxCapabilitiesBytes);
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    size_t owned = 0;
    for (const auto& entry : agentRegistry_) {
        if (entry.second.ownerUid == callerUid) {
            ++owned;
        }
    }
    const LingtaiCapacity::AgentAdmission admission = LingtaiCapacity::EvaluateAgentAdmission(
        agentRegistry_.size(), owned, agentLimits_);
    if (admission == LingtaiCapacity::AgentAdmission::REJECT_OWNER_QUOTA) {
        HiLog::Warn(LABEL, "RegisterAgent rejected: owner quota uid=%{public}d owned=%{public}zu "
            "limit=%{public}zu (CR-019).", callerUid, owned, agentLimits_.maxPerOwner);
        return SHUYUAN_ERR_CONFLICT;
    }
    if (admission == LingtaiCapacity::AgentAdmission::REJECT_TABLE_FULL) {
        HiLog::Warn(LABEL, "RegisterAgent rejected: registry full total=%{public}zu "
            "limit=%{public}zu (CR-019).", agentRegistry_.size(), agentLimits_.maxTotal);
        return SHUYUAN_ERR_CONFLICT;
    }
    agentSeq_++;
    agentId = "A-" + std::to_string(1000 + agentSeq_);
    AgentRecord record;
    record.name = name;
    record.capabilities = capabilities;
    record.ownerUid = callerUid;
    agentRegistry_[agentId] = std::move(record);
    HiLog::Info(LABEL, "Agent registered: %{public}s owner=%{public}d total=%{public}zu.",
        agentId.c_str(), callerUid, agentRegistry_.size());
    return SHUYUAN_OK;
}

int32_t LingtaiService::UnregisterAgent(const std::string& agentId)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = agentRegistry_.find(agentId);
    if (it == agentRegistry_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    // 跨属主注销必须拒绝：否则任何应用都能把别人的代理从路由表里摘掉（CR-019）。
    if (!IsPrivilegedUid(callerUid) && it->second.ownerUid != callerUid) {
        HiLog::Error(LABEL, "UnregisterAgent denied: agent=%{public}s caller=%{public}d "
            "owner=%{public}d (CR-019).", agentId.c_str(), callerUid, it->second.ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    agentRegistry_.erase(it);
    return SHUYUAN_OK;
}

int32_t LingtaiService::SubmitIntent(const std::string& intent, const std::string& contextRef,
    std::string& taskId)
{
    if (intent.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    // CR-018：任务表原来没有上界——任意 uid 循环 SubmitIntent 就能让 SA 内存无界增长，
    // 不需要 root、不需要审批。这里先统计属主占用与可回收终态，再按四态准入：
    // 直接准入 / 回收自己的终态 / 回收全表最旧终态 / 拒绝（-6）。
    size_t owned = 0;
    bool hasOwnTerminal = false;
    bool hasAnyTerminal = false;
    for (const auto& entry : taskStatus_) {
        const bool terminal = IsTerminalStatus(entry.second.status);
        hasAnyTerminal = hasAnyTerminal || terminal;
        if (entry.second.ownerUid == callerUid) {
            ++owned;
            hasOwnTerminal = hasOwnTerminal || terminal;
        }
    }
    const LingtaiCapacity::TaskAdmission admission = LingtaiCapacity::EvaluateTaskAdmission(
        taskStatus_.size(), owned, hasOwnTerminal, hasAnyTerminal, capacityLimits_);
    if (admission == LingtaiCapacity::TaskAdmission::REJECT_OWNER_QUOTA) {
        HiLog::Warn(LABEL, "SubmitIntent rejected: owner quota uid=%{public}d owned=%{public}zu "
            "limit=%{public}zu (CR-018).", callerUid, owned, capacityLimits_.maxPerOwner);
        return SHUYUAN_ERR_CONFLICT;
    }
    if (admission == LingtaiCapacity::TaskAdmission::REJECT_TABLE_FULL) {
        HiLog::Warn(LABEL, "SubmitIntent rejected: task table full total=%{public}zu limit=%{public}zu "
            "(CR-018).", taskStatus_.size(), capacityLimits_.maxTotal);
        return SHUYUAN_ERR_CONFLICT;
    }
    if (admission == LingtaiCapacity::TaskAdmission::EVICT_OWN_THEN_ADMIT &&
        !EvictOldestTerminalLocked(callerUid)) {
        // 计数与回收之间不允许出现“以为能回收、实际没有”，否则就是无界入口。
        return SHUYUAN_ERR_CONFLICT;
    }
    if (admission == LingtaiCapacity::TaskAdmission::EVICT_ANY_THEN_ADMIT &&
        !EvictOldestTerminalLocked(-1)) {
        return SHUYUAN_ERR_CONFLICT;
    }
    taskSeq_++;
    // taskId 必须跨服务重启唯一：WAL/审计会保留旧任务，纯自增序号重启归零
    // 会与旧 taskId 相撞，被令终误判为幂等重放。时间戳 + pid + 序号共同构成 ID。
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const int64_t stamp = static_cast<int64_t>(
        std::chrono::duration_cast<std::chrono::microseconds>(now).count());
    taskId = "T-" + std::to_string(stamp) + "-" + std::to_string(getpid()) + "-" +
        std::to_string(taskSeq_);
    // 第一版仅登记为 pending；编排下发由后续接入的和鸣与外部运行时完成。
    // 归属取 IPC 真实 UID，不接受调用方自报身份。
    TaskRecord record;
    record.status = "pending";
    record.ownerUid = callerUid;
    record.seq = ++taskOrderSeq_;
    taskStatus_[taskId] = std::move(record);
    HiLog::Info(LABEL, "Intent accepted as task %{public}s, owner uid=%{public}d, table=%{public}zu.",
        taskId.c_str(), callerUid, taskStatus_.size());
    return SHUYUAN_OK;
}

bool LingtaiService::EvictOldestTerminalLocked(int32_t ownerUid)
{
    auto victim = taskStatus_.end();
    for (auto it = taskStatus_.begin(); it != taskStatus_.end(); ++it) {
        if (ownerUid >= 0 && it->second.ownerUid != ownerUid) {
            continue;
        }
        if (!IsTerminalStatus(it->second.status)) {
            continue;
        }
        if (victim == taskStatus_.end() || it->second.seq < victim->second.seq) {
            victim = it;
        }
    }
    if (victim == taskStatus_.end()) {
        return false;
    }
    HiLog::Info(LABEL, "Task table evicted task=%{public}s owner=%{public}d status=%{public}s "
        "seq=%{public}s (CR-018).", victim->first.c_str(), victim->second.ownerUid,
        victim->second.status.c_str(), std::to_string(victim->second.seq).c_str());
    taskStatus_.erase(victim);
    return true;
}

int32_t LingtaiService::GetTaskStatus(const std::string& taskId, std::string& status)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    const bool found = (it != taskStatus_.end());
    const LingtaiRead::ReadDecision decision =
        LingtaiRead::EvaluateTaskRead(callerUid, found, found ? it->second.ownerUid : -1);
    if (decision != LingtaiRead::ReadDecision::ALLOW) {
        // CR-023：读侧与写侧同一套属主口径。任务不存在对非特权也返回 -4，
        // 否则 -2 / -4 的差异本身就是存在性探针。
        HiLog::Warn(LABEL, "GetTaskStatus denied caller=%{public}d task=%{public}s reason=%{public}s.",
            callerUid, taskId.c_str(), LingtaiRead::ToString(decision));
        return decision == LingtaiRead::ReadDecision::DENY_NOT_FOUND ?
            SHUYUAN_ERR_NOT_FOUND : SHUYUAN_ERR_PERMISSION_DENIED;
    }
    status = it->second.status;
    return SHUYUAN_OK;
}

int32_t LingtaiService::UpdateTaskStatus(const std::string& taskId, const std::string& status)
{
    if (taskId.empty() || status.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    if (it == taskStatus_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    // CR-021：权限 → 闭集 → 状态机，三步都过才落库。原来只校验“属主或特权”，
    // 且状态字符串直写，system 进程可以把别人的任务改成 done，或绕过 PENDING 锁伪造 approved。
    const LingtaiStatus::StatusWrite decision = LingtaiStatus::EvaluateTaskStatusWrite(
        callerUid, it->second.ownerUid, it->second.status, status);
    if (decision != LingtaiStatus::StatusWrite::ALLOW) {
        HiLog::Error(LABEL,
            "UpdateTaskStatus denied: task=%{public}s caller=%{public}d owner=%{public}d "
            "from=%{public}s to=%{public}s reason=%{public}s.",
            taskId.c_str(), callerUid, it->second.ownerUid, it->second.status.c_str(),
            status.c_str(), LingtaiStatus::ToString(decision));
        switch (decision) {
            case LingtaiStatus::StatusWrite::DENY_UNKNOWN_STATUS:
                return SHUYUAN_ERR_INVALID_PARAM;
            case LingtaiStatus::StatusWrite::DENY_STATE:
                return SHUYUAN_ERR_STATE_INVALID;
            default:
                return SHUYUAN_ERR_PERMISSION_DENIED;
        }
    }
    const std::string fromStatus = it->second.status;
    it->second.status = status;
    HiLog::Info(LABEL, "Task %{public}s status %{public}s -> %{public}s by uid=%{public}d.",
        taskId.c_str(), fromStatus.c_str(), status.c_str(), callerUid);
    return SHUYUAN_OK;
}

int32_t LingtaiService::GetTaskOwner(const std::string& taskId, int32_t& ownerUid)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    const bool found = (it != taskStatus_.end());
    const LingtaiRead::ReadDecision decision =
        LingtaiRead::EvaluateTaskRead(callerUid, found, found ? it->second.ownerUid : -1);
    if (decision != LingtaiRead::ReadDecision::ALLOW) {
        // 属主 UID 本身也是信息：能读 owner 就能把“任务 → 谁在跑”整体画出来，
        // 再挑 root 的任务做定向攻击。这里与 GetTaskStatus 同口径。
        HiLog::Warn(LABEL, "GetTaskOwner denied caller=%{public}d task=%{public}s reason=%{public}s.",
            callerUid, taskId.c_str(), LingtaiRead::ToString(decision));
        return decision == LingtaiRead::ReadDecision::DENY_NOT_FOUND ?
            SHUYUAN_ERR_NOT_FOUND : SHUYUAN_ERR_PERMISSION_DENIED;
    }
    ownerUid = it->second.ownerUid;
    return SHUYUAN_OK;
}

int32_t LingtaiService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    ready = ready_;
    return SHUYUAN_OK;
}

int32_t LingtaiService::GetBootStatus(std::string& status)
{
    std::lock_guard<std::mutex> lock(mutex_);
    status = ready_ ? "lingtai:ready" : "lingtai:not-ready";
    return SHUYUAN_OK;
}

bool LingtaiService::IsTerminalStatus(const std::string& status)
{
    return status == "done" || status == "closed" || status == "failed" ||
        status == "rejected" || status == "cancelled" || status == "expired";
}

int32_t LingtaiService::BeginDispatch(const std::string& taskId, const std::string& collabId)
{
    if (taskId.empty() || collabId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    // 派发预占是编排层动作：普通应用既不能替自己“先把状态改成已派发”，
    // 也不能把别的任务预占掉。只认特权身份（root / system）。
    if (!IsPrivilegedUid(callerUid)) {
        HiLog::Error(LABEL, "BeginDispatch denied: task=%{public}s caller=%{public}d not privileged.",
            taskId.c_str(), callerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    // 关键：查状态与置位在同一把锁内完成，和鸣不再需要“先查后派”两次 IPC，
    // 审批中途把任务置为 pending_approval 的动作无法插进这个窗口。
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    if (it == taskStatus_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& rec = it->second;
    if (rec.status == "pending_approval") {
        HiLog::Error(LABEL, "BeginDispatch denied: task=%{public}s status=%{public}s (PENDING lock).",
            taskId.c_str(), rec.status.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    if (IsTerminalStatus(rec.status)) {
        HiLog::Error(LABEL, "BeginDispatch denied: task=%{public}s terminal status=%{public}s.",
            taskId.c_str(), rec.status.c_str());
        return SHUYUAN_ERR_STATE_INVALID;
    }
    if (!rec.dispatchCollab.empty()) {
        // 同一 collabId 视为同一请求重试，幂等返回；换一个 collabId 就是一任务双派发，拒绝。
        if (rec.dispatchCollab == collabId) {
            return SHUYUAN_OK;
        }
        HiLog::Error(LABEL,
            "BeginDispatch denied: task=%{public}s already dispatched to %{public}s, collab=%{public}s.",
            taskId.c_str(), rec.dispatchCollab.c_str(), collabId.c_str());
        return SHUYUAN_ERR_STATE_INVALID;
    }
    rec.statusBeforeDispatch = rec.status;
    rec.status = "dispatched";
    rec.dispatchCollab = collabId;
    HiLog::Info(LABEL, "BeginDispatch reserved: task=%{public}s collab=%{public}s from=%{public}s uid=%{public}d.",
        taskId.c_str(), collabId.c_str(), rec.statusBeforeDispatch.c_str(), callerUid);
    return SHUYUAN_OK;
}

int32_t LingtaiService::AbortDispatch(const std::string& taskId, const std::string& collabId)
{
    if (taskId.empty() || collabId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (!IsPrivilegedUid(callerUid)) {
        HiLog::Error(LABEL, "AbortDispatch denied: task=%{public}s caller=%{public}d not privileged.",
            taskId.c_str(), callerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    if (it == taskStatus_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& rec = it->second;
    // 只回滚自己那次预占，避免“拿旧 collabId 把别人的派发撤掉”。
    if (rec.dispatchCollab != collabId) {
        HiLog::Error(LABEL, "AbortDispatch denied: task=%{public}s reserved=%{public}s collab=%{public}s.",
            taskId.c_str(), rec.dispatchCollab.c_str(), collabId.c_str());
        return SHUYUAN_ERR_STATE_INVALID;
    }
    if (!LingtaiStatus::IsAbortableDispatchStatus(rec.status)) {
        HiLog::Error(LABEL,
            "AbortDispatch denied: task=%{public}s status=%{public}s collab=%{public}s (not a live reservation).",
            taskId.c_str(), rec.status.c_str(), collabId.c_str());
        return SHUYUAN_ERR_STATE_INVALID;
    }
    rec.status = rec.statusBeforeDispatch.empty() ? "pending" : rec.statusBeforeDispatch;
    rec.dispatchCollab.clear();
    rec.statusBeforeDispatch.clear();
    HiLog::Info(LABEL, "AbortDispatch rolled back: task=%{public}s collab=%{public}s to=%{public}s.",
        taskId.c_str(), collabId.c_str(), rec.status.c_str());
    return SHUYUAN_OK;
}

int32_t LingtaiService::VerifyDispatch(const std::string& taskId, const std::string& collabId)
{
    if (taskId.empty() || collabId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    // 只回答特权调用方：派发状态本身是调度内部信息，不向普通应用开放查询，
    // 否则等于给出“哪个任务正在被谁执行”的探测面。
    if (!IsPrivilegedUid(callerUid)) {
        HiLog::Error(LABEL, "VerifyDispatch denied: task=%{public}s caller=%{public}d not privileged.",
            taskId.c_str(), callerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = taskStatus_.find(taskId);
    if (it == taskStatus_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    const TaskRecord& rec = it->second;
    // 两个条件必须同时成立：预占记录仍指向这个协作实例，且任务尚未收口。
    // 只看 status == "dispatched" 是错的：知止消费审批后会把状态改写成
    // `approved`（PENDING 锁），此时派发关系并没有消失，任务仍归这个 collab。
    // 派发关系用独立的 dispatchCollab 字段表达，状态串只表达生命周期/审批锁。
    if (rec.dispatchCollab != collabId || IsTerminalStatus(rec.status)) {
        HiLog::Error(LABEL,
            "VerifyDispatch denied: task=%{public}s status=%{public}s reserved=%{public}s collab=%{public}s.",
            taskId.c_str(), rec.status.c_str(), rec.dispatchCollab.c_str(), collabId.c_str());
        return SHUYUAN_ERR_STATE_INVALID;
    }
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
