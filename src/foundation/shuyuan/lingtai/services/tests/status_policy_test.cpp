/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 灵台任务状态写入门禁的主机侧测试（CR-021）。
 * 纯函数：闭集、权限白名单、迁移表三问的顺序与边界。
 */
#include "lingtai_status_policy.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::LingtaiStatus::EvaluateTaskStatusWrite;
using OHOS::Shuyuan::LingtaiStatus::IsAbortableDispatchStatus;
using OHOS::Shuyuan::LingtaiStatus::IsKnownTaskStatus;
using OHOS::Shuyuan::LingtaiStatus::IsLegalStatusTransition;
using OHOS::Shuyuan::LingtaiStatus::IsTerminalTaskStatus;
using OHOS::Shuyuan::LingtaiStatus::StatusWrite;
using OHOS::Shuyuan::LingtaiStatus::ToString;

namespace {
int g_failed = 0;
int g_failureCode = 0;
int g_total = 0;

void Check(const std::string& name, bool ok, int failureCode)
{
    ++g_total;
    if (ok) {
        std::printf("[lingtai-status] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    if (g_failureCode == 0) {
        g_failureCode = failureCode;
    }
    std::printf("[lingtai-status] %s=FAIL code=%d\n", name.c_str(), failureCode);
}

bool Is(StatusWrite actual, StatusWrite expected)
{
    return actual == expected;
}

constexpr int32_t kRoot = 0;
constexpr int32_t kSystem = 1000;
constexpr int32_t kOwner = 2000;
constexpr int32_t kStranger = 2001;
} // namespace

int main()
{
    // 1. 闭集：已知状态为真，任意字符串与其变体为假。
    Check("known_statuses_accepted",
        IsKnownTaskStatus("pending") && IsKnownTaskStatus("pending_approval") &&
        IsKnownTaskStatus("approved") && IsKnownTaskStatus("rejected") &&
        IsKnownTaskStatus("dispatched") && IsKnownTaskStatus("running") &&
        IsKnownTaskStatus("done") && IsKnownTaskStatus("closed") &&
        IsKnownTaskStatus("failed") && IsKnownTaskStatus("cancelled") &&
        IsKnownTaskStatus("expired"), 1);
    Check("unknown_status_rejected",
        !IsKnownTaskStatus("hacked") && !IsKnownTaskStatus("DONE") &&
        !IsKnownTaskStatus("done ") && !IsKnownTaskStatus("") &&
        !IsKnownTaskStatus("running;rm -rf"), 2);

    // 2. 终态集合：done/closed/failed/rejected/cancelled/expired。
    Check("terminal_set",
        IsTerminalTaskStatus("done") && IsTerminalTaskStatus("closed") &&
        IsTerminalTaskStatus("failed") && IsTerminalTaskStatus("rejected") &&
        IsTerminalTaskStatus("cancelled") && IsTerminalTaskStatus("expired") &&
        !IsTerminalTaskStatus("pending") && !IsTerminalTaskStatus("dispatched"), 3);

    // 3. 属主：可以推进自己的任务，但不能自批。
    Check("owner_pending_to_running",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "pending", "running"), StatusWrite::ALLOW), 4);
    Check("owner_pending_to_done",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "pending", "done"), StatusWrite::ALLOW), 5);
    Check("owner_cannot_write_pending_approval",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "pending", "pending_approval"),
            StatusWrite::DENY_PERMISSION), 6);
    Check("owner_cannot_self_approve",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "pending_approval", "approved"),
            StatusWrite::DENY_PERMISSION), 7);
    Check("owner_idempotent_write",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "running", "running"), StatusWrite::ALLOW), 8);
    Check("owner_unknown_status_rejected",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "pending", "hacked"),
            StatusWrite::DENY_UNKNOWN_STATUS), 9);
    Check("owner_terminal_not_revivable",
        Is(EvaluateTaskStatusWrite(kOwner, kOwner, "done", "running"), StatusWrite::DENY_STATE), 10);

    // 4. system 非属主：只许审批三态（知止的回写路径），不许碰执行态。
    Check("system_can_require_approval",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "pending", "pending_approval"),
            StatusWrite::ALLOW), 11);
    Check("system_can_approve",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "pending_approval", "approved"),
            StatusWrite::ALLOW), 12);
    Check("system_can_reject",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "pending_approval", "rejected"),
            StatusWrite::ALLOW), 13);
    // CR-024：system 非属主不再能写终态。收口通知的身份已改为 root（令终 cfg uid: root），
    // 因此这里两条真实路径都必须被权限层拒掉，而不是靠状态机碰巧拦住。
    Check("system_cannot_close_other_done",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "approved", "done"),
            StatusWrite::DENY_PERMISSION) &&
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "running", "done"),
            StatusWrite::DENY_PERMISSION), 14);
    Check("system_cannot_mark_other_dispatched",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "approved", "dispatched"),
            StatusWrite::DENY_PERMISSION), 15);
    Check("system_cannot_rewind_to_pending",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "approved", "pending"),
            StatusWrite::DENY_PERMISSION), 16);
    Check("system_cannot_mark_running",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "approved", "running"),
            StatusWrite::DENY_PERMISSION), 17);
    Check("system_unknown_status_denied_by_permission",
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "pending", "hacked"),
            StatusWrite::DENY_PERMISSION), 18);
    // 真机路径：知止 SA 以 system(1000) 运行，经 SubmitIntent 留下的任务属主也是 1000。
    // 旧规则把它当“属主自批”一律 -4，导致 system 属主的任务永远进不了审批态。
    Check("system_owner_can_require_approval",
        Is(EvaluateTaskStatusWrite(kSystem, kSystem, "pending", "pending_approval"),
            StatusWrite::ALLOW), 32);
    Check("system_owner_can_approve",
        Is(EvaluateTaskStatusWrite(kSystem, kSystem, "pending_approval", "approved"),
            StatusWrite::ALLOW), 33);
    Check("system_owner_can_reject",
        Is(EvaluateTaskStatusWrite(kSystem, kSystem, "pending_approval", "rejected"),
            StatusWrite::ALLOW), 34);
    Check("system_owner_can_advance_own_task",
        Is(EvaluateTaskStatusWrite(kSystem, kSystem, "pending", "running"),
            StatusWrite::ALLOW), 35);

    // 5. 陌生非特权调用方：任何写都拒，且不泄露状态字符串是否合法。
    Check("stranger_denied",
        Is(EvaluateTaskStatusWrite(kStranger, kOwner, "pending", "running"),
            StatusWrite::DENY_PERMISSION), 19);
    Check("stranger_unknown_denied_by_permission",
        Is(EvaluateTaskStatusWrite(kStranger, kOwner, "pending", "hacked"),
            StatusWrite::DENY_PERMISSION), 20);

    // 6. root：权限全开，但仍受闭集与状态机约束。
    Check("root_can_force_done",
        Is(EvaluateTaskStatusWrite(kRoot, kOwner, "running", "done"), StatusWrite::ALLOW), 20);
    Check("root_can_approve",
        Is(EvaluateTaskStatusWrite(kRoot, kOwner, "pending_approval", "approved"),
            StatusWrite::ALLOW), 21);
    Check("root_bound_by_unknown_set",
        Is(EvaluateTaskStatusWrite(kRoot, kOwner, "pending", "hacked"),
            StatusWrite::DENY_UNKNOWN_STATUS), 22);
    Check("root_bound_by_state_machine",
        Is(EvaluateTaskStatusWrite(kRoot, kOwner, "done", "running"),
            StatusWrite::DENY_STATE), 23);
    // root 是运维兜底不是审批面：root 属主的任务直写 approved 仍须拒绝，
    // 避免与 guard 的 status_self_approve_denied 语义分叉。
    Check("root_owner_cannot_self_approve",
        Is(EvaluateTaskStatusWrite(kRoot, kRoot, "pending_approval", "approved"),
            StatusWrite::DENY_PERMISSION), 36);

    // 7. 迁移表的关键边：审批中不可直接执行、可复位、终态不可复活。
    Check("pending_approval_cannot_run",
        !IsLegalStatusTransition("pending_approval", "running"), 24);
    Check("approved_can_reset_to_pending",
        IsLegalStatusTransition("approved", "pending"), 25);
    Check("running_cannot_go_dispatched",
        !IsLegalStatusTransition("running", "dispatched"), 26);
    Check("rejected_is_terminal",
        !IsLegalStatusTransition("rejected", "pending"), 27);
    Check("done_cannot_reopen",
        !IsLegalStatusTransition("done", "pending"), 28);
    // A 主线的真实路径：先派发，执行前请求授权，此时才进审批态。
    Check("dispatched_can_enter_approval",
        IsLegalStatusTransition("dispatched", "pending_approval") &&
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "dispatched", "pending_approval"),
            StatusWrite::ALLOW), 29);
    Check("running_can_enter_approval",
        IsLegalStatusTransition("running", "pending_approval"), 30);
    // approved 是“上一张凭证已消费、待执行”态；同一任务再次发起需审批的动作时，
    // 知止要把状态重新锁回 pending_approval，否则第二次审批永远以 -7 失败。
    Check("approved_can_reenter_approval",
        IsLegalStatusTransition("approved", "pending_approval") &&
        Is(EvaluateTaskStatusWrite(kSystem, kOwner, "approved", "pending_approval"),
            StatusWrite::ALLOW), 37);

    // 8. AbortDispatch 只允许回滚仍处于预占态 dispatched 的任务：
    //    终态不得复活，pending_approval 不得被顺手解锁，running/approved 也不得回退。
    Check("abort_dispatch_only_dispatched",
        IsAbortableDispatchStatus("dispatched") &&
        !IsAbortableDispatchStatus("pending_approval") &&
        !IsAbortableDispatchStatus("approved") &&
        !IsAbortableDispatchStatus("running") &&
        !IsAbortableDispatchStatus("done") &&
        !IsAbortableDispatchStatus("failed") &&
        !IsAbortableDispatchStatus("cancelled") &&
        !IsAbortableDispatchStatus("expired"), 31);

    // 9. 枚举名完备，便于日志与设备断言对齐。
    Check("decision_names",
        std::string(ToString(StatusWrite::ALLOW)) == "allow" &&
        std::string(ToString(StatusWrite::DENY_UNKNOWN_STATUS)) == "deny_unknown_status" &&
        std::string(ToString(StatusWrite::DENY_PERMISSION)) == "deny_permission" &&
        std::string(ToString(StatusWrite::DENY_STATE)) == "deny_state", 29);

    std::printf("[lingtai-status] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : g_failureCode;
}