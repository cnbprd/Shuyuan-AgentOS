/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGTAI_TASK_CAPACITY_H
#define SHUYUAN_LINGTAI_TASK_CAPACITY_H

#include <cstddef>
#include <string>

namespace OHOS {
namespace Shuyuan {
namespace LingtaiCapacity {

/**
 * 任务表准入判决（CR-018）。
 *
 * 背景：SubmitIntent 原本对任何 uid 无条件插入 `taskStatus_[taskId]`，任务表没有
 * 任何上界。任意应用循环调用即可让灵台内存无界增长，最终把系统服务打爆——不需要
 * root、不需要权限，也不需要触发任何审批。给表加上界时不能只加“满就拒”，否则
 * 正常应用的终态历史会永久占位，跑满 64 个任务后再也建不了新任务。所以准入分四态：
 * 直接准入、先回收自己的终态任务、先回收全局最旧终态任务、拒绝。
 *
 * 纯函数，不碰锁、不碰 IPC，便于主机侧穷举边界；服务层只负责取计数和挑最旧记录。
 */
enum class TaskAdmission {
    ADMIT = 0,
    EVICT_OWN_THEN_ADMIT = 1,
    EVICT_ANY_THEN_ADMIT = 2,
    REJECT_OWNER_QUOTA = 3,
    REJECT_TABLE_FULL = 4,
};

struct TaskCapacityLimits {
    // 全局任务表硬上界：每条记录约百字节量级，4096 条约数百 KiB，
    // 足以覆盖单机演示与中等并发，又不会让一个进程把 SA 内存吃光。
    size_t maxTotal = 4096;
    // 单属主上界：只算“还活着”的任务；终态历史可被回收，不占长期配额。
    size_t maxPerOwner = 64;
};

inline const char *ToString(TaskAdmission admission)
{
    switch (admission) {
        case TaskAdmission::ADMIT: return "admit";
        case TaskAdmission::EVICT_OWN_THEN_ADMIT: return "evict_own_then_admit";
        case TaskAdmission::EVICT_ANY_THEN_ADMIT: return "evict_any_then_admit";
        case TaskAdmission::REJECT_OWNER_QUOTA: return "reject_owner_quota";
        case TaskAdmission::REJECT_TABLE_FULL: return "reject_table_full";
        default: return "unknown";
    }
}

/**
 * @param total       当前表内任务总数（含终态）
 * @param owned       当前调用方名下任务数（含终态）
 * @param hasOwnTerminal 调用方名下是否存在终态任务（可回收）
 * @param hasAnyTerminal 表内是否存在任意终态任务（可回收）
 */
inline TaskAdmission EvaluateTaskAdmission(size_t total, size_t owned, bool hasOwnTerminal,
    bool hasAnyTerminal, const TaskCapacityLimits& limits = TaskCapacityLimits())
{
    if (total < limits.maxTotal && owned < limits.maxPerOwner) {
        return TaskAdmission::ADMIT;
    }
    // 属主配额优先判：不能让“全局还有空位”掩盖单个应用刷表。
    if (owned >= limits.maxPerOwner) {
        if (hasOwnTerminal) {
            return TaskAdmission::EVICT_OWN_THEN_ADMIT;
        }
        return TaskAdmission::REJECT_OWNER_QUOTA;
    }
    if (hasAnyTerminal) {
        return TaskAdmission::EVICT_ANY_THEN_ADMIT;
    }
    return TaskAdmission::REJECT_TABLE_FULL;
}

} // namespace LingtaiCapacity
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGTAI_TASK_CAPACITY_H