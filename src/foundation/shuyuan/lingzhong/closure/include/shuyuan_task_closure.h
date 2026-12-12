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
#include <vector>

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
    // 0 表示未设置 TTL；非 0 时由 ExpireOverdue 扫描并收口到 EXPIRED。
    int64_t deadlineEpoch = 0;
};

/**
 * 任务账本：内存状态 + 追加式 WAL。
 *
 * 并发：所有方法内部加锁，可被多个 IPC 线程调用。
 * 持久化：每次成功变更先追加一条带 FNV-1a 校验的记录并 fsync；写失败回滚内存。
 * 重启时重放 WAL，同一 taskId 以最后一条有效记录为准。
 * WAL 超过阈值时按当前任务记录生成快照并原子替换；快照不保留历史版本。
 * 边界：损坏的中间记录会让 OpenWal 返回 IO 错误。
 */
class TaskLedger {
public:
    /** 压缩时保留的最近历史 WAL 代数；更多历史由外部归档承担。 */
    static constexpr int kMaxWalArchives = 2;

    explicit TaskLedger(const std::string& walPath = "");
    ~TaskLedger();

    TaskLedger(const TaskLedger&) = delete;
    TaskLedger& operator=(const TaskLedger&) = delete;

    /** 打开并重放 WAL；重复调用会先关闭旧文件。空路径表示纯内存模式。 */
    int32_t OpenWal(const std::string& walPath);
    void CloseWal();
    bool IsWalOpen() const;
    std::string WalPath() const;
    /**
     * 列出压缩保留的历史 WAL 归档，最新在前；无归档返回 0。
     * 归档文件不参与启动重放，只用于审计/人工恢复。
     */
    size_t ListArchives(std::vector<std::string>& out) const;
    /**
     * 只读校验并加载指定代归档，out 按 taskId 排序，语义与启动重放一致。
     * 归档不存在返回 SHUYUAN_ERR_NOT_FOUND；代数越界返回 SHUYUAN_ERR_INVALID_PARAM；
     * 校验失败返回 SHUYUAN_ERR_IO。此接口不修改主 WAL，也不把归档接入启动重放。
     */
    int32_t ReadArchive(int generation, std::vector<TaskRecord>& out) const;
    /**
     * 离线恢复：校验指定代归档，复制为临时文件，用硬链接保留旧主 WAL 备份，
     * 再把临时文件原子替换为主 WAL；成功后 backupPath 为旧 WAL 备份
     * （主 WAL 不存在时为空），restoredCount 为归档记录数。
     *
     * 调用方必须确保令终服务已停止、没有线程正在使用 walPath；本接口不负责停服务。
     * 备份依赖 walPath 同目录硬链接；文件系统不支持硬链接时返回 IO，不碰主 WAL。
     * 归档缺失/校验失败/空归档/复制/rename/父目录 fsync 失败返回错误；失败时尽量保留旧主 WAL。
     * 若最终父目录 fsync 失败，新主 WAL 已可见、备份已存在，调用方不能假设旧 WAL 仍可读。
     */
    static int32_t RestoreWalFile(const std::string& walPath, int generation,
        std::string& backupPath, size_t& restoredCount);

    /** 创建任务；重复创建是幂等成功，返回已有记录。 */
    int32_t Create(const std::string& taskId, const std::string& owner, TaskRecord& out,
        int64_t deadlineEpoch = 0);

    /**
     * 旧 AttachTask 的兼容入口：创建并转入 ADMITTED；重复挂接幂等。
     * 已终态任务不做状态变更，直接返回原记录。
     */
    int32_t Attach(const std::string& taskId, const std::string& owner, TaskRecord& out,
        int64_t deadlineEpoch = 0);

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
    /**
     * 把 WAL 重写为“当前任务记录”快照并原子替换；不保留历史版本。
     * 压缩前把当前 WAL 复制为 `.archive.1`，旧归档顺移，最多保留
     * `kMaxWalArchives` 代；归档不参与启动重放。
     * 无 WAL 时为空操作；归档/临时写/fsync/rename 失败返回 SHUYUAN_ERR_IO，
     * 旧 WAL 不变。rename 后父目录 fsync 失败也返回 SHUYUAN_ERR_IO，
     * 但新快照已替换旧 WAL；此时不能假设旧 WAL 仍可读，调用方应重试并重新打开账本。
     * 自动压缩在追加后触发（阈值见实现），此入口供测试与显式维护。
     */
    int32_t Compact();
    /** 清空内存并截断 WAL；仅用于测试/显式重置。 */
    void Reset();

    /**
     * 设置任务 TTL 截止时间（epoch 秒），version 递增以让旧 CAS 失效。
     * deadlineEpoch<=0 表示取消 TTL。
     */
    int32_t SetDeadline(const std::string& taskId, int64_t deadlineEpoch, TaskRecord& out);

    /**
     * 扫描并收口过期任务：非终态且 deadline<=now 的任务转 EXPIRED，
     * errorCode=TTL_EXPIRED。返回成功收口数量，expired 返回这些记录。
     */
    size_t ExpireOverdue(int64_t nowEpoch, std::vector<TaskRecord>& expired);

    /**
     * UNKNOWN 对账：reconcileDeadline<=now 的 UNKNOWN 任务转 FAILED，
     * errorCode=RECONCILE_TIMEOUT。返回成功对账数量。
     */
    size_t ReconcileUnknown(int64_t nowEpoch, std::vector<TaskRecord>& reconciled);

    /** 列出所有 DEAD_LETTERED 任务，供死信消费/人工复核。 */
    size_t ListDeadLetters(std::vector<TaskRecord>& out) const;

private:
    int32_t TransitionLocked(TaskRecord& record, TaskState to, const TaskEvidence& evidence,
        const std::string& reason);
    int32_t CommitLocked(TaskRecord& record, const TaskRecord& before);
    int32_t AppendLocked(const TaskRecord& record);
    int32_t CompactLocked();
    int32_t ArchiveCurrentWalLocked();
    std::string ArchivePathLocked(int generation) const;
    static int32_t ValidateWalFile(const std::string& path, std::vector<TaskRecord>& out);
    int32_t LoadLocked();
    int32_t TruncateLocked();

    mutable std::mutex mutex_;
    std::unordered_map<std::string, TaskRecord> records_;
    std::string walPath_;
    int walFd_ = -1;
};

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_TASK_CLOSURE_H
