/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGTAI_STATUS_POLICY_H
#define SHUYUAN_LINGTAI_STATUS_POLICY_H

#include <string>

namespace OHOS {
namespace Shuyuan {
namespace LingtaiStatus {

/**
 * 任务状态写入门禁（CR-021）。
 *
 * 背景：`LingtaiService::UpdateTaskStatus` 原来只校验“属主或特权 uid”，状态字符串
 * 直接落库（源码注释自己写着“第一版只做状态字符串回写”）。于是任何以 system(1000)
 * 运行的进程可以：
 *   ① 把别人的任务改成 `done` / `cancelled` —— 派发被终态拒绝，任务直接死在半路；
 *   ② 把 `pending_approval` 的任务改成 `approved` —— PENDING 锁失效，
 *      `BeginDispatch` 只看“不是 pending_approval 且不是终态”，立刻放行派发；
 *   ③ 写入任意字符串（例如 `hacked`）—— 所有按字符串比对的判定同时失配，
 *      下游读到什么状态完全取决于谁最后写了一次。
 *
 * 修法不是再补一个 if，而是把“能不能写”变成纯函数三问：
 *   1) 状态是否在闭集内（未知字符串一律拒绝，不再落库）；
 *   2) 调用方有没有资格写这一类状态（属主 / root / system 各有白名单）；
 *   3) 这条迁移在状态机里是否合法（终态不可复活，审批态只能被审批链出）。
 *
 * 纯函数，不碰锁、不碰 IPC；服务层只负责取当前状态与属主。
 */

/** 闭集：全仓只有这些状态字符串可以落库。 */
inline bool IsKnownTaskStatus(const std::string& status)
{
    return status == "pending" || status == "pending_approval" ||
        status == "approved" || status == "rejected" || status == "dispatched" ||
        status == "running" || status == "done" || status == "closed" ||
        status == "failed" || status == "cancelled" || status == "expired";
}

/** 终态：不可再迁移出去。`done`/`failed` 是正常收口，其余是终止分支。 */
inline bool IsTerminalTaskStatus(const std::string& status)
{
    return status == "done" || status == "closed" || status == "failed" ||
        status == "rejected" || status == "cancelled" || status == "expired";
}

enum class StatusWrite {
    ALLOW = 0,
    DENY_UNKNOWN_STATUS = 1,
    DENY_PERMISSION = 2,
    DENY_STATE = 3,
};

inline const char *ToString(StatusWrite decision)
{
    switch (decision) {
        case StatusWrite::ALLOW: return "allow";
        case StatusWrite::DENY_UNKNOWN_STATUS: return "deny_unknown_status";
        case StatusWrite::DENY_PERMISSION: return "deny_permission";
        case StatusWrite::DENY_STATE: return "deny_state";
        default: return "unknown";
    }
}

/**
 * 派发预占只能从“仍停留在 BeginDispatch 写入的 dispatched 态”回滚。
 * 已进入 pending_approval / running / 终态的任务不得由 AbortDispatch 直接回写状态：
 * 那会绕过 UpdateTaskStatus 的门禁，解锁审批锁或复活终态任务。
 */
inline bool IsAbortableDispatchStatus(const std::string& status)
{
    return status == "dispatched";
}

/** 审批链专属状态：只有 root 或 system 的审批面能写，属主不能自批。 */
inline bool IsApprovalStatus(const std::string& status)
{
    return status == "pending_approval" || status == "approved" || status == "rejected";
}

/**
 * 合法迁移表。`from == to` 视为重试，允许（幂等回写）。
 * 注意：`dispatched` 正常由 BeginDispatch 在锁内写入，不经本函数；
 * 这里保留 `approved → dispatched` 只是为了兼容旧的直写客户端。
 */
inline bool IsLegalStatusTransition(const std::string& from, const std::string& to)
{
    if (from == to) {
        return true;
    }
    if (IsTerminalTaskStatus(from)) {
        return false;
    }
    if (from == "pending") {
        return to == "running" || to == "pending_approval" || to == "done" ||
            to == "failed" || to == "cancelled" || to == "expired";
    }
    if (from == "pending_approval") {
        return to == "approved" || to == "rejected" || to == "cancelled" ||
            to == "expired" || to == "failed";
    }
    if (from == "approved") {
        // approved → pending_approval：同一任务第一张凭证消费后状态为 approved；
        // 若后续工具调用仍需审批，知止会把任务重新锁进 pending_approval。缺这条边时
        // UpdateTaskStatus 返回 -7，AuthorizeToolCall 以“task status lock update failed”
        // 拒绝整个请求，任务在首次审批后无法再发起任何需要审批的动作。
        return to == "pending_approval" || to == "pending" || to == "running" ||
            to == "dispatched" || to == "done" || to == "failed" ||
            to == "cancelled" || to == "expired";
    }
    if (from == "dispatched") {
        // dispatched → pending_approval 是 A 主线的真实路径：和鸣先派发，
        // 百工执行前请求授权，知止这时才把任务锁进审批态。
        return to == "pending_approval" || to == "running" || to == "done" ||
            to == "failed" || to == "cancelled" || to == "expired";
    }
    if (from == "running") {
        return to == "pending_approval" || to == "done" || to == "failed" ||
            to == "cancelled" || to == "expired";
    }
    // 未知的起始状态：不猜，按状态机拒绝（fail-closed）。
    return false;
}

/**
 * 写入门禁。判定顺序刻意是“权限 → 闭集 → 状态机”：
 * 非属主先拿 `-4`，不向调用方泄露“这个状态字符串是否合法”。
 *
 * 权限白名单：
 *   - root(0)：全部状态（运维兜底，仍受迁移表约束）；
 *   - 属主：除审批三态外的全部状态（不能自批）；
 *   - system(1000) 非属主：**只有审批三态**，不能写终态；
 *   - system(1000) 属主：审批三态仍放行——知止 SA 以 system 运行，若 system 提交的
 *     任务恰好属主也是 system，旧规则会把它当“属主自批”一律 -4，导致这类任务
 *     永远无法进入 pending_approval/approved，审批流程整体失效；system 本来就能
 *     写他人任务的审批三态，放行自身任务的审批态不新增权限面；
 *   - 其他非属主：一律拒绝。
 *
 * 为什么 system 非属主不再能写终态（CR-024）：CR-021 曾放开终态，因为
 * `LingzhongService::FinishTaskInternal` 用**令终自己的 uid(1000)** 通知灵台，
 * 而任务属主可能是 root 或 2000。代价是任何 system(1000) 进程都能绕过令终，
 * 直接把别人的任务标成 `done`。本轮把令终服务提升到 root 运行（cfg `uid: root`），
 * 收口通知的身份随之变成 root；于是 system 的终态豁免可以撤掉。
 * 这是一次**身份分离**而不是再加一层判断：能写终态的只剩“属主本人”和 root，
 * 而 root 本来就是审批人。若今后把令终改回 `uid: system`，A 主线收口会立刻
 * 以 `-4` 失败——这是有意留下的绊线，不是回归。
 */
inline StatusWrite EvaluateTaskStatusWrite(int32_t callerUid, int32_t ownerUid,
    const std::string& from, const std::string& to)
{
    const bool isOwner = callerUid == ownerUid;
    const bool isRoot = callerUid == 0;
    const bool isSystem = callerUid == 1000;
    if (!isOwner && !isRoot) {
        if (!isSystem || !IsApprovalStatus(to)) {
            return StatusWrite::DENY_PERMISSION;
        }
    }
    if (isOwner && !isSystem && IsApprovalStatus(to)) {
        // 普通属主与 root 属主不能自批；system 属主例外仅限审批三态（见上方权限白名单）。
        return StatusWrite::DENY_PERMISSION;
    }
    if (!IsKnownTaskStatus(to)) {
        return StatusWrite::DENY_UNKNOWN_STATUS;
    }
    if (!IsLegalStatusTransition(from, to)) {
        return StatusWrite::DENY_STATE;
    }
    return StatusWrite::ALLOW;
}

} // namespace LingtaiStatus
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGTAI_STATUS_POLICY_H