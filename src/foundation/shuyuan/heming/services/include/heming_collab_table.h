/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_HEMING_COLLAB_TABLE_H
#define SHUYUAN_HEMING_COLLAB_TABLE_H

#include <cstddef>
#include <cstdint>
#include <deque>
#include <map>
#include <string>
#include <utility>

namespace OHOS {
namespace Shuyuan {

/**
 * 和鸣协作实例状态表（host 可编译的纯数据结构）。
 *
 * 修复两类原有缺陷：
 *   1. 原 `collabStatus_` 只增不删（失败占位才 erase，成功项永不回收），且无条数上界。
 *      任何应用都能“建任务 → DispatchPlan → 置终态 → 再建任务”循环，灵台任务表有
 *      4096 上界会回收终态，和鸣这张表却无限增长。现按 FIFO 限制条目数：满时淘汰最早
 *      的协作记录（状态仅作查询视图，派发资格以灵台 dispatchCollab 为准，不依赖本表）。
 *   2. 原 `GetCollabStatus` 不校验调用方身份，collabId 又是可预测的自增号
 *      （C-3001、C-3002…），任意进程可枚举他人任务是否已派发。现每条记录保存
 *      ownerUid，只允许任务属主或特权调用方查询；不存在与无权返回同一个 false，
 *      服务层统一映射为 -2，避免成为存在性探针。
 */
class HemingCollabTable {
public:
    static constexpr size_t kMaxEntries = 4096;
    static constexpr size_t kMaxCollabIdBytes = 64;

    struct Entry {
        std::string status;
        int32_t ownerUid = -1;
    };

    /** 清空记录（OnStop/重启）。保留 seq_，同一进程内 OnStop→OnStart 不复用 collabId。 */
    void Clear()
    {
        entries_.clear();
        order_.clear();
    }

    /** 预占一个新 collabId（状态 reserving）。满 4096 条时淘汰最早记录，保证内存有界。 */
    std::string Reserve(int32_t ownerUid)
    {
        while (entries_.size() >= kMaxEntries && !order_.empty()) {
            entries_.erase(order_.front());
            order_.pop_front();
        }
        std::string candidate;
        do {
            ++seq_;
            candidate = "C-" + std::to_string(3000 + seq_);
        } while (entries_.find(candidate) != entries_.end());
        Entry entry;
        entry.status = "reserving";
        entry.ownerUid = ownerUid;
        entries_.emplace(candidate, std::move(entry));
        order_.push_back(candidate);
        return candidate;
    }

    void MarkDispatched(const std::string& collabId)
    {
        auto it = entries_.find(collabId);
        if (it != entries_.end()) {
            it->second.status = "dispatched";
        }
    }

    /** 灵台预占失败时撤回占位，同时从顺序队列移除，防止取消项拖住后续淘汰。 */
    void Cancel(const std::string& collabId)
    {
        entries_.erase(collabId);
        for (auto it = order_.begin(); it != order_.end(); ++it) {
            if (*it == collabId) {
                order_.erase(it);
                break;
            }
        }
    }

    bool Get(const std::string& collabId, int32_t callerUid, bool callerIsPrivileged,
        std::string& status) const
    {
        if (collabId.empty() || collabId.size() > kMaxCollabIdBytes) {
            return false;
        }
        const auto it = entries_.find(collabId);
        if (it == entries_.end()) {
            return false;
        }
        if (!callerIsPrivileged && it->second.ownerUid != callerUid) {
            return false;
        }
        status = it->second.status;
        return true;
    }

    size_t Size() const
    {
        return entries_.size();
    }

private:
    std::map<std::string, Entry> entries_;
    std::deque<std::string> order_;
    uint64_t seq_ = 0;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_HEMING_COLLAB_TABLE_H