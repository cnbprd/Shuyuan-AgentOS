/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_task_closure.h"

#include <ctime>

namespace OHOS {
namespace Shuyuan {
namespace Closure {

const char* ToString(TaskState state)
{
    switch (state) {
        case TaskState::CREATED: return "CREATED";
        case TaskState::ADMITTED: return "ADMITTED";
        case TaskState::PLANNING: return "PLANNING";
        case TaskState::AWAITING_APPROVAL: return "AWAITING_APPROVAL";
        case TaskState::EXECUTING: return "EXECUTING";
        case TaskState::VERIFYING: return "VERIFYING";
        case TaskState::SUCCEEDED: return "SUCCEEDED";
        case TaskState::FAILED: return "FAILED";
        case TaskState::REJECTED: return "REJECTED";
        case TaskState::CANCELLED: return "CANCELLED";
        case TaskState::EXPIRED: return "EXPIRED";
        case TaskState::DEAD_LETTERED: return "DEAD_LETTERED";
        case TaskState::UNKNOWN: return "UNKNOWN";
        default: return "INVALID";
    }
}

bool IsTerminal(TaskState state)
{
    switch (state) {
        case TaskState::SUCCEEDED:
        case TaskState::FAILED:
        case TaskState::REJECTED:
        case TaskState::CANCELLED:
        case TaskState::EXPIRED:
        case TaskState::DEAD_LETTERED:
            return true;
        default:
            return false;
    }
}

bool IsTransitionAllowed(TaskState from, TaskState to)
{
    if (IsTerminal(from) || from == to) {
        return false;
    }
    switch (from) {
        case TaskState::CREATED:
            return to == TaskState::ADMITTED || to == TaskState::REJECTED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::UNKNOWN;
        case TaskState::ADMITTED:
            return to == TaskState::PLANNING || to == TaskState::FAILED ||
                to == TaskState::REJECTED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::PLANNING:
            return to == TaskState::AWAITING_APPROVAL || to == TaskState::EXECUTING ||
                to == TaskState::FAILED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::AWAITING_APPROVAL:
            return to == TaskState::EXECUTING || to == TaskState::REJECTED ||
                to == TaskState::FAILED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::EXECUTING:
            return to == TaskState::VERIFYING || to == TaskState::FAILED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::DEAD_LETTERED || to == TaskState::UNKNOWN;
        case TaskState::VERIFYING:
            return to == TaskState::SUCCEEDED || to == TaskState::FAILED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::UNKNOWN;
        case TaskState::UNKNOWN:
            return IsTerminal(to) || to == TaskState::EXECUTING;
        default:
            return false;
    }
}

bool TaskEvidence::HasAny() const
{
    return !resultDigest.empty() || !resultSummary.empty() || hasResult ||
        !errorCode.empty() || !resourceReceipt.empty() ||
        auditSeq != 0 || reconcileDeadlineEpoch != 0;
}

bool TaskEvidence::Matches(const TaskEvidence& other) const
{
    return resultDigest == other.resultDigest && resultSummary == other.resultSummary &&
        hasResult == other.hasResult && errorCode == other.errorCode &&
        resourceReceipt == other.resourceReceipt && auditSeq == other.auditSeq &&
        reconcileDeadlineEpoch == other.reconcileDeadlineEpoch;
}

int32_t TaskLedger::Create(const std::string& taskId, const std::string& owner, TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it != records_.end()) {
        if (!owner.empty() && !it->second.owner.empty() && owner != it->second.owner) {
            return SHUYUAN_ERR_CONFLICT;
        }
        out = it->second;
        return SHUYUAN_OK;
    }

