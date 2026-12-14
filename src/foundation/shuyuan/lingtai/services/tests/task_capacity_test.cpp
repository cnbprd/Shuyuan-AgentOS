/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 灵台任务表准入策略的主机侧测试（CR-018）。
 * 纯函数，不依赖 IPC / SA 框架，穷举四态与两个上界的边界。
 */
#include "lingtai_task_capacity.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::LingtaiCapacity::EvaluateTaskAdmission;
using OHOS::Shuyuan::LingtaiCapacity::TaskAdmission;
using OHOS::Shuyuan::LingtaiCapacity::TaskCapacityLimits;
using OHOS::Shuyuan::LingtaiCapacity::ToString;

namespace {
int g_failed = 0;
int g_failureCode = 0;
int g_total = 0;

void Check(const std::string& name, bool ok, int failureCode)
{
    ++g_total;
    if (ok) {
        std::printf("[lingtai-capacity] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    if (g_failureCode == 0) {
        g_failureCode = failureCode;
    }
    std::printf("[lingtai-capacity] %s=FAIL code=%d\n", name.c_str(), failureCode);
}

bool Is(TaskAdmission actual, TaskAdmission expected)
{
    return actual == expected;
}
} // namespace

int main()
{
    const TaskCapacityLimits limits; // 默认 4096 / 64

    // 1. 空表直接准入。
    Check("empty_table_admits",
        Is(EvaluateTaskAdmission(0, 0, false, false, limits), TaskAdmission::ADMIT), 1);

    // 2. 属主与全局都有余量。
    Check("below_limits_admits",
        Is(EvaluateTaskAdmission(100, 63, false, false, limits), TaskAdmission::ADMIT), 2);

    // 3. 属主配额已满但名下有终态历史：回收自己的，再准入。
    Check("owner_quota_recycles_own_terminal",
        Is(EvaluateTaskAdmission(100, 64, true, true, limits),
            TaskAdmission::EVICT_OWN_THEN_ADMIT), 3);

    // 4. 属主配额已满且名下全是活任务：拒绝，且不能借全局余量绕过。
    Check("owner_quota_hard_reject",
        Is(EvaluateTaskAdmission(100, 64, false, false, limits),
            TaskAdmission::REJECT_OWNER_QUOTA), 4);
    Check("owner_quota_beats_global_eviction",
        Is(EvaluateTaskAdmission(4096, 64, false, true, limits),
            TaskAdmission::REJECT_OWNER_QUOTA), 5);

    // 5. 全局满、属主未满：有全局终态就回收最旧一条，否则拒绝。
    Check("global_full_recycles_terminal",
        Is(EvaluateTaskAdmission(4096, 1, false, true, limits),
            TaskAdmission::EVICT_ANY_THEN_ADMIT), 6);
    Check("global_full_hard_reject",
        Is(EvaluateTaskAdmission(4096, 1, false, false, limits),
            TaskAdmission::REJECT_TABLE_FULL), 7);
    Check("global_over_limit_hard_reject",
        Is(EvaluateTaskAdmission(5000, 1, false, false, limits),
            TaskAdmission::REJECT_TABLE_FULL), 8);

    // 6. 自定义上界必须真的生效（避免“常量写死、配置无效”）。
    TaskCapacityLimits tight;
    tight.maxTotal = 10;
    tight.maxPerOwner = 2;
    Check("custom_limits_total",
        Is(EvaluateTaskAdmission(10, 1, false, false, tight),
            TaskAdmission::REJECT_TABLE_FULL), 9);
    Check("custom_limits_owner",
        Is(EvaluateTaskAdmission(3, 2, false, false, tight),
            TaskAdmission::REJECT_OWNER_QUOTA), 10);
    Check("custom_limits_admit",
        Is(EvaluateTaskAdmission(9, 1, false, false, tight), TaskAdmission::ADMIT), 11);

    // 7. 边界值：刚满与差一个。
    Check("boundary_total_minus_one",
        Is(EvaluateTaskAdmission(4095, 0, false, false, limits), TaskAdmission::ADMIT), 12);
    Check("boundary_owner_minus_one",
        Is(EvaluateTaskAdmission(0, 63, false, false, limits), TaskAdmission::ADMIT), 13);

    // 8. ToString 覆盖全部枚举，便于日志与证据核对。
    const char *names[] = {
        ToString(TaskAdmission::ADMIT),
        ToString(TaskAdmission::EVICT_OWN_THEN_ADMIT),
        ToString(TaskAdmission::EVICT_ANY_THEN_ADMIT),
        ToString(TaskAdmission::REJECT_OWNER_QUOTA),
        ToString(TaskAdmission::REJECT_TABLE_FULL),
    };
    bool allNamed = true;
    for (const char *name : names) {
        allNamed = allNamed && name != nullptr && std::string(name) != "unknown";
    }
    Check("admission_names_complete", allNamed, 14);

    std::printf("[lingtai-capacity] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : g_failureCode;
}