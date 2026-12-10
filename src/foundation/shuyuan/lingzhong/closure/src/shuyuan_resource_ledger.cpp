/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_resource_ledger.h"

#include <ctime>
#include <utility>

namespace OHOS {
namespace Shuyuan {
namespace Closure {

namespace {
int64_t NowOr(int64_t nowEpoch)
{
    return nowEpoch > 0 ? nowEpoch : static_cast<int64_t>(std::time(nullptr));
}
}

int32_t ResourceLedger::Acquire(const std::string& taskId, const std::string& resourceId,
    int64_t units, ResourceLease& out, int64_t nowEpoch)
{
    if (taskId.empty() || resourceId.empty() || units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    ResourceLease& lease = leases_[taskId][resourceId];
    if (lease.units == 0) {
        lease.taskId = taskId;
        lease.resourceId = resourceId;
        lease.acquiredAtEpoch = NowOr(nowEpoch);
    }
    lease.units += units;
    out = lease;
    return SHUYUAN_OK;
}

int32_t ResourceLedger::Release(const std::string& taskId, const std::string& resourceId,
    int64_t units, std::string& receipt, int64_t nowEpoch)
{
    if (taskId.empty() || resourceId.empty() || units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    auto leaseIt = taskIt->second.find(resourceId);
    if (leaseIt == taskIt->second.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    if (units > leaseIt->second.units) {
        return SHUYUAN_ERR_CONFLICT;
    }
    leaseIt->second.units -= units;
    if (leaseIt->second.units == 0) {
        taskIt->second.erase(leaseIt);
    }
    if (taskIt->second.empty()) {
        leases_.erase(taskIt);
    }
    receipt = "released:" + taskId + ":" + resourceId + ":" + std::to_string(units) + "@" +
        std::to_string(NowOr(nowEpoch));
    return SHUYUAN_OK;
}

int64_t ResourceLedger::ReleaseAll(const std::string& taskId, std::string& receipt,
    int64_t nowEpoch)
{
    if (taskId.empty()) {
        receipt.clear();
        return 0;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        receipt.clear();
        return 0;
    }
    int64_t total = 0;
    for (const auto& entry : taskIt->second) {
        total += entry.second.units;
    }
    leases_.erase(taskIt);
    receipt = "released-all:" + taskId + ":" + std::to_string(total) + "@" +
        std::to_string(NowOr(nowEpoch));
    return total;
}

int64_t ResourceLedger::OutstandingUnits(const std::string& taskId) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    const auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return 0;
    }
    int64_t total = 0;
    for (const auto& entry : taskIt->second) {
        total += entry.second.units;
    }
    return total;
}

bool ResourceLedger::Get(const std::string& taskId, const std::string& resourceId,
    ResourceLease& out) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    const auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return false;
    }
    const auto leaseIt = taskIt->second.find(resourceId);
    if (leaseIt == taskIt->second.end()) {
        return false;
    }
    out = leaseIt->second;
    return true;
}

size_t ResourceLedger::Size() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    size_t count = 0;
    for (const auto& task : leases_) {
        count += task.second.size();
    }
    return count;
}

void ResourceLedger::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    leases_.clear();
}

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS
