/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P0 任务闭环状态机主机测试。不依赖 OpenHarmony。
 */
#include "shuyuan_task_closure.h"
#include "shuyuan_resource_ledger.h"

#include <cstdio>
#include <cstring>
#include <ctime>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

using namespace OHOS::Shuyuan;
using namespace OHOS::Shuyuan::Closure;

namespace {

int g_total = 0;
int g_failed = 0;

void Expect(bool condition, const std::string& name, const std::string& detail = "")
{
    ++g_total;
    if (condition) {
        std::printf("[closure-test] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    std::printf("[closure-test] %s=FAIL", name.c_str());
    if (!detail.empty()) {
        std::printf(" (%s)", detail.c_str());
    }
    std::printf("\n");
}

TaskEvidence SuccessEvidence()
{
    TaskEvidence evidence;
    evidence.resultDigest = "sha256:result-ok";
    evidence.auditSeq = 1;
    return evidence;
}

TaskEvidence FailureEvidence()
{
    TaskEvidence evidence;
    evidence.errorCode = "E_TIMEOUT";
    evidence.auditSeq = 2;
    return evidence;
}

TaskEvidence CancelEvidence()
{
    TaskEvidence evidence;
    evidence.resourceReceipt = "lease:released";
    evidence.auditSeq = 3;
    return evidence;
}

TaskEvidence UnknownEvidence()
{
    TaskEvidence evidence;
    evidence.reconcileDeadlineEpoch = static_cast<int64_t>(std::time(nullptr)) + 60;
    return evidence;
}

int32_t Move(TaskLedger& ledger, const std::string& taskId, TaskState to,
    const TaskEvidence& evidence, TaskRecord& out)
{
    TaskRecord current;
    if (ledger.Get(taskId, current) != SHUYUAN_OK) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    return ledger.Transition(taskId, current.version, to, evidence, "test", out);
}

void TestStateNamesAndTerminal()
{
    Expect(std::string(ToString(TaskState::CREATED)) == "CREATED", "name_created");
    Expect(std::string(ToString(TaskState::UNKNOWN)) == "UNKNOWN", "name_unknown");
    Expect(!IsTerminal(TaskState::UNKNOWN), "unknown_not_terminal");
    Expect(IsTerminal(TaskState::SUCCEEDED), "succeeded_terminal");
    Expect(IsTerminal(TaskState::DEAD_LETTERED), "dead_letter_terminal");
    Expect(!IsTerminal(TaskState::EXECUTING), "executing_not_terminal");
}

void TestTransitionTable()
{
    Expect(IsTransitionAllowed(TaskState::CREATED, TaskState::ADMITTED), "created_to_admitted");
    Expect(!IsTransitionAllowed(TaskState::CREATED, TaskState::SUCCEEDED),
        "created_to_succeeded_rejected");
    Expect(!IsTransitionAllowed(TaskState::EXECUTING, TaskState::SUCCEEDED),
        "executing_to_succeeded_rejected");
    Expect(IsTransitionAllowed(TaskState::EXECUTING, TaskState::VERIFYING),
        "executing_to_verifying");
    Expect(IsTransitionAllowed(TaskState::VERIFYING, TaskState::SUCCEEDED),
        "verifying_to_succeeded");
    Expect(IsTransitionAllowed(TaskState::UNKNOWN, TaskState::FAILED), "unknown_to_failed");
    Expect(IsTransitionAllowed(TaskState::UNKNOWN, TaskState::EXECUTING),
        "unknown_to_executing_retry");
    Expect(!IsTransitionAllowed(TaskState::SUCCEEDED, TaskState::FAILED),
        "terminal_to_failed_rejected");
}

void TestCreateAndVersion()
{
    TaskLedger ledger;
    TaskRecord record;
    Expect(ledger.Create("T-1", "uid:1000", record) == SHUYUAN_OK, "create_ok");
    Expect(record.state == TaskState::CREATED, "create_state_created");
    Expect(record.version == 1, "create_version_1");

    TaskRecord duplicate;
    Expect(ledger.Create("T-1", "uid:1000", duplicate) == SHUYUAN_OK, "create_idempotent");
    Expect(duplicate.version == 1, "create_no_version_bump");
    Expect(ledger.Size() == 1, "create_single_record");

    TaskRecord otherOwner;
    Expect(ledger.Create("T-1", "uid:2000", otherOwner) == SHUYUAN_ERR_CONFLICT,
        "create_owner_conflict");

    TaskRecord empty;
    Expect(ledger.Create("", "uid:1000", empty) == SHUYUAN_ERR_INVALID_PARAM,
        "create_empty_rejected");
}

void TestInvalidTransitionAndVersion()
{
    TaskLedger ledger;
    TaskRecord record;
    ledger.Create("T-2", "uid:1000", record);

    TaskRecord out;
    Expect(ledger.Transition("T-2", record.version, TaskState::SUCCEEDED, SuccessEvidence(),
        "skip", out) == SHUYUAN_ERR_STATE_INVALID, "invalid_skip_rejected");

    Expect(ledger.Transition("T-2", 99, TaskState::ADMITTED, TaskEvidence(), "wrong version",
        out) == SHUYUAN_ERR_CONFLICT, "wrong_version_conflict");

    TaskRecord missing;
    Expect(ledger.Transition("T-missing", 1, TaskState::ADMITTED, TaskEvidence(), "missing",
        missing) == SHUYUAN_ERR_NOT_FOUND, "missing_task_not_found");
}

void TestHappyPath()
{
    TaskLedger ledger;
    TaskRecord record;
    ledger.Create("T-3", "uid:1000", record);

    Expect(Move(ledger, "T-3", TaskState::ADMITTED, TaskEvidence(), record) == SHUYUAN_OK,
        "happy_admitted");
    Expect(Move(ledger, "T-3", TaskState::PLANNING, TaskEvidence(), record) == SHUYUAN_OK,
        "happy_planning");
    Expect(Move(ledger, "T-3", TaskState::AWAITING_APPROVAL, TaskEvidence(), record) == SHUYUAN_OK,
        "happy_awaiting_approval");
    Expect(Move(ledger, "T-3", TaskState::EXECUTING, TaskEvidence(), record) == SHUYUAN_OK,
        "happy_executing");
    Expect(Move(ledger, "T-3", TaskState::VERIFYING, TaskEvidence(), record) == SHUYUAN_OK,
        "happy_verifying");
    Expect(Move(ledger, "T-3", TaskState::SUCCEEDED, SuccessEvidence(), record) == SHUYUAN_OK,
        "happy_succeeded");
    Expect(record.state == TaskState::SUCCEEDED, "happy_final_state");
    Expect(record.version == 7, "happy_version_7");
    Expect(record.evidence.resultDigest == "sha256:result-ok", "happy_result_evidence");
}

void TestTerminalIdempotency()
{
    TaskLedger ledger;
    TaskRecord record;
    ledger.Create("T-4", "uid:1000", record);
    Move(ledger, "T-4", TaskState::ADMITTED, TaskEvidence(), record);
    Move(ledger, "T-4", TaskState::PLANNING, TaskEvidence(), record);
    Move(ledger, "T-4", TaskState::EXECUTING, TaskEvidence(), record);
    Move(ledger, "T-4", TaskState::VERIFYING, TaskEvidence(), record);
    Move(ledger, "T-4", TaskState::SUCCEEDED, SuccessEvidence(), record);

    TaskRecord duplicate;
    Expect(ledger.Transition("T-4", 999, TaskState::SUCCEEDED, SuccessEvidence(),
        "duplicate", duplicate) == SHUYUAN_OK, "terminal_duplicate_ok");
    Expect(duplicate.version == 6, "terminal_duplicate_no_bump");

    TaskRecord different;
    Expect(ledger.Transition("T-4", 7, TaskState::SUCCEEDED, FailureEvidence(),
        "different evidence", different) == SHUYUAN_ERR_CONFLICT,
        "terminal_different_evidence_conflict");

    TaskRecord overwrite;
    Expect(ledger.Transition("T-4", 7, TaskState::FAILED, FailureEvidence(),
        "overwrite", overwrite) == SHUYUAN_ERR_CONFLICT, "terminal_overwrite_conflict");
}

void TestUnknownAndCancelEvidence()
{
    TaskLedger ledger;
    TaskRecord record;
    ledger.Create("T-5", "uid:1000", record);
    Move(ledger, "T-5", TaskState::ADMITTED, TaskEvidence(), record);

    TaskRecord out;
    TaskEvidence pastDeadline;
    pastDeadline.reconcileDeadlineEpoch = static_cast<int64_t>(std::time(nullptr)) - 1;
    Expect(ledger.Transition("T-5", record.version, TaskState::UNKNOWN, pastDeadline,
        "past deadline", out) == SHUYUAN_ERR_INVALID_PARAM, "unknown_rejects_past_deadline");

    Expect(ledger.Transition("T-5", record.version, TaskState::UNKNOWN, TaskEvidence(),
        "no deadline", out) == SHUYUAN_ERR_INVALID_PARAM, "unknown_requires_deadline");

    Expect(ledger.Transition("T-5", record.version, TaskState::UNKNOWN, UnknownEvidence(),
        "lost contact", out) == SHUYUAN_OK, "unknown_with_deadline");
    Expect(out.state == TaskState::UNKNOWN, "unknown_state");

    Expect(ledger.Transition("T-5", out.version, TaskState::FAILED, FailureEvidence(),
        "reconciled failure", record) == SHUYUAN_OK, "unknown_to_failed");
    Expect(record.state == TaskState::FAILED, "unknown_reconciled_failed");

    TaskLedger cancelLedger;
    TaskRecord cancel;
    cancelLedger.Create("T-6", "uid:1000", cancel);
    Move(cancelLedger, "T-6", TaskState::ADMITTED, TaskEvidence(), cancel);
    Expect(cancelLedger.Transition("T-6", cancel.version, TaskState::CANCELLED, TaskEvidence(),
        "cancel without receipt", out) == SHUYUAN_ERR_INVALID_PARAM,
        "cancel_requires_receipt");
    Expect(cancelLedger.Transition("T-6", cancel.version, TaskState::CANCELLED, CancelEvidence(),
        "cancel with receipt", out) == SHUYUAN_OK, "cancel_with_receipt");
}

void TestGetAndReset()
{
    TaskLedger ledger;
    TaskRecord record;
    ledger.Create("T-7", "uid:1000", record);
    TaskRecord found;
    Expect(ledger.Get("T-7", found) == SHUYUAN_OK && found.taskId == "T-7", "get_ok");

    TaskRecord missing;
    Expect(ledger.Get("T-missing", missing) == SHUYUAN_ERR_NOT_FOUND, "get_missing");
    Expect(ledger.Get("", missing) == SHUYUAN_ERR_INVALID_PARAM, "get_empty_rejected");

    ledger.Reset();
    Expect(ledger.Size() == 0, "reset_size_zero");
    Expect(ledger.Get("T-7", found) == SHUYUAN_ERR_NOT_FOUND, "reset_get_missing");
}

void TestAttachAndLegacyFinish()
{
    TaskLedger ledger;
    TaskRecord record;
    Expect(ledger.Attach("T-8", "uid:1000", record) == SHUYUAN_OK, "attach_ok");
    Expect(record.state == TaskState::ADMITTED, "attach_state_admitted");
    Expect(record.version == 2, "attach_version_2");

    TaskRecord duplicate;
    Expect(ledger.Attach("T-8", "uid:1000", duplicate) == SHUYUAN_OK, "attach_idempotent");
    Expect(duplicate.version == 2, "attach_no_version_bump");

    // 服务侧已做属主校验；Attach 只做幂等挂接，不在这里重复做属主冲突。
    TaskRecord otherOwner;
    Expect(ledger.Attach("T-8", "uid:2000", otherOwner) == SHUYUAN_OK,
        "attach_owner_checked_by_service");

    Expect(ledger.CompleteLegacy("T-8", "demo result", record) == SHUYUAN_OK,
        "legacy_finish_ok");
    Expect(record.state == TaskState::SUCCEEDED, "legacy_finish_succeeded");
    Expect(record.version == 6, "legacy_finish_version_6");
    Expect(record.evidence.hasResult && record.evidence.resultSummary == "demo result",
        "legacy_finish_result_summary");

    TaskRecord duplicateFinish;
    Expect(ledger.CompleteLegacy("T-8", "demo result", duplicateFinish) == SHUYUAN_OK,
        "legacy_finish_idempotent");
    Expect(duplicateFinish.version == 6, "legacy_finish_no_bump");

    TaskRecord differentResult;
    Expect(ledger.CompleteLegacy("T-8", "different result", differentResult) ==
        SHUYUAN_ERR_CONFLICT, "legacy_finish_different_result_conflict");

    TaskLedger pendingLedger;
    TaskRecord pending;
    pendingLedger.Attach("T-9", "uid:1000", pending);
    Expect(Move(pendingLedger, "T-9", TaskState::PLANNING, TaskEvidence(), pending) == SHUYUAN_OK,
        "pending_planning");
    Expect(Move(pendingLedger, "T-9", TaskState::AWAITING_APPROVAL, TaskEvidence(), pending) ==
        SHUYUAN_OK, "pending_awaiting_approval");
    Expect(pendingLedger.CompleteLegacy("T-9", "should not finish", pending) ==
        SHUYUAN_ERR_STATE_INVALID, "legacy_finish_pending_rejected");

    TaskLedger executingLedger;
    TaskRecord executing;
    executingLedger.Attach("T-10", "uid:1000", executing);
    Move(executingLedger, "T-10", TaskState::PLANNING, TaskEvidence(), executing);
    Move(executingLedger, "T-10", TaskState::EXECUTING, TaskEvidence(), executing);
    Expect(executingLedger.CompleteLegacy("T-10", "finish from executing", executing) ==
        SHUYUAN_OK, "legacy_finish_from_executing");
    Expect(executing.state == TaskState::SUCCEEDED && executing.version == 6,
        "legacy_finish_from_executing_state");
}

void TestTtlAndReconcile()
{
    TaskLedger ledger;
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    TaskRecord record;
    Expect(ledger.Create("T-TTL", "uid:1000", record, now + 1) == SHUYUAN_OK, "ttl_create_ok");
    Expect(record.deadlineEpoch == now + 1, "ttl_deadline_recorded");

    std::vector<TaskRecord> expired;
    Expect(ledger.ExpireOverdue(now, expired) == 0, "ttl_not_yet_expired");
    Expect(ledger.ExpireOverdue(now + 2, expired) == 1, "ttl_expired_count");
    Expect(expired.size() == 1 && expired[0].state == TaskState::EXPIRED, "ttl_expired_state");
    Expect(expired[0].evidence.errorCode == "TTL_EXPIRED", "ttl_expired_error_code");
    Expect(ledger.ExpireOverdue(now + 3, expired) == 0, "ttl_terminal_not_reexpired");

    TaskRecord deadlineRecord;
    ledger.Create("T-TTL2", "uid:1000", deadlineRecord);
    const uint64_t beforeDeadlineVersion = deadlineRecord.version;
    Expect(ledger.SetDeadline("T-TTL2", now + 5, deadlineRecord) == SHUYUAN_OK,
        "set_deadline_ok");
    Expect(deadlineRecord.version == beforeDeadlineVersion + 1, "set_deadline_bumps_version");
    TaskRecord stale;
    Expect(ledger.Transition("T-TTL2", beforeDeadlineVersion, TaskState::ADMITTED,
        TaskEvidence(), "stale", stale) == SHUYUAN_ERR_CONFLICT, "set_deadline_invalidates_cas");

    TaskLedger unknownLedger;
    TaskRecord unknown;
    unknownLedger.Create("T-UNKNOWN", "uid:1000", unknown);
    Move(unknownLedger, "T-UNKNOWN", TaskState::ADMITTED, TaskEvidence(), unknown);
    TaskEvidence lost;
    lost.reconcileDeadlineEpoch = now + 1;
    Expect(unknownLedger.Transition("T-UNKNOWN", unknown.version, TaskState::UNKNOWN, lost,
        "lost", unknown) == SHUYUAN_OK, "unknown_for_reconcile");
    std::vector<TaskRecord> reconciled;
    Expect(unknownLedger.ReconcileUnknown(now, reconciled) == 0, "reconcile_not_yet");
    Expect(unknownLedger.ReconcileUnknown(now + 2, reconciled) == 1, "reconcile_timeout_count");
    Expect(reconciled[0].state == TaskState::FAILED, "reconcile_timeout_state");
    Expect(reconciled[0].evidence.errorCode == "RECONCILE_TIMEOUT",
        "reconcile_timeout_error_code");

    TaskLedger deadLedger;
    TaskRecord dead;
    deadLedger.Create("T-DEAD", "uid:1000", dead);
    Move(deadLedger, "T-DEAD", TaskState::ADMITTED, TaskEvidence(), dead);
    Move(deadLedger, "T-DEAD", TaskState::PLANNING, TaskEvidence(), dead);
    Move(deadLedger, "T-DEAD", TaskState::EXECUTING, TaskEvidence(), dead);
    TaskEvidence deadEvidence;
    deadEvidence.errorCode = "DELIVERY_EXHAUSTED";
    Expect(Move(deadLedger, "T-DEAD", TaskState::DEAD_LETTERED, deadEvidence, dead) ==
        SHUYUAN_OK, "dead_letter_transition");
    std::vector<TaskRecord> deadLetters;
    Expect(deadLedger.ListDeadLetters(deadLetters) == 1, "dead_letter_list_count");
    Expect(deadLetters[0].taskId == "T-DEAD", "dead_letter_list_task");
}

void TestWalPersistence()
{
    const std::string path = "/tmp/shuyuan_closure_wal_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    {
        TaskLedger ledger(path);
        Expect(ledger.IsWalOpen(), "wal_open");
        TaskRecord record;
        Expect(ledger.Create("T-WAL", "uid:1000", record) == SHUYUAN_OK, "wal_create");
        Expect(Move(ledger, "T-WAL", TaskState::ADMITTED, TaskEvidence(), record) == SHUYUAN_OK,
            "wal_admitted");
        Expect(Move(ledger, "T-WAL", TaskState::PLANNING, TaskEvidence(), record) == SHUYUAN_OK,
            "wal_planning");
        ledger.CloseWal();
        Expect(!ledger.IsWalOpen(), "wal_closed");
    }

    {
        TaskLedger ledger(path);
        Expect(ledger.IsWalOpen(), "wal_reopen");
        TaskRecord record;
        Expect(ledger.Get("T-WAL", record) == SHUYUAN_OK, "wal_replay_get");
        Expect(record.state == TaskState::PLANNING && record.version == 3,
            "wal_replay_state_version");
        Expect(record.owner == "uid:1000", "wal_replay_owner");

        Expect(Move(ledger, "T-WAL", TaskState::EXECUTING, TaskEvidence(), record) == SHUYUAN_OK,
            "wal_executing");
        Expect(Move(ledger, "T-WAL", TaskState::VERIFYING, TaskEvidence(), record) == SHUYUAN_OK,
            "wal_verifying");
        Expect(Move(ledger, "T-WAL", TaskState::SUCCEEDED, SuccessEvidence(), record) ==
            SHUYUAN_OK, "wal_succeeded");
    }

    {
        TaskLedger ledger(path);
        TaskRecord record;
        Expect(ledger.Get("T-WAL", record) == SHUYUAN_OK, "wal_final_replay");
        Expect(record.state == TaskState::SUCCEEDED && record.version == 6,
            "wal_final_state_version");
        Expect(record.evidence.resultDigest == "sha256:result-ok", "wal_final_evidence");
    }
    unlink(path.c_str());
}

void TestResourceLedger()
{
    ResourceLedger ledger;
    ResourceLease lease;
    Expect(ledger.Acquire("T-R", "gpu-mem", 4, lease, 100) == SHUYUAN_OK, "resource_acquire_ok");
    Expect(lease.units == 4 && lease.acquiredAtEpoch == 100, "resource_acquire_units");
    Expect(ledger.Acquire("T-R", "gpu-mem", 2, lease, 101) == SHUYUAN_OK,
        "resource_accumulate_ok");
    Expect(lease.units == 6, "resource_accumulate_units");
    Expect(ledger.OutstandingUnits("T-R") == 6, "resource_outstanding_units");
    Expect(ledger.Size() == 1, "resource_size_one");

    std::string receipt;
    Expect(ledger.Release("T-R", "gpu-mem", 7, receipt, 102) == SHUYUAN_ERR_CONFLICT,
        "resource_over_release_conflict");
    Expect(ledger.Release("T-R", "gpu-mem", 2, receipt, 102) == SHUYUAN_OK,
        "resource_release_partial");
    Expect(!receipt.empty(), "resource_release_receipt");
    Expect(ledger.OutstandingUnits("T-R") == 4, "resource_after_partial");
    Expect(ledger.Release("T-R", "gpu-mem", 4, receipt, 103) == SHUYUAN_OK,
        "resource_release_all_units");
    Expect(ledger.OutstandingUnits("T-R") == 0 && ledger.Size() == 0, "resource_zero_after_release");
    Expect(ledger.Release("T-R", "gpu-mem", 1, receipt, 104) == SHUYUAN_ERR_NOT_FOUND,
        "resource_release_missing");

    Expect(ledger.Acquire("T-R2", "cpu-core", 8, lease, 100) == SHUYUAN_OK, "resource_two_acquire");
    Expect(ledger.Acquire("T-R2", "gpu-mem", 4, lease, 100) == SHUYUAN_OK, "resource_two_acquire_gpu");
    const int64_t released = ledger.ReleaseAll("T-R2", receipt, 105);
    Expect(released == 12, "resource_release_all_total");
    Expect(receipt == "released-all:T-R2:12@105", "resource_release_all_receipt");
    Expect(ledger.Size() == 0, "resource_release_all_clears");

    Expect(ledger.Acquire("", "gpu-mem", 1, lease) == SHUYUAN_ERR_INVALID_PARAM,
        "resource_empty_task_rejected");
    Expect(ledger.Acquire("T-R", "", 1, lease) == SHUYUAN_ERR_INVALID_PARAM,
        "resource_empty_resource_rejected");
    Expect(ledger.Acquire("T-R", "gpu-mem", 0, lease) == SHUYUAN_ERR_INVALID_PARAM,
        "resource_zero_units_rejected");
}

void TestResourceWal()
{
    const std::string path = "/tmp/shuyuan_resource_wal_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen(), "resource_wal_open");
        ResourceLease lease;
        Expect(ledger.Acquire("T-RW", "gpu-mem", 4, lease, 100) == SHUYUAN_OK,
            "resource_wal_acquire");
        Expect(lease.acquiredAtEpoch == 100, "resource_wal_acquired_at");
        Expect(ledger.Acquire("T-RW", "gpu-mem", 2, lease, 101) == SHUYUAN_OK,
            "resource_wal_accumulate");
        Expect(lease.units == 6 && lease.acquiredAtEpoch == 100,
            "resource_wal_accumulate_units");
        std::string receipt;
        Expect(ledger.Release("T-RW", "gpu-mem", 1, receipt, 102) == SHUYUAN_OK,
            "resource_wal_partial_release");
        Expect(ledger.Acquire("T-RW2", "cpu-core", 8, lease, 103) == SHUYUAN_OK,
            "resource_wal_second_task");
        std::vector<std::string> taskIds;
        Expect(ledger.ListTaskIds(taskIds) == 2 && taskIds[0] == "T-RW" &&
            taskIds[1] == "T-RW2", "resource_wal_list_task_ids");
        ledger.CloseWal();
        Expect(!ledger.IsWalOpen(), "resource_wal_closed");
    }

    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen(), "resource_wal_reopen");
        ResourceLease lease;
        Expect(ledger.Get("T-RW", "gpu-mem", lease), "resource_wal_replay_get");
        Expect(lease.units == 5 && lease.acquiredAtEpoch == 100,
            "resource_wal_replay_units");
        Expect(ledger.Get("T-RW2", "cpu-core", lease) && lease.units == 8,
            "resource_wal_replay_second_task");
        std::string receipt;
        Expect(ledger.ReleaseAll("T-RW2", receipt, 104) == 8,
            "resource_wal_release_all");
        Expect(receipt == "released-all:T-RW2:8@104", "resource_wal_release_receipt");
        Expect(ledger.OutstandingUnits("T-RW2") == 0, "resource_wal_release_clears");
    }

    {
        ResourceLedger ledger(path);
        Expect(ledger.OutstandingUnits("T-RW") == 5, "resource_wal_final_units");
        Expect(ledger.Size() == 1, "resource_wal_final_size");
        Expect(ledger.OutstandingUnits("T-RW2") == 0, "resource_wal_final_released");
        ledger.Reset();
        Expect(ledger.Size() == 0, "resource_wal_reset_memory");
    }

    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen(), "resource_wal_reopen_after_reset");
        Expect(ledger.Size() == 0, "resource_wal_reset_truncated");
    }

    // 模拟掉电留下的半行：重放应忽略并截断，后续追加不能接在半行后面。
    std::FILE* tail = std::fopen(path.c_str(), "a");
    if (tail != nullptr) {
        std::fputs("SHUYR1\tA\t54542d5441494c\t", tail);
        std::fclose(tail);
    }
    {
        ResourceLedger ledger(path);
        ResourceLease lease;
        Expect(ledger.IsWalOpen() &&
            ledger.Acquire("T-TAIL", "cpu-core", 3, lease, 300) == SHUYUAN_OK,
            "resource_wal_partial_tail_append");
    }
    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen() && ledger.OutstandingUnits("T-TAIL") == 3,
            "resource_wal_partial_tail_recovered");
    }

    const std::string corrupt = path + ".bad";
    std::FILE* fp = std::fopen(corrupt.c_str(), "w");
    if (fp != nullptr) {
        std::fputs("not-a-resource-wal\n", fp);
        std::fclose(fp);
    }
    ResourceLedger bad;
    Expect(bad.OpenWal(corrupt) == SHUYUAN_ERR_IO, "resource_wal_corrupt_rejected");
    unlink(corrupt.c_str());
    unlink(path.c_str());
}

