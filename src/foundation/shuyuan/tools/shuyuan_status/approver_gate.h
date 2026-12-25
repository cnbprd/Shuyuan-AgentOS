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

// D1071 / CR-044：期望清单的「任务表」只能从 root 自己的 stdout 交回：
//   --create-root-task 打印一行 ROOT_TASKS_MARKER + T1,T2,T3,T4
//   → shuyuan_approver_delay.sh 用 `root_tasks=$(...)` 收进 root 的 shell 变量
//   → --approve-cross-owner --expect-tasks "$root_tasks" 传回。
// 审批时不再读 /data/local/tmp/shuyuan_root_task.txt：该目录属主 2000 可写，
// 替换任务表就能整张替换期望清单（2000 换表 + 1000 按换后的表申请）。
inline constexpr const char *ROOT_TASKS_MARKER = "shuyuan_root_tasks=";

inline bool IsSafeTaskIdToken(const std::string& s)
{
    if (s.empty() || s.size() > 128) {
        return false;
    }
    for (char c : s) {
        const bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
            (c >= 'A' && c <= 'Z') || c == '-' || c == '_' || c == '.' || c == ':';
        if (!ok) {
            return false;
        }
    }
    return true;
}

// 从 --create-root-task 的 stdout（可夹带其他行）里找 ROOT_TASKS_MARKER 行，
// 解析逗号分隔的 4 个任务 id。要求：标记行恰好一条、恰好 4 个 token、
// 每个 token 合法且互不相同；否则 out 清空并返回 false（fail-closed）。
inline bool ParseRootTaskList(const std::string& text, std::vector<std::string>& out)
{
    out.clear();
    const std::string marker(ROOT_TASKS_MARKER);
    bool seen = false;
    size_t pos = 0;
    while (pos <= text.size()) {
        const size_t eol = text.find('\n', pos);
        std::string line = text.substr(pos,
            eol == std::string::npos ? std::string::npos : eol - pos);
        pos = (eol == std::string::npos) ? text.size() + 1 : eol + 1;
        while (!line.empty() &&
            (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) {
            line.pop_back();
        }
        if (line.rfind(marker, 0) != 0) {
            continue;
        }
        if (seen) {
            out.clear();
            return false; // 两条标记行：不可信。
        }
        seen = true;
        const std::string body = line.substr(marker.size());
        size_t start = 0;
        while (start <= body.size()) {
            const size_t comma = body.find(',', start);
            const std::string token = body.substr(start,
                comma == std::string::npos ? std::string::npos : comma - start);
            if (!IsSafeTaskIdToken(token)) {
                out.clear();
                return false;
            }
            out.push_back(token);
            if (comma == std::string::npos) {
                break;
            }
            start = comma + 1;
        }
        if (out.size() != 4) {
            out.clear();
            return false;
        }
        for (size_t i = 0; i < out.size(); ++i) {
            for (size_t j = i + 1; j < out.size(); ++j) {
                if (out[i] == out[j]) {
                    out.clear();
                    return false;
                }
            }
        }
    }
    return seen;
}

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
