/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 令终特权写属主判定的主机侧测试（CR-010 补洞）。
 * 覆盖：灵台属主命中/跨属主、灵台 NOT_FOUND 时本地账本兜底、IPC 不可达 fail-closed、
 * 属主串解析边界。
 */
#include "lingzhong_write_policy.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::LingzhongWrite::EvaluatePrivilegedWrite;
using OHOS::Shuyuan::LingzhongWrite::OwnerQuery;
using OHOS::Shuyuan::LingzhongWrite::OwnershipDecision;
using OHOS::Shuyuan::LingzhongWrite::ParseOwnerUid;

namespace {
int g_failed = 0;
int g_failureCode = 0;
int g_total = 0;

void Check(const std::string& name, bool ok, int failureCode)
{
    ++g_total;
    if (ok) {
        std::printf("[lingzhong-write] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    if (g_failureCode == 0) {
        g_failureCode = failureCode;
    }
    std::printf("[lingzhong-write] %s=FAIL code=%d\n", name.c_str(), failureCode);
}

bool Is(OwnershipDecision actual, OwnershipDecision expected)
{
    return actual == expected;
}
} // namespace

int main()
{
    // 1. 灵台登记了属主：本人放行，跨属主必须审批。
    Check("lingtai_owner_same_allow",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::FOUND, 1000, true, 1000),
            OwnershipDecision::ALLOW), 1);
    Check("lingtai_owner_root_other_requires_approval",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::FOUND, 0, true, 0),
            OwnershipDecision::REQUIRE_APPROVAL), 2);
    Check("lingtai_owner_other_user_requires_approval",
        Is(EvaluatePrivilegedWrite(0, OwnerQuery::FOUND, 2000, true, 2000),
            OwnershipDecision::REQUIRE_APPROVAL), 3);

    // 2. 灵台 NOT_FOUND：本地无记录才是全新的纯本地任务（特权 Attach 创建）。
    Check("local_absent_new_task_allow",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::NOT_FOUND, -1, false, -1),
            OwnershipDecision::ALLOW), 4);
    Check("local_present_same_owner_allow",
        Is(EvaluatePrivilegedWrite(0, OwnerQuery::NOT_FOUND, -1, true, 0),
            OwnershipDecision::ALLOW), 5);
    Check("local_present_system_own_allow",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::NOT_FOUND, -1, true, 1000),
            OwnershipDecision::ALLOW), 6);

    // 3. 核心补洞：灵台重启后任务只留在令终 WAL，特权跨属主不得再被放行。
    Check("local_present_cross_owner_requires_approval",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::NOT_FOUND, -1, true, 0),
            OwnershipDecision::REQUIRE_APPROVAL), 7);
    Check("local_present_other_user_requires_approval",
        Is(EvaluatePrivilegedWrite(0, OwnerQuery::NOT_FOUND, -1, true, 2000),
            OwnershipDecision::REQUIRE_APPROVAL), 8);
    Check("local_present_unparsable_owner_fail_closed",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::NOT_FOUND, -1, true, -1),
            OwnershipDecision::REQUIRE_APPROVAL), 9);

    // 4. 灵台不可达/查询错误：必须 fail-closed，不能伪装成 NOT_FOUND 放行。
    Check("lingtai_lookup_error_deny",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::ERROR, -1, false, -1),
            OwnershipDecision::DENY_LOOKUP), 10);
    Check("lingtai_lookup_error_even_local_match_deny",
        Is(EvaluatePrivilegedWrite(1000, OwnerQuery::ERROR, -1, true, 1000),
            OwnershipDecision::DENY_LOOKUP), 11);

    // 5. 属主串解析边界。
    Check("parse_owner_root", ParseOwnerUid("uid:0") == 0, 12);
    Check("parse_owner_system", ParseOwnerUid("uid:1000") == 1000, 13);
    Check("parse_owner_large_uid", ParseOwnerUid("uid:2147483647") == 2147483647, 14);
    Check("parse_owner_empty_uid", ParseOwnerUid("uid:") == -1, 15);
    Check("parse_owner_negative", ParseOwnerUid("uid:-1") == -1, 16);
    Check("parse_owner_trailing_chars", ParseOwnerUid("uid:12x") == -1, 17);
    Check("parse_owner_wrong_prefix", ParseOwnerUid("user:1000") == -1, 18);
    Check("parse_owner_overflow", ParseOwnerUid("uid:2147483648") == -1, 19);
    Check("parse_owner_empty", ParseOwnerUid("") == -1, 20);

    std::printf("[lingzhong-write] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : (g_failureCode == 0 ? 1 : g_failureCode);
}