void TestResourceWalCompact()
{
    const std::string path = "/tmp/shuyuan_resource_compact_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    struct stat before {};
    struct stat after {};
    {
        ResourceLedger ledger(path);
        ResourceLease lease;
        Expect(ledger.Acquire("T-C1", "gpu-mem", 4, lease, 100) == SHUYUAN_OK,
            "resource_compact_acquire_gpu");
        Expect(ledger.Acquire("T-C1", "cpu-core", 2, lease, 101) == SHUYUAN_OK,
            "resource_compact_acquire_cpu");
        Expect(ledger.Acquire("T-C2", "gpu-mem", 3, lease, 102) == SHUYUAN_OK,
            "resource_compact_acquire_second");
        std::string receipt;
        Expect(ledger.Release("T-C1", "gpu-mem", 1, receipt, 103) == SHUYUAN_OK,
            "resource_compact_partial_release");
        Expect(stat(path.c_str(), &before) == 0 && before.st_size > 0,
            "resource_compact_wal_exists");
        Expect(ledger.Compact() == SHUYUAN_OK, "resource_compact_ok");
        Expect(stat(path.c_str(), &after) == 0 && after.st_size < before.st_size,
            "resource_compact_shrinks");
        Expect(ledger.OutstandingUnits("T-C1") == 5, "resource_compact_units_c1");
        Expect(ledger.OutstandingUnits("T-C2") == 3, "resource_compact_units_c2");

        std::FILE* fp = std::fopen(path.c_str(), "r");
        int lines = 0;
        bool allAcquire = true;
        if (fp != nullptr) {
            char buffer[512];
            while (std::fgets(buffer, sizeof(buffer), fp) != nullptr) {
                ++lines;
                if (buffer[0] != 'S' || buffer[6] != '\t' || buffer[7] != 'A') {
                    allAcquire = false;
                }
            }
            std::fclose(fp);
        }
        Expect(fp != nullptr && lines == 3 && allAcquire, "resource_compact_only_live_leases");
        ledger.CloseWal();
    }
    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen() && ledger.OutstandingUnits("T-C1") == 5,
            "resource_compact_reopen_c1");
        Expect(ledger.OutstandingUnits("T-C2") == 3, "resource_compact_reopen_c2");
        std::string receipt;
        Expect(ledger.ReleaseAll("T-C1", receipt, 200) == 5, "resource_compact_release_c1");
        Expect(ledger.ReleaseAll("T-C2", receipt, 201) == 3, "resource_compact_release_c2");
        Expect(ledger.Compact() == SHUYUAN_OK, "resource_compact_empty_ok");
        Expect(stat(path.c_str(), &after) == 0 && after.st_size == 0,
            "resource_compact_empty_file");
    }
    {
        ResourceLedger ledger(path);
        Expect(ledger.IsWalOpen() && ledger.Size() == 0, "resource_compact_empty_reopen");
    }
    unlink(path.c_str());
}

void TestTaskWalCompact()
{
    const std::string path = "/tmp/shuyuan_task_compact_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    struct stat before {};
    struct stat after {};
    {
        TaskLedger ledger(path);
        TaskRecord out;
        Expect(ledger.Create("T-CA", "owner-a", out, 100) == SHUYUAN_OK,
            "task_compact_create_a");
        Expect(out.state == TaskState::CREATED && out.version == 1,
            "task_compact_created_state");
        Expect(ledger.Create("T-CB", "owner-b", out, 200) == SHUYUAN_OK,
            "task_compact_create_b");
        TaskEvidence none;
        Expect(ledger.Transition("T-CB", 1, TaskState::ADMITTED, none, "", out) == SHUYUAN_OK,
            "task_compact_admit");
        Expect(ledger.Transition("T-CB", 2, TaskState::PLANNING, none, "", out) == SHUYUAN_OK,
            "task_compact_plan");
        Expect(ledger.Transition("T-CB", 3, TaskState::EXECUTING, none, "", out) == SHUYUAN_OK,
            "task_compact_execute");
        Expect(ledger.Size() == 2, "task_compact_size");
        Expect(stat(path.c_str(), &before) == 0 && before.st_size > 0,
            "task_compact_wal_exists");
        Expect(ledger.Compact() == SHUYUAN_OK, "task_compact_ok");
        Expect(stat(path.c_str(), &after) == 0 && after.st_size < before.st_size,
            "task_compact_shrinks");

        std::FILE* fp = std::fopen(path.c_str(), "r");
        int lines = 0;
        bool allTaskRecords = true;
        if (fp != nullptr) {
            char buffer[1024];
            while (std::fgets(buffer, sizeof(buffer), fp) != nullptr) {
                ++lines;
                if (std::strncmp(buffer, "SHUY1\t", 6) != 0) {
                    allTaskRecords = false;
                }
            }
            std::fclose(fp);
        }
        Expect(fp != nullptr && lines == 2 && allTaskRecords,
            "task_compact_only_current_records");
        ledger.CloseWal();
    }
    {
        TaskLedger ledger(path);
        Expect(ledger.IsWalOpen() && ledger.Size() == 2, "task_compact_reopen_size");
        TaskRecord out;
        Expect(ledger.Get("T-CA", out) == SHUYUAN_OK &&
            out.state == TaskState::CREATED && out.version == 1,
            "task_compact_reopen_a");
        Expect(ledger.Get("T-CB", out) == SHUYUAN_OK &&
            out.state == TaskState::EXECUTING && out.version == 4,
            "task_compact_reopen_b");
        ledger.Reset();
        Expect(ledger.Compact() == SHUYUAN_OK, "task_compact_empty_ok");
        Expect(stat(path.c_str(), &after) == 0 && after.st_size == 0,
            "task_compact_empty_file");
    }
    {
        TaskLedger ledger(path);
        Expect(ledger.IsWalOpen() && ledger.Size() == 0, "task_compact_empty_reopen");
    }
    unlink(path.c_str());
}

void TestTaskWalRejectsMalformedRecords()
{
    const std::string path = "/tmp/shuyuan_closure_malformed_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    TaskLedger seed(path);
    TaskRecord created;
    Expect(seed.Create("T-GOOD", "uid:1000", created) == SHUYUAN_OK, "wal_malformed_seed_create");
    seed.CloseWal();
    char lineBuf[2048] = {0};
    std::FILE* fp = std::fopen(path.c_str(), "rb");
    Expect(fp != nullptr && std::fgets(lineBuf, sizeof(lineBuf), fp) != nullptr,
        "wal_malformed_seed_line");
    if (fp != nullptr) {
        std::fclose(fp);
    }
    std::string line(lineBuf);
    while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) {
        line.pop_back();
    }
    std::vector<std::string> fields;
    size_t start = 0;
    while (true) {
        const size_t tab = line.find('\t', start);
        if (tab == std::string::npos) {
            fields.push_back(line.substr(start));
            break;
        }
        fields.push_back(line.substr(start, tab - start));
        start = tab + 1;
    }
    Expect(fields.size() == 16, "wal_malformed_seed_fields", std::to_string(fields.size()));
    if (fields.size() != 16) {
        unlink(path.c_str());
        return;
    }
    fields.resize(15);
    auto seal = [](std::vector<std::string> payload) -> std::string {
        std::string joined;
        for (size_t i = 0; i < payload.size(); ++i) {
            if (i != 0) {
                joined += '\t';
            }
            joined += payload[i];
        }
        uint64_t hash = 1469598103934665603ULL;
        for (unsigned char c : joined) {
            hash ^= static_cast<uint64_t>(c);
            hash *= 1099511628211ULL;
        }
        char checksum[32] = {0};
        std::snprintf(checksum, sizeof(checksum), "%016llx",
            static_cast<unsigned long long>(hash));
        return joined + "\t" + checksum + "\n";
    };
    auto writeRaw = [&path](const std::string& content) {
        std::FILE* out = std::fopen(path.c_str(), "wb");
        if (out != nullptr) {
            std::fwrite(content.data(), 1, content.size(), out);
            std::fclose(out);
        }
    };
    auto expectRejected = [&path](const std::string& content, const std::string& name) {
        std::FILE* out = std::fopen(path.c_str(), "wb");
        if (out != nullptr) {
            std::fwrite(content.data(), 1, content.size(), out);
            std::fclose(out);
        }
        TaskLedger bad(path);
        Expect(!bad.IsWalOpen(), name);
    };

    std::vector<std::string> badBool = fields;
    badBool[9] = "yes";
    expectRejected(seal(badBool), "wal_malformed_has_result_rejected");

    std::vector<std::string> emptyBool = fields;
    emptyBool[9] = "";
    expectRejected(seal(emptyBool), "wal_malformed_empty_has_result_rejected");

    std::vector<std::string> emptyTask = fields;
    emptyTask[1] = "";
    expectRejected(seal(emptyTask), "wal_malformed_empty_task_id_rejected");

    const std::string validLine = seal(fields);
    expectRejected(validLine + validLine, "wal_malformed_duplicate_version_rejected");

    std::vector<std::string> illegalJump = fields;
    illegalJump[3] = "4";
    illegalJump[4] = "2";
    expectRejected(validLine + seal(illegalJump), "wal_malformed_illegal_transition_rejected");

    std::vector<std::string> admitted = fields;
    admitted[3] = "1";
    admitted[4] = "2";
    writeRaw(validLine + seal(admitted));
    {
        TaskLedger good(path);
        TaskRecord loaded;
        Expect(good.IsWalOpen() && good.Get("T-GOOD", loaded) == SHUYUAN_OK &&
            loaded.state == TaskState::ADMITTED && loaded.version == 2,
            "wal_malformed_valid_chain_replayed");
    }
    unlink(path.c_str());
}

