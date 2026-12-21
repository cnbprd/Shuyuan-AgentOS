/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_INPUT_POLICY_H
#define SHUYUAN_LINGZHONG_INPUT_POLICY_H

#include <cstddef>
#include <string>

namespace OHOS {
namespace Shuyuan {
namespace LingzhongInput {

/**
 * 令终的入参上界（CR-025）。
 *
 * 背景：`FinishTask` 把调用方给的 `resultSummary` 原样写进 `TaskRecord.evidence`
 * 和 WAL；`AcquireResource` / `ReleaseResource` 把 `resourceId` 当成租约表的键；
 * `taskId` 会进 HiLog 与 WAL 字段。CR-024 把令终提升到 root 后，这些字符串
 * 就是高权限进程直接接受的输入——不设上界，任何应用都能用一条超长 result
 * 撑大常驻内存与 append-only WAL，重启回放还要再吃一遍。
 *
 * 上界取的是“业务上够用、攻击面可控”的值，不是随便拍的：
 *   - 任务 ID 128 B：灵台生成格式约 40 B，留三倍余量；
 *   - resultSummary 64 KiB：与和鸣 `HEMING_MAX_PLAN_STEPS_BYTES` 同量级；
 *   - errorCode / resourceReceipt 64 KiB：与 resultSummary 同口径，TransitionTask
 *     会把它们同样写进 TaskRecord.evidence 与 WAL，不能成为未设上界的旁路；
 *   - resourceId 64 B：资源名是 `cpu-core` 这类短标识，不需要更长。
 *
 * 纯函数，不碰锁、不碰 IPC；服务层只负责把判决翻译成 `-3`。
 */

inline constexpr std::size_t kMaxTaskIdBytes = 128;
inline constexpr std::size_t kMaxResultSummaryBytes = 64 * 1024;
inline constexpr std::size_t kMaxEvidenceFieldBytes = 64 * 1024;
inline constexpr std::size_t kMaxResourceIdBytes = 64;

enum class InputDecision {
    ALLOW,
    DENY_EMPTY,
    DENY_TOO_LONG,
};

/** 任务 ID：非空且不超过 128 B。 */
inline InputDecision EvaluateTaskId(const std::string& taskId)
{
    if (taskId.empty()) {
        return InputDecision::DENY_EMPTY;
    }
    if (taskId.size() > kMaxTaskIdBytes) {
        return InputDecision::DENY_TOO_LONG;
    }
    return InputDecision::ALLOW;
}

/** 结果摘要：允许为空（旧客户端可能不传结果），但不得超过 64 KiB。 */
inline InputDecision EvaluateResultSummary(const std::string& resultSummary)
{
    if (resultSummary.size() > kMaxResultSummaryBytes) {
        return InputDecision::DENY_TOO_LONG;
    }
    return InputDecision::ALLOW;
}

/** TransitionTask 证据字段（errorCode / resourceReceipt）：允许为空，但不得超过 64 KiB。 */
inline InputDecision EvaluateEvidenceField(const std::string& value)
{
    if (value.size() > kMaxEvidenceFieldBytes) {
        return InputDecision::DENY_TOO_LONG;
    }
    return InputDecision::ALLOW;
}

/** 资源 ID：非空且不超过 64 B。 */
inline InputDecision EvaluateResourceId(const std::string& resourceId)
{
    if (resourceId.empty()) {
        return InputDecision::DENY_EMPTY;
    }
    if (resourceId.size() > kMaxResourceIdBytes) {
        return InputDecision::DENY_TOO_LONG;
    }
    return InputDecision::ALLOW;
}

inline const char* ToString(InputDecision decision)
{
    switch (decision) {
        case InputDecision::ALLOW:
            return "allow";
        case InputDecision::DENY_EMPTY:
            return "deny_empty";
        case InputDecision::DENY_TOO_LONG:
            return "deny_too_long";
        default:
            return "unknown";
    }
}

} // namespace LingzhongInput
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_INPUT_POLICY_H