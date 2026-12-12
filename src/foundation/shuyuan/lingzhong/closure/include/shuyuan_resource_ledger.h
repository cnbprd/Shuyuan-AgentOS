/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P1 资源借还账本：任务申请的资源必须有登记，释放必须有回执。
 * 支持可选追加式 WAL；WAL 达到阈值时按当前租约生成快照并原子替换，
 * 避免长期运行只增不减。快照不保留历史 A/R/X 明细。
 */
#ifndef SHUYUAN_RESOURCE_LEDGER_H
#define SHUYUAN_RESOURCE_LEDGER_H

#include "shuyuan_common.h"

#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <vector>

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
    explicit ResourceLedger(const std::string& walPath = "");
    ~ResourceLedger();

    ResourceLedger(const ResourceLedger&) = delete;
    ResourceLedger& operator=(const ResourceLedger&) = delete;

    /** 打开并重放 WAL；重复调用会先关闭旧文件。空路径表示纯内存模式。 */
    int32_t OpenWal(const std::string& walPath);
    void CloseWal();
    bool IsWalOpen() const;
    std::string WalPath() const;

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

    /** 归还某任务的全部资源；返回释放的 units 总数，receipt 为空表示无资源。
     *  WAL 写失败时内存回滚，返回 SHUYUAN_ERR_IO。 */
    int64_t ReleaseAll(const std::string& taskId, std::string& receipt, int64_t nowEpoch = 0);

    int64_t OutstandingUnits(const std::string& taskId) const;
    bool Get(const std::string& taskId, const std::string& resourceId, ResourceLease& out) const;
    /** 列出当前仍持有租约的 taskId（按字典序），供启动孤儿/终态对账扫描。 */
    size_t ListTaskIds(std::vector<std::string>& taskIds) const;
    /**
     * 把 WAL 重写为“当前租约”快照并原子替换；不保留历史 A/R/X 明细。
     * 无 WAL 时为空操作；写临时文件/fsync/rename 失败返回 SHUYUAN_ERR_IO，旧 WAL 不变。
     * rename 后父目录 fsync 失败也返回 SHUYUAN_ERR_IO，但新快照已替换旧 WAL；
     * 此时不能假设旧 WAL 仍可读，调用方应重试并重新打开账本。
     * 自动压缩在追加后触发（阈值见实现），此入口供测试与显式维护。
     */
    int32_t Compact();
    size_t Size() const;
    /** 清空内存并截断 WAL；仅用于测试/显式重置。 */
    void Reset();

private:
    int32_t AcquireLocked(const std::string& taskId, const std::string& resourceId, int64_t units,
        ResourceLease& out, int64_t nowEpoch);
    int32_t ReleaseLocked(const std::string& taskId, const std::string& resourceId, int64_t units,
        std::string& receipt, int64_t nowEpoch);
    int64_t ReleaseAllLocked(const std::string& taskId, std::string& receipt, int64_t nowEpoch);
    int32_t AppendLocked(char op, const std::string& taskId, const std::string& resourceId,
        int64_t units, int64_t nowEpoch);
    int32_t CompactLocked();
    int32_t LoadLocked();
    int32_t TruncateLocked();

    mutable std::mutex mutex_;
    // taskId -> resourceId -> lease
    std::map<std::string, std::map<std::string, ResourceLease>> leases_;
    std::string walPath_;
    int walFd_ = -1;
};

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_RESOURCE_LEDGER_H
