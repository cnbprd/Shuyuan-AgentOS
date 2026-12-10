/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P0 任务闭环状态机：把“无闭环，不动作”落成可编译、可测试的硬约束。
 *
 * 本核心只管理状态与终态证据，不执行真实任务、不持久化。
 * 持久化、TTL 扫描、对账器与 IPC 接入是后续步骤；当前先在主机侧跑通
 * “非法转移进不去、终态覆盖不了、重复完成不重复执行”。
 */
#ifndef SHUYUAN_TASK_CLOSURE_H
#define SHUYUAN_TASK_CLOSURE_H

#include "shuyuan_common.h"

#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>

namespace OHOS {
namespace Shuyuan {
namespace Closure {

enum class TaskState {
    CREATED = 0,
    ADMITTED = 1,
    PLANNING = 2,
    AWAITING_APPROVAL = 3,
    EXECUTING = 4,
    VERIFYING = 5,
    SUCCEEDED = 6,
    FAILED = 7,
    REJECTED = 8,
    CANCELLED = 9,
    EXPIRED = 10,
    DEAD_LETTERED = 11,
    UNKNOWN = 12,
};

const char* ToString(TaskState state);
bool IsTerminal(TaskState state);
bool IsTransitionAllowed(TaskState from, TaskState to);

/** 终态证据：至少一项非空，才允许写终态。 */
struct TaskEvidence {
    std::string resultDigest;
    std::string resultSummary;
    bool hasResult = false;
    std::string errorCode;
    std::string resourceReceipt;
    uint64_t auditSeq = 0;
    int64_t reconcileDeadlineEpoch = 0;

    bool HasAny() const;
    bool Matches(const TaskEvidence& other) const;
};

struct TaskRecord {
    std::string taskId;
    std::string owner;
    TaskState state = TaskState::CREATED;
    uint64_t version = 0;
    TaskEvidence evidence;
    std::string reason;
    int64_t updatedAtEpoch = 0;
};

/**
 * 内存态任务账本。
 *
 * 并发：所有方法内部加锁，可被多个 IPC 线程调用。
 * 持久化：没有。进程退出即丢失；这是 P0 的明确边界，不是生产实现。
 */
class TaskLedger {
public:
    TaskLedger() = default;

    /** 创建任务；重复创建是幂等成功，返回已有记录。 */
    int32_t Create(const std::string& taskId, const std::string& owner, TaskRecord& out);

    /**
     * 旧 AttachTask 的兼容入口：创建并转入 ADMITTED；重复挂接幂等。
     * 已终态任务不做状态变更，直接返回原记录。
     */
    int32_t Attach(const std::string& taskId, const std::string& owner, TaskRecord& out);

    /**
     * 旧 FinishTask 的兼容入口：从 CREATED/ADMITTED/PLANNING/EXECUTING/VERIFYING
     * 沿合法路径补到 SUCCEEDED，并记录 resultSummary。
     * 这不是“跳态”：中间状态会逐条写入账本；新客户端应使用 Transition。
     */
    int32_t CompleteLegacy(const std::string& taskId, const std::string& resultSummary,
        TaskRecord& out);

    /**
     * 以 expectedVersion 做 CAS 转移。
     * - expectedVersion 不匹配 -> SHUYUAN_ERR_CONFLICT
     * - 非法转移 / 终态被覆盖 -> SHUYUAN_ERR_STATE_INVALID 或 CONFLICT
     * - 终态缺少证据 -> SHUYUAN_ERR_INVALID_PARAM
     * - 重复写同一终态且证据一致 -> SHUYUAN_OK（幂等）
     */
    int32_t Transition(const std::string& taskId, uint64_t expectedVersion, TaskState to,
        const TaskEvidence& evidence, const std::string& reason, TaskRecord& out);

    int32_t Get(const std::string& taskId, TaskRecord& out) const;
    size_t Size() const;
    void Reset();

private:
    int32_t TransitionLocked(TaskRecord& record, TaskState to, const TaskEvidence& evidence,
        const std::string& reason);

    mutable std::mutex mutex_;
    std::unordered_map<std::string, TaskRecord> records_;
};

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_TASK_CLOSURE_H