    TaskRecord record;
    record.taskId = taskId;
    record.owner = owner;
    record.state = TaskState::CREATED;
    record.version = 1;
    record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    records_.emplace(taskId, record);
    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::Attach(const std::string& taskId, const std::string& owner, TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = records_.find(taskId);
    if (it == records_.end()) {
        TaskRecord record;
        record.taskId = taskId;
        record.owner = owner;
        record.state = TaskState::CREATED;
        record.version = 1;
        record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
        it = records_.emplace(taskId, record).first;
    }

    TaskRecord& record = it->second;
    if (record.state == TaskState::CREATED) {
        const int32_t ret = TransitionLocked(record, TaskState::ADMITTED, TaskEvidence(), "attached");
        if (ret != SHUYUAN_OK) {
            return ret;
        }
    }
    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::CompleteLegacy(const std::string& taskId, const std::string& resultSummary,
    TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& record = it->second;

    TaskEvidence evidence;
    evidence.resultSummary = resultSummary;
    evidence.hasResult = true;

    if (record.state == TaskState::SUCCEEDED) {
        if (record.evidence.hasResult && record.evidence.resultSummary == resultSummary) {
            out = record;
            return SHUYUAN_OK;
        }
        return SHUYUAN_ERR_CONFLICT;
    }
    if (IsTerminal(record.state)) {
        return SHUYUAN_ERR_CONFLICT;
    }
    if (record.state == TaskState::CREATED) {
        const int32_t ret = TransitionLocked(record, TaskState::ADMITTED, TaskEvidence(),
            "legacy attach");
        if (ret != SHUYUAN_OK) {
            return ret;
        }
    }

    const TaskState path[] = {
        TaskState::PLANNING, TaskState::EXECUTING, TaskState::VERIFYING, TaskState::SUCCEEDED,
    };
    for (TaskState target : path) {
        if (record.state == target) {
            continue;
        }
        if (!IsTransitionAllowed(record.state, target)) {
            return SHUYUAN_ERR_STATE_INVALID;
        }
        const int32_t ret = TransitionLocked(record, target,
            target == TaskState::SUCCEEDED ? evidence : TaskEvidence(), "legacy finish");
        if (ret != SHUYUAN_OK) {
            return ret;
        }
    }

    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::TransitionLocked(TaskRecord& record, TaskState to,
    const TaskEvidence& evidence, const std::string& reason)
{
    if (!IsTransitionAllowed(record.state, to)) {
        return SHUYUAN_ERR_STATE_INVALID;
    }

    if (to == TaskState::UNKNOWN) {
        if (evidence.reconcileDeadlineEpoch <= static_cast<int64_t>(std::time(nullptr))) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
    } else if (IsTerminal(to)) {
        if (!evidence.HasAny()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if (to == TaskState::SUCCEEDED && evidence.resultDigest.empty() &&
            !evidence.hasResult) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if ((to == TaskState::FAILED || to == TaskState::REJECTED ||
            to == TaskState::EXPIRED || to == TaskState::DEAD_LETTERED) &&
            evidence.errorCode.empty()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if (to == TaskState::CANCELLED && evidence.resourceReceipt.empty()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
    }

    record.state = to;
    record.version++;
    record.evidence = evidence;
    record.reason = reason;
    record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    return SHUYUAN_OK;
}

int32_t TaskLedger::Transition(const std::string& taskId, uint64_t expectedVersion, TaskState to,
    const TaskEvidence& evidence, const std::string& reason, TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& record = it->second;

    // 重复写同一终态：证据一致则幂等成功，证据不同则是冲突，不能悄悄覆盖。
    if (record.state == to && IsTerminal(to)) {
        out = record;
        return evidence.Matches(record.evidence) ? SHUYUAN_OK : SHUYUAN_ERR_CONFLICT;
    }

    if (expectedVersion != record.version) {
        return SHUYUAN_ERR_CONFLICT;
    }
    if (IsTerminal(record.state)) {
        return SHUYUAN_ERR_CONFLICT;
    }

    const int32_t ret = TransitionLocked(record, to, evidence, reason);
    if (ret == SHUYUAN_OK) {
        out = record;
    }
    return ret;
}

int32_t TaskLedger::Get(const std::string& taskId, TaskRecord& out) const
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    out = it->second;
    return SHUYUAN_OK;
}

size_t TaskLedger::Size() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return records_.size();
}

void TaskLedger::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    records_.clear();
}

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS
