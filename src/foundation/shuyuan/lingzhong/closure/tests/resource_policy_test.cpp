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
#include <unistd.h>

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

std::string HexEncode(const std::string& input)
{
    static const char* digits = "0123456789abcdef";
    std::string out;
    out.reserve(input.size() * 2);
    for (unsigned char c : input) {
        out.push_back(digits[c >> 4]);
        out.push_back(digits[c & 0x0F]);
    }
    return out;
}

uint64_t Fnv1a(const std::string& data)
{
    uint64_t hash = 1469598103934665603ULL;
    for (unsigned char c : data) {
        hash ^= static_cast<uint64_t>(c);
        hash *= 1099511628211ULL;
    }
    return hash;
}

std::string WalLine(char op, const std::string& taskId, const std::string& resourceId,
    int64_t units, int64_t epoch)
{
    std::string payload = "SHUYR1\t";
    payload += op;
    payload += '\t';
    payload += HexEncode(taskId);
    payload += '\t';
    payload += HexEncode(resourceId);
    payload += '\t';
    payload += std::to_string(units);
    payload += '\t';
    payload += std::to_string(epoch);
    char checksum[17] = {0};
    std::snprintf(checksum, sizeof(checksum), "%016llx",
        static_cast<unsigned long long>(Fnv1a(payload)));
    return payload + "\t" + checksum + "\n";
}

bool WriteWal(const std::string& path, const std::string& content)
{
    std::remove(path.c_str());
    std::FILE* file = std::fopen(path.c_str(), "wb");
    if (file == nullptr) {
        return false;
    }
    const size_t written = std::fwrite(content.data(), 1, content.size(), file);
    const bool ok = written == content.size() && std::fclose(file) == 0;
    if (!ok) {
        std::remove(path.c_str());
    }
    return ok;
}

