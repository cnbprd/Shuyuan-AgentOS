/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "heming_collab_table.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::HemingCollabTable;

namespace {
int g_total = 0;
int g_failed = 0;

void Check(const char* name, bool ok, const std::string& detail = "")
{
    ++g_total;
    if (ok) {
        std::printf("[heming-collab] %s=ok\n", name);
    } else {
        ++g_failed;
        std::printf("[heming-collab] %s=FAIL %s\n", name, detail.c_str());
    }
}
} // namespace

int main()
{
    // 1) 预占 -> 派发状态；属主可读，跨属主不可读，特权可读。
    HemingCollabTable table;
    const std::string own = table.Reserve(2000);
    Check("reserve_id_first", own == "C-3001", own);
    Check("reserve_size_one", table.Size() == 1);
    std::string status;
    Check("owner_read_reserving",
        table.Get(own, 2000, false, status) && status == "reserving", status);
    table.MarkDispatched(own);
    Check("owner_read_dispatched",
        table.Get(own, 2000, false, status) && status == "dispatched", status);
    Check("cross_owner_read_denied", !table.Get(own, 2001, false, status));
    Check("privileged_read_allowed", table.Get(own, 1000, true, status) && status == "dispatched");
    Check("empty_id_denied", !table.Get("", 2000, false, status));
    Check("oversized_id_denied",
        !table.Get(std::string(HemingCollabTable::kMaxCollabIdBytes + 1, 'c'), 2000, true, status));
    Check("missing_id_denied", !table.Get("C-999999", 2000, false, status));

    // 2) 取消占位：条目移除、ID 不复用、队列不积累已取消项。
    const std::string canceled = table.Reserve(2000);
    Check("reserve_id_second", canceled == "C-3002", canceled);
    table.Cancel(canceled);
    Check("cancel_removes_entry",
        table.Size() == 1 && !table.Get(canceled, 2000, false, status));
    const std::string next = table.Reserve(2000);
    Check("reserve_after_cancel_not_reused", next == "C-3003", next);

    // 3) OnStop/Clear 清空记录但保留序号，同一进程内不复用 collabId。
    table.Clear();
    Check("clear_empty", table.Size() == 0 && !table.Get(own, 2000, false, status));
    const std::string afterClear = table.Reserve(2000);
    Check("clear_preserves_seq", afterClear == "C-3004", afterClear);

    // 4) 上限 4096：持续派发超过上限时 FIFO 淘汰最早记录，内存/条目有界。
    HemingCollabTable bounded;
    std::string first;
    std::string second;
    std::string last;
    for (size_t i = 0; i < HemingCollabTable::kMaxEntries; ++i) {
        last = bounded.Reserve(static_cast<int32_t>(3000 + (i % 2)));
        if (i == 0) {
            first = last;
        } else if (i == 1) {
            second = last;
        }
    }
    Check("cap_size_at_limit", bounded.Size() == HemingCollabTable::kMaxEntries);
    const std::string overflow = bounded.Reserve(3000);
    Check("cap_size_stays_bounded", bounded.Size() == HemingCollabTable::kMaxEntries);
    Check("cap_evicts_oldest", !bounded.Get(first, 3000, true, status));
    Check("cap_keeps_second",
        bounded.Get(second, 3001, true, status) && status == "reserving", status);
    Check("cap_keeps_third",
        bounded.Get("C-3003", 3000, true, status) && status == "reserving", status);
    Check("cap_keeps_newest", bounded.Get(overflow, 3000, false, status) && status == "reserving");

    // 5) 大量“预占即取消”循环（对应灵台预占失败的失败路径）不占容量。
    HemingCollabTable churn;
    for (int i = 0; i < 5000; ++i) {
        const std::string id = churn.Reserve(2000);
        churn.Cancel(id);
    }
    Check("cancel_churn_zero_size", churn.Size() == 0);
    const std::string afterChurn = churn.Reserve(2000);
    Check("cancel_churn_id_monotonic", afterChurn == "C-8001", afterChurn);

    std::printf("[heming-collab-test] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}