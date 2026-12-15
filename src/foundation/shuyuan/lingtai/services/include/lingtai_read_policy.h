/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 灵台任务读侧权限（CR-023）。
 *
 * 背景：写侧从 CR-010/CR-021 起已有属主与状态机门禁，读侧却一直是裸的——
 * `GetTaskOwner` / `GetTaskStatus` 只判“任务是否存在”，任何 uid 都能把任意
 * taskId 的属主与状态读走。灵台的任务 ID 由 `T-<时间戳>-<pid>-<序号>` 拼成，
 * 可枚举；读侧开放等于把“谁在跑什么、跑到哪一步”整体交出去，也是跨属主
 * 攻击的侦察面。令终的 `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState`
 * 早已按属主拒绝（guard 的 43/44/45 三条断言），灵台这两个接口与它不一致。
 *
 * 本头只做判决，不碰服务状态：主机可穷举，设备探针只断言返回码。
 * 特权口径与 `shuyuan_common.h` 的 `IsPrivilegedUid`（0 / 1000）保持一致；
 * 这里不直接 include 它，是为了让主机测试只依赖本目录，不必带整棵接口树。
 */
#ifndef SHUYUAN_LINGTAI_READ_POLICY_H
#define SHUYUAN_LINGTAI_READ_POLICY_H

#include <cstdint>

namespace OHOS {
namespace Shuyuan {
namespace LingtaiRead {

constexpr int32_t kUidRoot = 0;
constexpr int32_t kUidSystem = 1000;

enum class ReadDecision {
    ALLOW = 0,
    DENY_PERMISSION = 1,
    DENY_NOT_FOUND = 2,
};

inline bool IsReadPrivilegedUid(int32_t uid)
{
    return uid == kUidRoot || uid == kUidSystem;
}

/**
 * 读一条任务元数据（属主 / 状态）的判决。
 *
 * - 任务不存在时，特权身份拿到 `DENY_NOT_FOUND`，其余身份拿到 `DENY_PERMISSION`：
 *   否则 `-2 / -4` 的差异本身就是存在性探针，读侧门禁只挡住了一半。
 * - 属主本人永远可读自己的任务（不需要特权）。
 * - root 与 system 可读全部：知止的任务属主查询、令终的属主校验、和鸣的派发
 *   判定都以 SA 身份（1000）发起，若在这里拒绝，整条 A 主线会直接断。
 */
inline ReadDecision EvaluateTaskRead(int32_t callerUid, bool found, int32_t ownerUid)
{
    if (!found) {
        return IsReadPrivilegedUid(callerUid) ? ReadDecision::DENY_NOT_FOUND :
            ReadDecision::DENY_PERMISSION;
    }
    if (callerUid == ownerUid || IsReadPrivilegedUid(callerUid)) {
        return ReadDecision::ALLOW;
    }
    return ReadDecision::DENY_PERMISSION;
}

inline const char* ToString(ReadDecision decision)
{
    switch (decision) {
        case ReadDecision::ALLOW: return "allow";
        case ReadDecision::DENY_PERMISSION: return "deny_permission";
        case ReadDecision::DENY_NOT_FOUND: return "deny_not_found";
        default: return "unknown";
    }
}

} // namespace LingtaiRead
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGTAI_READ_POLICY_H