void TestWalReplayQuota()
{
    const std::string path = "/tmp/shuyuan-resource-replay-" +
        std::to_string(static_cast<long long>(getpid())) + ".wal";

    // 边界内 WAL 正常回放：单条正好 1,000,000 units。
    Check("replay_fixture_write",
        WriteWal(path, WalLine('A', "task-a", "cpu-core", kMaxUnitsPerLease, 100) +
            WalLine('A', "task-a", "gpu-mem", 1, 100)));
    Closure::ResourceLedger valid;
    const int32_t validRet = valid.OpenWal(path);
    Check("ledger_replay_valid_boundary", validRet == SHUYUAN_OK && valid.IsWalOpen() &&
        valid.Size() == 2 && valid.OutstandingUnits("task-a") == kMaxUnitsPerLease + 1,
        "ret=" + std::to_string(validRet));
    valid.CloseWal();

    // 单条超 1,000,000：旧版本/伪造 WAL 不得把超限租约带回内存。
    Check("replay_single_over_fixture",
        WriteWal(path, WalLine('A', "task-a", "cpu-core", kMaxUnitsPerLease + 1, 100)));
    Closure::ResourceLedger singleOver;
    const int32_t singleRet = singleOver.OpenWal(path);
    Check("ledger_replay_rejects_single_over_units", singleRet == SHUYUAN_ERR_IO &&
        !singleOver.IsWalOpen() && singleOver.Size() == 0, "ret=" + std::to_string(singleRet));

    // 同一租约多条累加超限。
    Check("replay_cumulative_over_fixture",
        WriteWal(path, WalLine('A', "task-a", "cpu-core", 600000, 100) +
            WalLine('A', "task-a", "cpu-core", 600000, 100)));
    Closure::ResourceLedger cumulativeOver;
    Check("ledger_replay_rejects_cumulative_over_units",
        cumulativeOver.OpenWal(path) == SHUYUAN_ERR_IO && cumulativeOver.Size() == 0);

    // 单任务 33 条新租约：回放必须在第 33 条拒绝。
    std::string taskOver;
    for (std::size_t i = 0; i <= kMaxLeasesPerTask; ++i) {
        taskOver += WalLine('A', "task-b", "r-" + std::to_string(i), 1, 100);
    }
    Check("replay_task_over_fixture", WriteWal(path, taskOver));
    Closure::ResourceLedger taskOverLedger;
    Check("ledger_replay_rejects_task_over_quota",
        taskOverLedger.OpenWal(path) == SHUYUAN_ERR_IO && taskOverLedger.Size() == 0);

    // 先占满 32 条，再释放一条，新租约应能回放；证明 R 的计数同步回收。
    std::string taskReuse;
    for (std::size_t i = 0; i < kMaxLeasesPerTask; ++i) {
        taskReuse += WalLine('A', "task-b", "r-" + std::to_string(i), 1, 100);
    }
    taskReuse += WalLine('R', "task-b", "r-0", 1, 100);
    taskReuse += WalLine('A', "task-b", "r-new", 1, 100);
    Check("replay_task_reuse_fixture", WriteWal(path, taskReuse));
    Closure::ResourceLedger taskReuseLedger;
    Closure::ResourceLease reusedLease;
    Check("ledger_replay_task_quota_reopens_after_release",
        taskReuseLedger.OpenWal(path) == SHUYUAN_OK && taskReuseLedger.Size() == kMaxLeasesPerTask &&
            taskReuseLedger.Get("task-b", "r-new", reusedLease) &&
            !taskReuseLedger.Get("task-b", "r-0", reusedLease));

    // 全局 4097 条拒绝。
    std::string globalOver;
    for (std::size_t i = 0; i <= kMaxLeasesGlobal; ++i) {
        globalOver += WalLine('A', "T-" + std::to_string(i), "gpu-mem", 1, 100);
    }
    Check("replay_global_over_fixture", WriteWal(path, globalOver));
    Closure::ResourceLedger globalOverLedger;
    Check("ledger_replay_rejects_global_over_quota",
        globalOverLedger.OpenWal(path) == SHUYUAN_ERR_IO && globalOverLedger.Size() == 0);

    // 全局 4096 条 + 一条 X 释放 + 一条新任务：证明 X 的全局计数同步回收。
    std::string globalReuse;
    for (std::size_t i = 0; i < kMaxLeasesGlobal; ++i) {
        globalReuse += WalLine('A', "T-" + std::to_string(i), "gpu-mem", 1, 100);
    }
    globalReuse += WalLine('X', "T-0", "", 1, 100);
    globalReuse += WalLine('A', "T-extra", "gpu-mem", 1, 100);
    Check("replay_global_reuse_fixture", WriteWal(path, globalReuse));
    Closure::ResourceLedger globalReuseLedger;
    Closure::ResourceLease globalLease;
    Check("ledger_replay_global_quota_reopens_after_release_all",
        globalReuseLedger.OpenWal(path) == SHUYUAN_OK &&
            globalReuseLedger.Size() == kMaxLeasesGlobal &&
            globalReuseLedger.Get("T-extra", "gpu-mem", globalLease));

    // X 必须精确等于该任务当前租约 units 总和，且目标任务必须存在；
    // 伪造 X(0)/错总和/未知任务/重复 X 一律拒绝回放，不能静默抹掉租约。
    Check("replay_x_units_mismatch_fixture", WriteWal(path,
        WalLine('A', "T-x", "cpu-core", 3, 100) +
        WalLine('A', "T-x", "gpu-mem", 5, 100) +
        WalLine('X', "T-x", "", 7, 100)));
    Closure::ResourceLedger xMismatchLedger;
    Check("ledger_replay_rejects_x_units_mismatch",
        xMismatchLedger.OpenWal(path) == SHUYUAN_ERR_IO && !xMismatchLedger.IsWalOpen() &&
            xMismatchLedger.Size() == 0);

    Check("replay_x_zero_fixture", WriteWal(path,
        WalLine('A', "T-x", "cpu-core", 4, 100) +
        WalLine('X', "T-x", "", 0, 100)));
    Closure::ResourceLedger xZeroLedger;
    Check("ledger_replay_rejects_x_zero_units",
        xZeroLedger.OpenWal(path) == SHUYUAN_ERR_IO && !xZeroLedger.IsWalOpen() &&
            xZeroLedger.Size() == 0);

    Check("replay_x_unknown_task_fixture", WriteWal(path, WalLine('X', "T-missing", "", 1, 100)));
    Closure::ResourceLedger xUnknownLedger;
    Check("ledger_replay_rejects_x_unknown_task",
        xUnknownLedger.OpenWal(path) == SHUYUAN_ERR_IO && !xUnknownLedger.IsWalOpen() &&
            xUnknownLedger.Size() == 0);

    Check("replay_x_twice_fixture", WriteWal(path,
        WalLine('A', "T-x", "cpu-core", 4, 100) +
        WalLine('X', "T-x", "", 4, 100) +
        WalLine('X', "T-x", "", 4, 100)));
    Closure::ResourceLedger xTwiceLedger;
    Check("ledger_replay_rejects_duplicate_x",
        xTwiceLedger.OpenWal(path) == SHUYUAN_ERR_IO && !xTwiceLedger.IsWalOpen() &&
            xTwiceLedger.Size() == 0);

    Check("replay_x_exact_sum_fixture", WriteWal(path,
        WalLine('A', "T-x", "cpu-core", 3, 100) +
        WalLine('A', "T-x", "gpu-mem", 5, 100) +
        WalLine('X', "T-x", "", 8, 100) +
        WalLine('A', "T-y", "mem", 2, 100)));
    Closure::ResourceLedger xExactLedger;
    Closure::ResourceLease xExactLease;
    Check("ledger_replay_accepts_x_exact_sum",
        xExactLedger.OpenWal(path) == SHUYUAN_OK && xExactLedger.IsWalOpen() &&
            xExactLedger.Size() == 1 && xExactLedger.OutstandingUnits("T-x") == 0 &&
            xExactLedger.OutstandingUnits("T-y") == 2 &&
            xExactLedger.Get("T-y", "mem", xExactLease));

    std::remove(path.c_str());
}

} // namespace

int main()
{
    TestPurePolicy();
    TestLedgerEnforcement();
    TestWalReplayQuota();
    std::printf("[resource-policy] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}