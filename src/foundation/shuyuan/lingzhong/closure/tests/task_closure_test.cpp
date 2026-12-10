/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P0 任务闭环状态机主机测试。不依赖 OpenHarmony。
 */
#include "shuyuan_task_closure.h"

#include <cstdio>
#include <ctime>
#include <string>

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

    std::printf("[closure-test] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}
