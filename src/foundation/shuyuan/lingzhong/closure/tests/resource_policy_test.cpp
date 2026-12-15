/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * CR-026：资源租约的单位数、条数与溢出上界。
 * 纯函数 + 账本两层都测：纯函数证边界，账本证“失败不留下空节点”。
 */
#include "shuyuan_resource_policy.h"
#include "shuyuan_resource_ledger.h"

#include <cstdint>
#include <cstdio>
#include <limits>
#include <string>

using namespace OHOS::Shuyuan;
using namespace OHOS::Shuyuan::LingzhongResource;

namespace {
int g_total = 0;
int g_failed = 0;

void Check(const char* name, bool ok, const std::string& detail = "")
{
    ++g_total;
    if (!ok) {
        ++g_failed;
    }
    std::printf("[resource-policy] %s=%s%s%s\n", name, ok ? "ok" : "FAIL",
        detail.empty() ? "" : " ", detail.c_str());
}

void TestPurePolicy()
{
    Check("units_zero_denied", ErrorCode(EvaluateAcquire(0, 0, 0, 0, false)) ==
        SHUYUAN_ERR_INVALID_PARAM);
    Check("units_negative_denied", ErrorCode(EvaluateAcquire(-1, 0, 0, 0, false)) ==
        SHUYUAN_ERR_INVALID_PARAM);
    Check("units_one_allowed", EvaluateAcquire(1, 0, 0, 0, false) ==
        AcquireDecision::ALLOW);
    Check("units_at_cap_allowed", EvaluateAcquire(kMaxUnitsPerLease, 0, 0, 0, false) ==
        AcquireDecision::ALLOW);
    Check("units_over_cap_denied", EvaluateAcquire(kMaxUnitsPerLease + 1, 0, 0, 0, false) ==
        AcquireDecision::DENY_UNITS_TOO_LARGE);
    Check("units_over_cap_maps_invalid", ErrorCode(
        EvaluateAcquire(kMaxUnitsPerLease + 1, 0, 0, 0, false)) == SHUYUAN_ERR_INVALID_PARAM);

    Check("task_quota_below_allowed", EvaluateAcquire(1, 0, kMaxLeasesPerTask - 1, 0, false) ==
        AcquireDecision::ALLOW);
    Check("task_quota_at_denied", EvaluateAcquire(1, 0, kMaxLeasesPerTask, 0, false) ==
        AcquireDecision::DENY_TASK_LEASE_QUOTA);
    Check("task_quota_existing_key_allowed", EvaluateAcquire(1, 1, kMaxLeasesPerTask, 0, true) ==
        AcquireDecision::ALLOW);

    Check("global_quota_below_allowed", EvaluateAcquire(1, 0, 0, kMaxLeasesGlobal - 1, false) ==
        AcquireDecision::ALLOW);
    Check("global_quota_at_denied", EvaluateAcquire(1, 0, 0, kMaxLeasesGlobal, false) ==
        AcquireDecision::DENY_GLOBAL_LEASE_QUOTA);
    Check("global_quota_existing_key_allowed",
        EvaluateAcquire(1, 1, 0, kMaxLeasesGlobal, true) == AcquireDecision::ALLOW);

    const int64_t max = std::numeric_limits<int64_t>::max();
    Check("overflow_two_denied", EvaluateAcquire(2, max - 1, 0, 0, true) ==
        AcquireDecision::DENY_OVERFLOW);
    Check("lease_total_at_cap_allowed",
        EvaluateAcquire(1, kMaxUnitsPerLease - 1, 0, 0, true) == AcquireDecision::ALLOW);
    Check("lease_total_over_cap_denied",
        EvaluateAcquire(2, kMaxUnitsPerLease - 1, 0, 0, true) ==
            AcquireDecision::DENY_LEASE_UNITS_LIMIT);
    Check("lease_total_limit_maps_conflict",
        ErrorCode(EvaluateAcquire(1, kMaxUnitsPerLease, 0, 0, true)) == SHUYUAN_ERR_CONFLICT);
    Check("overflow_maps_conflict", ErrorCode(EvaluateAcquire(2, max - 1, 0, 0, true)) ==
        SHUYUAN_ERR_CONFLICT);

    Check("to_string_names", std::string(ToString(AcquireDecision::DENY_TASK_LEASE_QUOTA)) ==
        "deny_task_lease_quota" && std::string(ToString(AcquireDecision::DENY_GLOBAL_LEASE_QUOTA)) ==
        "deny_global_lease_quota" && std::string(ToString(AcquireDecision::DENY_OVERFLOW)) ==
        "deny_overflow");
}

void TestLedgerEnforcement()
{
    Closure::ResourceLedger ledger;
    Closure::ResourceLease lease;

    // 超限申请必须**不留下**空租约节点；否则它既涨内存又占配额。
    Check("ledger_oversize_denied",
        ledger.Acquire("task-a", "cpu-core", kMaxUnitsPerLease + 1, lease) ==
            SHUYUAN_ERR_INVALID_PARAM);
    Check("ledger_oversize_no_phantom", ledger.Size() == 0);
    Check("ledger_invalid_units_no_phantom",
        ledger.Acquire("task-a", "cpu-core", 0, lease) == SHUYUAN_ERR_INVALID_PARAM &&
            ledger.Size() == 0);

    // 单任务 32 条：第 33 个新 resourceId 拒绝。
    int32_t lastRet = SHUYUAN_OK;
    for (std::size_t i = 0; i < kMaxLeasesPerTask; ++i) {
        lastRet = ledger.Acquire("task-b", "r-" + std::to_string(i), 1, lease);
        if (lastRet != SHUYUAN_OK) {
            break;
        }
    }
    Check("ledger_task_quota_allows_32", lastRet == SHUYUAN_OK && ledger.Size() == kMaxLeasesPerTask);
    Check("ledger_task_quota_denies_33",
        ledger.Acquire("task-b", "r-32", 1, lease) == SHUYUAN_ERR_CONFLICT &&
            ledger.Size() == kMaxLeasesPerTask);

    // 已有键继续追加不占新条目，但单条租约总量受 1,000,000 上界。
    Check("ledger_existing_key_grows",
        ledger.Acquire("task-b", "r-0", kMaxUnitsPerLease - 1, lease) == SHUYUAN_OK &&
            lease.units == kMaxUnitsPerLease && ledger.Size() == kMaxLeasesPerTask);
    Check("ledger_existing_key_total_limit_denied",
        ledger.Acquire("task-b", "r-0", 1, lease) == SHUYUAN_ERR_CONFLICT &&
            ledger.Size() == kMaxLeasesPerTask);
    Check("ledger_existing_key_over_units_denied",
        ledger.Acquire("task-b", "r-0", kMaxUnitsPerLease + 1, lease) ==
            SHUYUAN_ERR_INVALID_PARAM);

    // 全局 4096 条：每任务 1 条，第 4097 条拒绝。
    Closure::ResourceLedger global;
    int32_t globalRet = SHUYUAN_OK;
    for (std::size_t i = 0; i < kMaxLeasesGlobal; ++i) {
        globalRet = global.Acquire("T-" + std::to_string(i), "gpu-mem", 1, lease);
        if (globalRet != SHUYUAN_OK) {
            break;
        }
    }
    Check("ledger_global_quota_fills_4096", globalRet == SHUYUAN_OK &&
        global.Size() == kMaxLeasesGlobal);
    Check("ledger_global_quota_denies_4097",
        global.Acquire("T-overflow", "gpu-mem", 1, lease) == SHUYUAN_ERR_CONFLICT &&
            global.Size() == kMaxLeasesGlobal);

    std::string receipt;
    Check("ledger_release_one", global.Release("T-0", "gpu-mem", 1, receipt) == SHUYUAN_OK);
    Check("ledger_global_quota_reopens",
        global.Acquire("T-reuse", "gpu-mem", 1, lease) == SHUYUAN_OK &&
            global.Size() == kMaxLeasesGlobal);
}

} // namespace

int main()
{
    TestPurePolicy();
    TestLedgerEnforcement();
    std::printf("[resource-policy] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}