void TestTaskWalPartialTailAndReopenState()
{
    const std::string path = "/tmp/shuyuan_task_tail_" + std::to_string(getpid()) + ".wal";
    unlink(path.c_str());
    {
        TaskLedger seed(path);
        TaskRecord out;
        Expect(seed.Create("T-TAIL-0", "uid:1000", out) == SHUYUAN_OK,
            "task_wal_tail_seed");
    }
    std::FILE* tail = std::fopen(path.c_str(), "a");
    if (tail != nullptr) {
        std::fputs("SHUY1\tA\t54542d5441494c", tail);
        std::fclose(tail);
    }
    {
        TaskLedger ledger(path);
        TaskRecord out;
        Expect(ledger.IsWalOpen() && ledger.Size() == 1 &&
            ledger.Get("T-TAIL-0", out) == SHUYUAN_OK,
            "task_wal_partial_tail_reopen");
        TaskRecord appended;
        Expect(ledger.Create("T-TAIL-1", "uid:1000", appended) == SHUYUAN_OK,
            "task_wal_partial_tail_append");
    }
    {
        TaskLedger ledger(path);
        TaskRecord out;
        Expect(ledger.IsWalOpen() && ledger.Size() == 2 &&
            ledger.Get("T-TAIL-0", out) == SHUYUAN_OK &&
            ledger.Get("T-TAIL-1", out) == SHUYUAN_OK,
            "task_wal_partial_tail_recovered");
        Expect(ledger.OpenWal("") == SHUYUAN_OK && !ledger.IsWalOpen() &&
            ledger.Size() == 0 && ledger.WalPath().empty(),
            "task_wal_open_empty_clears_previous");
    }
    {
        TaskLedger memoryOnly;
        TaskRecord mem;
        Expect(memoryOnly.Create("T-MEM", "uid:1000", mem) == SHUYUAN_OK &&
            memoryOnly.Size() == 1,
            "task_wal_memory_mode_create");
        Expect(memoryOnly.OpenWal("/dev/null/not-a-dir/shuyuan.wal") == SHUYUAN_ERR_IO &&
            !memoryOnly.IsWalOpen() && memoryOnly.Size() == 0 && memoryOnly.WalPath().empty(),
            "task_wal_failed_open_clears_previous");
    }
    unlink(path.c_str());

    ResourceLedger resources;
    ResourceLease lease;
    Expect(resources.Acquire("T-R", "gpu-mem", 2, lease, 100) == SHUYUAN_OK,
        "resource_open_empty_seed");
    Expect(resources.OpenWal("") == SHUYUAN_OK && !resources.IsWalOpen() &&
        resources.Size() == 0 && resources.WalPath().empty(),
        "resource_open_empty_clears_previous");
    Expect(resources.Acquire("T-R2", "gpu-mem", 1, lease, 100) == SHUYUAN_OK &&
        resources.Size() == 1,
        "resource_open_empty_reuse_memory");
    Expect(resources.OpenWal("/dev/null/not-a-dir/resource.wal") == SHUYUAN_ERR_IO &&
        !resources.IsWalOpen() && resources.Size() == 0 && resources.WalPath().empty(),
        "resource_failed_open_clears_previous");
}

} // namespace

int main()
{
    TestStateNamesAndTerminal();
    TestTransitionTable();
    TestCreateAndVersion();
    TestInvalidTransitionAndVersion();
    TestHappyPath();
    TestTerminalIdempotency();
    TestUnknownAndCancelEvidence();
    TestGetAndReset();
    TestAttachAndLegacyFinish();
    TestTtlAndReconcile();
    TestWalPersistence();
    TestResourceLedger();
    TestResourceWal();
    TestResourceWalCompact();
    TestTaskWalCompact();
    TestTaskWalRejectsMalformedRecords();
    TestTaskWalPartialTailAndReopenState();

    std::printf("[closure-test] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}
