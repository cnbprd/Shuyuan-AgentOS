/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 灵台任务读侧门禁的主机侧测试（CR-023）。
 * 纯函数：属主 / root / system 三种可读身份，以及“不存在”对非特权不退化成 -2。
 */
#include "lingtai_read_policy.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::LingtaiRead::EvaluateTaskRead;
using OHOS::Shuyuan::LingtaiRead::ReadDecision;
using OHOS::Shuyuan::LingtaiRead::ToString;

namespace {
int g_failed = 0;
int g_failureCode = 0;
int g_total = 0;

void Check(const std::string& name, bool ok, int failureCode)
{
    ++g_total;
    if (ok) {
        std::printf("[lingtai-read] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    if (g_failureCode == 0) {
        g_failureCode = failureCode;
    }
    std::printf("[lingtai-read] %s=FAIL code=%d\n", name.c_str(), failureCode);
}

bool Is(ReadDecision actual, ReadDecision expected)
{
    return actual == expected;
}

void TestOwnerAndPrivileged()
{
    // 属主本人：不需要特权也能读自己的两条元数据。
    Check("owner_self_allowed", Is(EvaluateTaskRead(2000, true, 2000), ReadDecision::ALLOW), 1);
    Check("owner_root_task_allowed", Is(EvaluateTaskRead(0, true, 0), ReadDecision::ALLOW), 2);

    // root / system：知止、令终、和鸣都以 1000 发起属主查询，断了整条 A 主线就没了。
    Check("root_reads_any", Is(EvaluateTaskRead(0, true, 2000), ReadDecision::ALLOW), 3);
    Check("system_reads_any", Is(EvaluateTaskRead(1000, true, 2000), ReadDecision::ALLOW), 4);
    Check("system_reads_root_task", Is(EvaluateTaskRead(1000, true, 0), ReadDecision::ALLOW), 5);
}

void TestStranger()
{
    // 非属主、非特权：拒绝。任务 ID 是可枚举的（T-<ts>-<pid>-<seq>），
    // 读侧开放等于把“谁在跑什么”整体交出去。
    Check("stranger_denied", Is(EvaluateTaskRead(2000, true, 1000), ReadDecision::DENY_PERMISSION), 6);
    Check("stranger_denied_root_owner",
        Is(EvaluateTaskRead(2000, true, 0), ReadDecision::DENY_PERMISSION), 7);
    Check("stranger_denied_1001",
        Is(EvaluateTaskRead(2001, true, 2000), ReadDecision::DENY_PERMISSION), 8);
    Check("stranger_denied_negative_uid",
        Is(EvaluateTaskRead(-1, true, 2000), ReadDecision::DENY_PERMISSION), 9);
}

void TestMissingTaskNoOracle()
{
    // 关键：不存在对非特权也返回“拒绝权限”，不让 -2/-4 的差异变成存在性探针。
    Check("missing_stranger_is_permission",
        Is(EvaluateTaskRead(2000, false, -1), ReadDecision::DENY_PERMISSION), 10);
    Check("missing_root_is_not_found",
        Is(EvaluateTaskRead(0, false, -1), ReadDecision::DENY_NOT_FOUND), 11);
    Check("missing_system_is_not_found",
        Is(EvaluateTaskRead(1000, false, -1), ReadDecision::DENY_NOT_FOUND), 12);
    Check("missing_stranger_negative_uid",
        Is(EvaluateTaskRead(-1, false, -1), ReadDecision::DENY_PERMISSION), 13);
}

void TestEnumNames()
{
    Check("name_allow", std::string(ToString(ReadDecision::ALLOW)) == "allow", 14);
    Check("name_deny_permission",
        std::string(ToString(ReadDecision::DENY_PERMISSION)) == "deny_permission", 15);
    Check("name_deny_not_found",
        std::string(ToString(ReadDecision::DENY_NOT_FOUND)) == "deny_not_found", 16);
    Check("name_unknown",
        std::string(ToString(static_cast<ReadDecision>(99))) == "unknown", 17);
}

} // namespace

int main()
{
    TestOwnerAndPrivileged();
    TestStranger();
    TestMissingTaskNoOracle();
    TestEnumNames();

    std::printf("[lingtai-read] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : (g_failureCode == 0 ? 1 : g_failureCode);
}