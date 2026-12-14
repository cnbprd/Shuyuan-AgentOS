/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGTAI_CAPACITY_H
#define SHUYUAN_LINGTAI_CAPACITY_H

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

/**
 * 代理注册表准入（CR-019）。
 *
 * `RegisterAgent` 原来把 `name + ":" + capabilities` 直接塞进 map：没有属主、没有条数
 * 上界、没有字符串长度上界。任何应用都能用超长能力串或海量注册吃光灵台内存，也能
 * `UnregisterAgent` 掉别人的代理。注册表没有“终态”可回收，所以只做两件事：
 * 长度校验 + 条数配额（全局 + 属主），满了直接拒绝。
 */
enum class AgentAdmission {
    ADMIT = 0,
    REJECT_OWNER_QUOTA = 1,
    REJECT_TABLE_FULL = 2,
};

struct AgentCapacityLimits {
    size_t maxTotal = 256;
    size_t maxPerOwner = 16;
    size_t maxNameBytes = 64;
    size_t maxCapabilitiesBytes = 1024;
};

inline const char *ToString(AgentAdmission admission)
{
    switch (admission) {
        case AgentAdmission::ADMIT: return "admit";
        case AgentAdmission::REJECT_OWNER_QUOTA: return "reject_owner_quota";
        case AgentAdmission::REJECT_TABLE_FULL: return "reject_table_full";
        default: return "unknown";
    }
}

/** 名称与能力串的长度校验；空名称由调用方先行拒绝。 */
inline bool ValidateAgentPayload(size_t nameBytes, size_t capabilitiesBytes,
    const AgentCapacityLimits& limits = AgentCapacityLimits())
{
    return nameBytes > 0 && nameBytes <= limits.maxNameBytes &&
        capabilitiesBytes <= limits.maxCapabilitiesBytes;
}

inline AgentAdmission EvaluateAgentAdmission(size_t total, size_t owned,
    const AgentCapacityLimits& limits = AgentCapacityLimits())
{
    if (owned >= limits.maxPerOwner) {
        return AgentAdmission::REJECT_OWNER_QUOTA;
    }
    if (total >= limits.maxTotal) {
        return AgentAdmission::REJECT_TABLE_FULL;
    }
    return AgentAdmission::ADMIT;
}

} // namespace LingtaiCapacity
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGTAI_CAPACITY_H