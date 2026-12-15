/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_RESOURCE_POLICY_H
#define SHUYUAN_RESOURCE_POLICY_H

#include "shuyuan_common.h"

#include <cstddef>
#include <cstdint>
#include <limits>

namespace OHOS {
namespace Shuyuan {
namespace LingzhongResource {

/**
 * 资源租约的准入上界（CR-026）。
 *
 * CR-025 只卡了 `resourceId` 的长度，没有卡**数量**与**单位数**：
 *   - `units` 只校验 `> 0`，一次 `INT64_MAX` 就能把资源池“借空”；
 *   - 同一个任务不断换 `resourceId`，租约表可以无界增长；
 *   - 跨任务累加没有全局条数上界。
 *
 * 上界取值：
 *   - 单次与单条累计 1,000,000 units：够跑大模型推理的一档配额，远小于溢出边界；
 *   - 单任务 32 条租约：资源名是 `cpu-core`/`gpu-mem` 这类粗粒度资源；
 *   - 全局 4096 条：与灵台任务表全局上界同量级，避免一个服务把内存吃穿。
 *
 * 纯函数，不碰锁、不碰 IPC；账本在**插入任何 map 节点之前**调用它。
 * 这一点很关键：旧实现先 `leases_[taskId][resourceId]` 再判溢出，
 * 失败的申请也会留下一个空租约节点，反而成为配额绕过/内存增长的入口。
 */

inline constexpr int64_t kMaxUnitsPerLease = 1000000;
inline constexpr std::size_t kMaxLeasesPerTask = 32;
inline constexpr std::size_t kMaxLeasesGlobal = 4096;

enum class AcquireDecision {
    ALLOW,
    DENY_INVALID_UNITS,
    DENY_UNITS_TOO_LARGE,
    DENY_LEASE_UNITS_LIMIT,
    DENY_TASK_LEASE_QUOTA,
    DENY_GLOBAL_LEASE_QUOTA,
    DENY_OVERFLOW,
};

/**
 * @param units          本次申请的单位数
 * @param heldUnits      该 taskId + resourceId 已持有的单位数（不存在传 0）
 * @param taskLeaseCount 该任务当前持有的**不同 resourceId** 条数
 * @param globalLeaseCount 全账本当前租约条数
 * @param taskHasLease   该 taskId + resourceId 是否已存在
 */
inline AcquireDecision EvaluateAcquire(int64_t units, int64_t heldUnits,
    std::size_t taskLeaseCount, std::size_t globalLeaseCount, bool taskHasLease)
{
    if (units <= 0) {
        return AcquireDecision::DENY_INVALID_UNITS;
    }
    if (units > kMaxUnitsPerLease) {
        return AcquireDecision::DENY_UNITS_TOO_LARGE;
    }
    if (heldUnits > std::numeric_limits<int64_t>::max() - units) {
        return AcquireDecision::DENY_OVERFLOW;
    }
    // 单条租约的总量也要有上界：只卡单次，1001 次 100 万照样能堆到十亿。
    if (heldUnits > kMaxUnitsPerLease - units) {
        return AcquireDecision::DENY_LEASE_UNITS_LIMIT;
    }
    // 配额只约束“新增键”；已有租约继续追加单位不占新条目。
    if (!taskHasLease) {
        if (taskLeaseCount >= kMaxLeasesPerTask) {
            return AcquireDecision::DENY_TASK_LEASE_QUOTA;
        }
        if (globalLeaseCount >= kMaxLeasesGlobal) {
            return AcquireDecision::DENY_GLOBAL_LEASE_QUOTA;
        }
    }
    return AcquireDecision::ALLOW;
}

/** 入参错误映射 `-3`；配额与溢出映射 `-6`（与灵台任务表配额口径一致）。 */
inline int32_t ErrorCode(AcquireDecision decision)
{
    switch (decision) {
        case AcquireDecision::ALLOW:
            return SHUYUAN_OK;
        case AcquireDecision::DENY_INVALID_UNITS:
        case AcquireDecision::DENY_UNITS_TOO_LARGE:
            return SHUYUAN_ERR_INVALID_PARAM;
        case AcquireDecision::DENY_LEASE_UNITS_LIMIT:
        case AcquireDecision::DENY_TASK_LEASE_QUOTA:
        case AcquireDecision::DENY_GLOBAL_LEASE_QUOTA:
        case AcquireDecision::DENY_OVERFLOW:
            return SHUYUAN_ERR_CONFLICT;
        default:
            return SHUYUAN_ERR_CONFLICT;
    }
}

inline const char* ToString(AcquireDecision decision)
{
    switch (decision) {
        case AcquireDecision::ALLOW:
            return "allow";
        case AcquireDecision::DENY_INVALID_UNITS:
            return "deny_invalid_units";
        case AcquireDecision::DENY_UNITS_TOO_LARGE:
            return "deny_units_too_large";
        case AcquireDecision::DENY_LEASE_UNITS_LIMIT:
            return "deny_lease_units_limit";
        case AcquireDecision::DENY_TASK_LEASE_QUOTA:
            return "deny_task_lease_quota";
        case AcquireDecision::DENY_GLOBAL_LEASE_QUOTA:
            return "deny_global_lease_quota";
        case AcquireDecision::DENY_OVERFLOW:
            return "deny_overflow";
        default:
            return "unknown";
    }
}

} // namespace LingzhongResource
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_RESOURCE_POLICY_H