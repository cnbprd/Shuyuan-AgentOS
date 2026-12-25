/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * root 自动审批人的「申请内容核对」纯函数（D1070 / CR-043）。
 *
 * 背景：验收镜像的跨 UID 审批三段式用 /data 下的文件在 system(1000) 与
 * root(0) 之间传话，而 /data 根属主是 system：root 若只看 "apr_" 前缀就
 * 把凭证盖章，任何 uid 1000 进程都能让 root 批准自己发起的任意申请
 * （审批人分离名存实亡，CR-043）。
 *
 * 修法：root 审批前先经敬止 GetApprovalInfo（root-only）读回该凭证绑定的
 * 申请事实（申请人 UID / subject / 动作 / 摘要 / 任务），只批与 root 自己
 * 建的任务精确匹配的预期申请；不在清单里的一律拒批并记日志。本头只做纯
 * 字符串判定，不依赖 OHOS IPC，便于主机单测直接 g++ 编译。
 */
#ifndef SHUYUAN_TOOLS_SHUYUAN_APPROVER_GATE_H
#define SHUYUAN_TOOLS_SHUYUAN_APPROVER_GATE_H

#include "shuyuan_common.h"
#include "shuyuan_security.h"

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace OHOS {
namespace Shuyuan {

// 与 IJingzhiService::GetApprovalInfo 的 state 输出一一对应（= 桥内 ApprovalState）。
inline constexpr int32_t APPROVAL_STATE_NOT_FOUND = 0;
inline constexpr int32_t APPROVAL_STATE_PENDING = 1;   // 已签发、未确认
inline constexpr int32_t APPROVAL_STATE_CONFIRMED = 2; // 已被确认
inline constexpr int32_t APPROVAL_STATE_EXPIRED = 3;   // 已过期 / 已清理

// GetApprovalInfo 的只读快照（不含指针，供判定函数使用）。
struct ApprovalFacts {
    std::string approvalId;
    int32_t state = APPROVAL_STATE_NOT_FOUND;
    int32_t requesterUid = -1;
    int32_t dataLabel = -1;
    std::string subject;
    std::string action;
    std::string taskId;
    std::string resource;
    std::string argsDigest;
};

// 敬止 NormalizeAction 的 ASCII 小写部分（旧接口动作串）。
inline std::string ApprovalAsciiLower(std::string s)
{
    for (char& c : s) {
        if (c >= 'A' && c <= 'Z') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return s;
}

// 旧接口桥的 argsDigest：sha256(subject + "|" + normalizedAction)（见 MakeRequest）。
inline std::string LegacyArgsDigest(const std::string& subject,
    const std::string& normalizedAction)
{
    return "sha256:" + Security::Sha256Hex(subject + "|" + normalizedAction);
}

// 结构化 file.read 的规范摘要（与 RunStructuredApproverRequest 一致）。
inline std::string StructuredArgsDigest(const std::string& path, int32_t label)
{
    return "sha256:" + Security::Sha256Hex(
        "path=" + path + "|mode=read|label=" + std::to_string(label));
}

struct ExpectedLegacyApproval {
    std::string mappedAction; // 桥内 MapLegacyVerb 之后的动作
    std::string argsDigest;   // 申请者 subject + 规范化动作算出的精确摘要
};

// root 在 --create-root-task 里自己建的四张任务（顺序同 shuyuan_root_task.txt）。
// 只认这张清单上、由 system(1000) 以 "uid:1000" 名义发起的 6 张预期申请。
inline std::vector<ExpectedLegacyApproval> ExpectedCrossOwnerApprovals(
    const std::vector<std::string>& rootTasks)
{
    std::vector<ExpectedLegacyApproval> expected;
    if (rootTasks.size() < 4) {
        return expected;
    }
    const std::string subject = "uid:" + std::to_string(SHUYUAN_UID_SYSTEM);
    const std::string& t1 = rootTasks[0];
    const std::string& t3 = rootTasks[2];
    const std::string& t4 = rootTasks[3];
    const std::vector<std::pair<std::string, std::string>> pairs = {
        {"task.dispatch", "dispatch:" + t1},
        {"task.finish", "finish:" + t1},
        {"task.attach", "attach:" + t3},
        {"task.deadline", "deadline:" + t1},
        {"task.transition", "transition:" + t3},
        {"task.deadline", "deadline:" + t4},
    };
    for (const auto& pair : pairs) {
        expected.push_back({pair.first, LegacyArgsDigest(subject, ApprovalAsciiLower(pair.second))});
    }
    return expected;
}

// 返回空串表示通过；否则返回拒绝原因（写日志用，不含敏感内容）。
inline std::string CheckCrossOwnerApproval(const ApprovalFacts& facts,
    const std::vector<ExpectedLegacyApproval>& expected)
{
    if (facts.state != APPROVAL_STATE_PENDING) {
        return "approval state is not pending-unconfirmed";
    }
    if (facts.requesterUid != SHUYUAN_UID_SYSTEM) {
        return "requester uid is not system(1000)";
    }
    if (facts.subject != "uid:" + std::to_string(SHUYUAN_UID_SYSTEM)) {
        return "subject is not uid:1000";
    }
    if (facts.taskId != "legacy-task-" + std::to_string(SHUYUAN_UID_SYSTEM) ||
        facts.resource != "ipc:preauthorize") {
        return "not a legacy preauthorize request";
    }
    for (const auto& item : expected) {
        if (item.mappedAction == facts.action && item.argsDigest == facts.argsDigest) {
            return "";
        }
    }
    return "not in root expected system request set";
}

// 结构化通道：只认 uid 1000 对 private.txt 的 file.read（label=2、规范摘要、
// 且申请单第一行的 taskId 与凭证绑定的 taskId 一致）这一张预期申请。
inline std::string CheckStructuredApproval(const ApprovalFacts& facts,
    const std::string& fileTaskId, const std::string& privatePath, int32_t expectedLabel)
{
    if (facts.state != APPROVAL_STATE_PENDING) {
        return "approval state is not pending-unconfirmed";
    }
    if (facts.requesterUid != SHUYUAN_UID_SYSTEM) {
        return "requester uid is not system(1000)";
    }
    if (facts.subject != "uid:" + std::to_string(SHUYUAN_UID_SYSTEM)) {
        return "subject is not uid:1000";
    }
    if (facts.action != "file.read") {
        return "action is not file.read";
    }
    if (facts.resource != privatePath) {
        return "resource is not the private fixture";
    }
    if (facts.dataLabel != expectedLabel) {
        return "data label mismatch";
    }
    if (facts.argsDigest != StructuredArgsDigest(privatePath, expectedLabel)) {
        return "args digest is not the canonical read digest";
    }
    if (facts.taskId.empty() || facts.taskId != fileTaskId) {
        return "taskId does not match the request file";
    }
    return "";
}

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_TOOLS_SHUYUAN_APPROVER_GATE_H
