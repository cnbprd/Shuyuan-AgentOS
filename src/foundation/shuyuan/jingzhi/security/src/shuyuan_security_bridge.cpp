/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_security_bridge.h"

#include <algorithm>
#include <cctype>
#include <ctime>
#include <utility>

namespace OHOS {
namespace Shuyuan {
namespace Security {

namespace {

std::string NormalizeAction(const std::string& action)
{
    size_t begin = 0;
    size_t end = action.size();
    while (begin < end && std::isspace(static_cast<unsigned char>(action[begin])) != 0) {
        ++begin;
    }
    while (end > begin && std::isspace(static_cast<unsigned char>(action[end - 1])) != 0) {
        --end;
    }
    std::string normalized = action.substr(begin, end - begin);
    std::transform(normalized.begin(), normalized.end(), normalized.begin(),
        [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return normalized;
}

std::string MapLegacyVerb(const std::string& normalized)
{
    std::string verb = normalized;
    if (verb.rfind("allow:", 0) == 0) {
        verb = verb.substr(6);
    }
    const size_t sep = verb.find(':');
    if (sep != std::string::npos) {
        verb = verb.substr(0, sep);
    }
    if (verb == "dispatch") {
        return "task.dispatch";
    }
    if (verb == "finish") {
        return "task.finish";
    }
    return verb;
}

} // namespace

ToolCallRequest LegacyPreAuthorizeBridge::MakeRequest(const std::string& subject,
    const std::string& action, int32_t callerUid)
{
    ToolCallRequest request;
    request.requestId = "legacy-" + std::to_string(++requestSeq_);
    request.principal.agentId = subject;
    // 占位身份：只用于让旧接口先经过结构化策略，不能当作真实证书校验。
    request.principal.certFingerprint = "sha256:uid-" + std::to_string(callerUid);
    request.principal.capabilityId = "legacy.preauthorize";
    request.principal.delegationChain = {
        "user:uid-" + std::to_string(callerUid),
        subject,
    };
    request.taskId = "legacy-task-" + std::to_string(callerUid);
    request.action = action;
    request.resource = "ipc:preauthorize";
    request.argsDigest = "sha256:" + Sha256Hex(subject + "|" + action);
    request.purpose = "legacy PreAuthorize bridge";
    request.provenance = {"legacy.ipc"};
    request.dataLabels = {DataLabel::PUBLIC};
    request.riskHint = "legacy";
    return request;
}

void LegacyPreAuthorizeBridge::AppendAudit(const ToolCallRequest& request,
    const PolicyDecision& decision)
{
    AuditRecord record;
    record.timestamp = std::to_string(std::time(nullptr));
    record.principal = request.principal.agentId;
    record.taskId = request.taskId;
    record.action = request.action;
    record.resource = request.resource;
    record.argsDigest = request.argsDigest;
    record.provenance = JoinStrings(request.provenance, ",");
    record.dataLabels = JoinLabels(request.dataLabels);
    record.decision = ToString(decision.verdict);
    record.policyId = decision.policyId;
    record.approvalId = decision.approval.has_value() ? decision.approval->approvalId : "";
    std::string hash;
    auditChain_.Append(std::move(record), hash);
}

bool LegacyPreAuthorizeBridge::PreAuthorize(const std::string& subject,
    const std::string& action, int32_t callerUid, Verdict& verdict, std::string& reason)
{
    if (action.empty()) {
        verdict = Verdict::DENY;
        reason = "empty action";
        return false;
    }
    const std::string normalized = NormalizeAction(action);
    std::lock_guard<std::mutex> lock(mutex_);
    ToolCallRequest request = MakeRequest(subject, normalized, callerUid);

    PolicyDecision decision;
    if (normalized.rfind("deny:", 0) == 0) {
        decision.verdict = Verdict::DENY;
        decision.policyId = "legacy.explicit_deny";
        decision.reason = "explicit deny rule";
    } else if (normalized.rfind("pending:", 0) == 0) {
        decision.verdict = Verdict::NEEDS_APPROVAL;
        decision.policyId = "legacy.explicit_pending";
        decision.reason = "requires approval";
    } else {
        request.action = MapLegacyVerb(normalized);
        decision = policy_.Evaluate(request);
    }

    AppendAudit(request, decision);
    verdict = decision.verdict;
    reason = decision.reason;
    return true;
}

bool LegacyPreAuthorizeBridge::Audit(const std::string& record)
{
    if (record.empty()) {
        return false;
    }
    constexpr size_t MAX_LEGACY_AUDIT_SIZE = 512;
    const std::string stored = record.size() > MAX_LEGACY_AUDIT_SIZE ?
        record.substr(0, MAX_LEGACY_AUDIT_SIZE) : record;

    std::lock_guard<std::mutex> lock(mutex_);
    AuditRecord audit;
    audit.timestamp = std::to_string(std::time(nullptr));
    audit.principal = "legacy.audit";
    audit.taskId = "";
    audit.action = "audit.record";
    audit.resource = stored;
    audit.argsDigest = "sha256:" + Sha256Hex(stored);
    audit.provenance = "legacy.ipc";
    audit.dataLabels = "public";
    audit.decision = "recorded";
    audit.policyId = "legacy.audit";
    audit.approvalId = "";
    std::string hash;
    return auditChain_.Append(std::move(audit), hash);
}

bool LegacyPreAuthorizeBridge::VerifyAudit(std::string& reason) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditChain_.Verify(reason);
}

void LegacyPreAuthorizeBridge::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    policy_.ResetTaskState();
    approvalStore_.Reset();
    auditChain_.Clear();
    requestSeq_ = 0;
}

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS
