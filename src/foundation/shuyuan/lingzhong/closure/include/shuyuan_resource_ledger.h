/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P1 资源借还账本：任务申请的资源必须有登记，释放必须有回执。
 * 当前是进程内账本，不含 WAL；它解决“借还没账”，不解决“掉电恢复”。
 */
#ifndef SHUYUAN_RESOURCE_LEDGER_H
#define SHUYUAN_RESOURCE_LEDGER_H

#include "shuyuan_common.h"

#include <cstdint>
#include <map>
#include <mutex>
#include <string>

namespace OHOS {
namespace Shuyuan {
namespace Closure {

struct ResourceLease {
    std::string taskId;
    std::string resourceId;
    int64_t units = 0;
    int64_t acquiredAtEpoch = 0;
};

class ResourceLedger {
public:
    ResourceLedger() = default;

    /**
     * 借入资源；同一 taskId + resourceId 累加 units。
     * taskId/resourceId 为空、units<=0 返回 INVALID_PARAM。
     */
    int32_t Acquire(const std::string& taskId, const std::string& resourceId, int64_t units,
        ResourceLease& out, int64_t nowEpoch = 0);

    /**
     * 归还部分/全部资源；units 超过持有量返回 CONFLICT。
     * 全部归还时删除租约，并输出带 task/resource/units 的 receipt。
     */
    int32_t Release(const std::string& taskId, const std::string& resourceId, int64_t units,
        std::string& receipt, int64_t nowEpoch = 0);

    /** 归还某任务的全部资源；返回释放的 units 总数，receipt 为空表示无资源。 */
    int64_t ReleaseAll(const std::string& taskId, std::string& receipt, int64_t nowEpoch = 0);

    int64_t OutstandingUnits(const std::string& taskId) const;
    bool Get(const std::string& taskId, const std::string& resourceId, ResourceLease& out) const;
    size_t Size() const;
    void Reset();

private:
    mutable std::mutex mutex_;
    // taskId -> resourceId -> lease
    std::map<std::string, std::map<std::string, ResourceLease>> leases_;
};

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_RESOURCE_LEDGER_H
