/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_security_bridge.h"

#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>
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

bool IsSha256Digest(const std::string& digest)
{
    constexpr size_t kPrefixLen = 7; // "sha256:"
    constexpr size_t kHexLen = 64;
    if (digest.size() != kPrefixLen + kHexLen || digest.rfind("sha256:", 0) != 0) {
        return false;
    }
    for (size_t i = kPrefixLen; i < digest.size(); ++i) {
        const char c = digest[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
            return false;
        }
    }
    return true;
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
    // CR-010：其余任务写动作也走同一策略族，统一要求一次性审批。
    if (verb == "attach") {
        return "task.attach";
    }
    if (verb == "deadline") {
        return "task.deadline";
    }
    if (verb == "transition") {
        return "task.transition";
    }
    if (verb == "resource") {
        return "task.resource";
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

ToolCallRequest LegacyPreAuthorizeBridge::PrepareRequest(const std::string& subject,
    const std::string& normalized, int32_t callerUid)
{
    ToolCallRequest request = MakeRequest(subject, normalized, callerUid);
    request.action = MapLegacyVerb(normalized);
    return request;
}

ToolCallRequest LegacyPreAuthorizeBridge::MakeToolCallRequest(const std::string& subject,
    const std::string& taskId, const std::string& action, const std::string& resource,
    const std::string& argsDigest, int32_t dataLabel, int32_t callerUid)
{
    ToolCallRequest request = MakeRequest(subject, NormalizeAction(action), callerUid);
    request.requestId = "tool-" + std::to_string(++requestSeq_);
    request.principal.capabilityId = "baigong.structured";
    request.taskId = taskId;
    request.resource = resource;
    request.argsDigest = argsDigest;
    request.purpose = "structured tool call";
    // callerUid 必须进入效果摘要：subject 是调用方自报名称，不能单独作为
    // 审批归属。否则同参数、同 subject 的另一个特权调用方可以复用凭证。
    request.provenance = {"baigong", "uid:" + std::to_string(callerUid)};
    request.dataLabels = {static_cast<DataLabel>(dataLabel)};
    request.riskHint = "capability";
    return request;
}

bool LegacyPreAuthorizeBridge::IssueApprovalLocked(const ToolCallRequest& request,
    PolicyDecision& decision, std::string& approvalId, std::string& effectDigest)
{
    approvalId.clear();
    effectDigest.clear();
    if (decision.verdict != Verdict::NEEDS_APPROVAL || !decision.approval.has_value()) {
        return false;
    }
    PruneExpiredApprovalsLocked(static_cast<int64_t>(std::time(nullptr)));
    if (pendingApprovals_.size() >= kMaxPendingApprovals) {
        decision.verdict = Verdict::DENY;
        decision.policyId = "policy.approval.queue_full";
        decision.reason = "approval queue full";
        decision.approval.reset();
        return false;
    }
    approvalId = decision.approval->approvalId;
    effectDigest = decision.approval->exactEffectDigest;
    PendingApproval pending;
    pending.approval = *decision.approval;
    pending.request = request;
    pendingApprovals_.emplace(approvalId, std::move(pending));
    return true;
}

bool LegacyPreAuthorizeBridge::ConsumeApprovalForRequest(const ToolCallRequest& request,
    const std::string& approvalId, Verdict& verdict, std::string& reason)
{
    auto reject = [&](const std::string& policyId, const std::string& why,
        Verdict out) {
        PolicyDecision decision;
        decision.verdict = out;
        decision.policyId = policyId;
        decision.reason = why;
        AppendAudit(request, decision);
        verdict = out;
        reason = why;
        return true;
    };

    if (approvalId.empty()) {
        return reject("policy.approval.missing", "missing approval id", Verdict::NEEDS_APPROVAL);
    }
    auto it = pendingApprovals_.find(approvalId);
    if (it == pendingApprovals_.end()) {
        return reject("policy.approval.unknown", "unknown approval id", Verdict::DENY);
    }
    if (!it->second.approved) {
        return reject("policy.approval.unconfirmed", "approval not confirmed",
            Verdict::NEEDS_APPROVAL);
    }
    if (it->second.approval.exactEffectDigest != ComputeEffectDigest(request)) {
        return reject("policy.approval.effect_mismatch",
            "approval does not match exact effect", Verdict::DENY);
    }
    std::string consumeReason;
    if (!approvalStore_.Consume(it->second.approval, request, consumeReason)) {
        return reject("policy.approval.consume_failed", consumeReason, Verdict::DENY);
    }
    const int32_t approverUid = it->second.approverUid;
    pendingApprovals_.erase(it);

    PolicyDecision allowed;
    allowed.verdict = Verdict::ALLOW;
    allowed.policyId = "policy.approval.consumed";
    allowed.reason = "approval consumed, approver uid=" + std::to_string(approverUid);
    allowed.approval = Approval{};
    AppendAudit(request, allowed);
    verdict = Verdict::ALLOW;
    reason = allowed.reason;
    return true;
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

    // 落盘失败 = 这条决策没有可追责的记录。标记 faulty，后续授权一律 DENY（fail-closed）。
    if (auditLog_.IsOpen() && !auditChain_.Records().empty()) {
        std::string logReason;
        if (!auditLog_.Append(auditChain_.Records().back(), logReason)) {
            auditFaulty_ = true;
        }
    }
}

bool LegacyPreAuthorizeBridge::ConfigureAuditLog(const std::string& path, std::string& reason)
{
    std::lock_guard<std::mutex> lock(mutex_);
    auditFaulty_ = false;
    auditLog_.Close();

    std::vector<AuditRecord> loaded;
    AuditLog probe;
    const bool exists = (::access(path.c_str(), F_OK) == 0);
    const bool rotated = (::access((path + ".1").c_str(), F_OK) == 0);
    if (!exists && !rotated) {
        auditChain_.Clear();
    } else {
        AuditRecord boundary;
        bool haveBoundary = false;
        if (rotated) {
            std::string boundaryReason;
            if (!probe.Open(path, boundaryReason) || !probe.LoadBoundary(boundary, boundaryReason)) {
                auditFaulty_ = true;
                reason = "audit log unreadable: " + boundaryReason;
                return false;
            }
            haveBoundary = true;
        }
        if (exists) {
            std::string loadReason;
            // 先 Open 再 Load：AuditLog 用成员 path_ 记位置，未 Open 的实例读不了。
            if (!probe.Open(path, loadReason)) {
                auditFaulty_ = true;
                reason = "audit log unreadable: " + loadReason;
                return false;
            }
            if (!probe.Load(loaded, loadReason)) {
                // 轮转刚发生、当前段还是空文件，这是唯一允许的“空段”。
                const bool emptyCurrent = (loadReason == "empty audit log");
                if (!haveBoundary || !emptyCurrent) {
                    auditFaulty_ = true;
                    reason = "audit log unreadable: " + loadReason;
                    return false;
                }
                loaded.clear();
            }
        }
        std::string restoreReason;
        const bool restored = haveBoundary
            ? auditChain_.RestoreFromBoundary(boundary, loaded, restoreReason)
            : auditChain_.Restore(loaded, restoreReason);
        if (!restored) {
            auditFaulty_ = true;
            reason = std::string(haveBoundary ? "audit log tampered: " : "audit log tampered: ") +
                restoreReason;
            return false;
        }
    }

    std::string openReason;
    if (!auditLog_.Open(path, openReason)) {
        auditFaulty_ = true;
        reason = openReason;
        return false;
    }
    if (!exists && !rotated) {
        reason = "audit log created, records=0";
    } else if (rotated) {
        reason = "audit log restored across rotation, records=" +
            std::to_string(auditChain_.Records().size());
    } else {
        reason = "audit log restored, records=" + std::to_string(auditChain_.Records().size());
    }
    return true;
}

bool LegacyPreAuthorizeBridge::AuditFaulty() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditFaulty_;
}

size_t LegacyPreAuthorizeBridge::AuditRecordCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditChain_.Records().size();
}

void LegacyPreAuthorizeBridge::SetTaskOwnerLookup(TaskOwnerLookup lookup)
{
    std::lock_guard<std::mutex> lock(mutex_);
    taskOwnerLookup_ = std::move(lookup);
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
    if (auditFaulty_) {
        // 审计不可信就不放行动作：没有可追责的记录，授权本身也失去意义。
        verdict = Verdict::DENY;
        reason = "audit log unavailable";
        return true;
    }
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

bool LegacyPreAuthorizeBridge::RequestApproval(const std::string& subject,
    const std::string& action, int32_t callerUid, Verdict& verdict, std::string& approvalId,
    std::string& effectDigest, std::string& reason)
{
    approvalId.clear();
    effectDigest.clear();
    if (action.empty()) {
        verdict = Verdict::DENY;
        reason = "empty action";
        return false;
    }
    const std::string normalized = NormalizeAction(action);
    std::lock_guard<std::mutex> lock(mutex_);
    if (auditFaulty_) {
        verdict = Verdict::DENY;
        reason = "audit log unavailable";
        return true;
    }
    ToolCallRequest request = PrepareRequest(subject, normalized, callerUid);

    PolicyDecision decision;
    if (normalized.rfind("deny:", 0) == 0) {
        decision.verdict = Verdict::DENY;
        decision.policyId = "legacy.explicit_deny";
        decision.reason = "explicit deny rule";
    } else if (normalized.rfind("pending:", 0) == 0) {
        decision = policy_.RequireApproval(request, "legacy.explicit_pending",
            "requires approval");
    } else {
        decision = policy_.Evaluate(request);
    }

    if (decision.verdict == Verdict::NEEDS_APPROVAL) {
        IssueApprovalLocked(request, decision, approvalId, effectDigest);
    }

    AppendAudit(request, decision);
    verdict = decision.verdict;
    reason = decision.reason;
    return true;
}

LegacyPreAuthorizeBridge::ApprovalOutcome LegacyPreAuthorizeBridge::Approve(
    const std::string& approvalId, int32_t approverUid, std::string& reason)
{
    if (approvalId.empty()) {
        reason = "empty approval id";
        return ApprovalOutcome::INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = pendingApprovals_.find(approvalId);
    if (it == pendingApprovals_.end()) {
        reason = "unknown approval id";
        return ApprovalOutcome::NOT_FOUND;
    }
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (now > it->second.approval.issuedAtEpoch + it->second.approval.ttlSeconds) {
        pendingApprovals_.erase(it);
        reason = "approval expired";
        return ApprovalOutcome::EXPIRED;
    }
    if (it->second.approved) {
        reason = "approval already confirmed by uid=" + std::to_string(it->second.approverUid);
        return ApprovalOutcome::ALREADY_APPROVED;
    }
    it->second.approved = true;
    it->second.approverUid = approverUid;

    PolicyDecision decision;
    decision.verdict = Verdict::NEEDS_APPROVAL;
    decision.policyId = "policy.approval.confirmed";
    decision.reason = "confirmed by approver uid=" + std::to_string(approverUid);
    decision.approval = it->second.approval;
    AppendAudit(it->second.request, decision);
    reason = decision.reason;
    return ApprovalOutcome::OK;
}

bool LegacyPreAuthorizeBridge::PreAuthorizeWithApproval(const std::string& subject,
    const std::string& action, const std::string& approvalId, int32_t callerUid,
    Verdict& verdict, std::string& reason)
{
    if (action.empty()) {
        verdict = Verdict::DENY;
        reason = "empty action";
        return false;
    }
    const std::string normalized = NormalizeAction(action);
    std::lock_guard<std::mutex> lock(mutex_);
    if (auditFaulty_) {
        verdict = Verdict::DENY;
        reason = "audit log unavailable";
        return true;
    }
    ToolCallRequest request = PrepareRequest(subject, normalized, callerUid);

    auto reject = [&](const std::string& policyId, const std::string& why,
        Verdict out) {
        PolicyDecision decision;
        decision.verdict = out;
        decision.policyId = policyId;
        decision.reason = why;
        AppendAudit(request, decision);
        verdict = out;
        reason = why;
        return true;
    };

    // 先过策略：审批凭证不能把 DENY 升级成 ALLOW。
    PolicyDecision decision;
    if (normalized.rfind("deny:", 0) == 0) {
        return reject("legacy.explicit_deny", "explicit deny rule", Verdict::DENY);
    } else if (normalized.rfind("pending:", 0) == 0) {
        decision = policy_.RequireApproval(request, "legacy.explicit_pending",
            "requires approval");
    } else {
        decision = policy_.Evaluate(request);
    }
    if (decision.verdict == Verdict::DENY) {
        return reject(decision.policyId, decision.reason, Verdict::DENY);
    }
    if (decision.verdict == Verdict::ALLOW) {
        // 策略已放行（例如只读查询），不需要也不消费审批凭证。
        AppendAudit(request, decision);
        verdict = Verdict::ALLOW;
        reason = decision.reason;
        return true;
    }
    return ConsumeApprovalForRequest(request, approvalId, verdict, reason);
}

bool LegacyPreAuthorizeBridge::AuthorizeToolCall(const std::string& subject,
    const std::string& taskId, const std::string& action, const std::string& resource,
    const std::string& argsDigest, int32_t dataLabel, int32_t callerUid,
    const std::string& approvalId, Verdict& verdict, std::string& issuedApprovalId,
    std::string& effectDigest, std::string& reason)
{
    issuedApprovalId.clear();
    effectDigest.clear();
    verdict = Verdict::DENY;
    if (subject.empty() || taskId.empty() || action.empty() || resource.empty() ||
        !IsSha256Digest(argsDigest) || dataLabel < 0 || dataLabel > 3) {
        reason = "invalid structured tool call";
        return false;
    }

    // 属主查询要调灵台 IPC，不能长时间握着桥的全局锁，否则一次灵台卡顿
    // 会把所有审批串行阻塞。先取回调副本、在锁外查询，再回锁做策略与审计。
    TaskOwnerLookup ownerLookup;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ownerLookup = taskOwnerLookup_;
    }
    bool ownerLookupOk = true;
    int32_t ownerUid = -1;
    if (ownerLookup) {
        ownerLookupOk = ownerLookup(taskId, ownerUid);
    }

    std::lock_guard<std::mutex> lock(mutex_);
    if (auditFaulty_) {
        verdict = Verdict::DENY;
        reason = "audit log unavailable";
        return true;
    }
    ToolCallRequest request = MakeToolCallRequest(subject, taskId, action, resource,
        argsDigest, dataLabel, callerUid);

    // 结构化能力授权必须先确认任务归属。否则 system(1000) 可以替 root 的
    // 任务申请/消费能力凭证，执行器再按 taskId 记审计就会把责任记错。
    // 服务层注入灵台查询；未注入、查询失败、任务不存在、属主不同一律 fail-closed。
    PolicyDecision ownerDecision;
    ownerDecision.verdict = Verdict::DENY;
    if (!ownerLookup) {
        ownerDecision.policyId = "policy.task.owner_unavailable";
        ownerDecision.reason = "task owner lookup not configured";
        AppendAudit(request, ownerDecision);
        verdict = Verdict::DENY;
        reason = ownerDecision.reason;
        return true;
    }
    if (!ownerLookupOk) {
        ownerDecision.policyId = "policy.task.owner_unavailable";
        ownerDecision.reason = "task owner unavailable";
        AppendAudit(request, ownerDecision);
        verdict = Verdict::DENY;
        reason = ownerDecision.reason;
        return true;
    }
    if (ownerUid != callerUid) {
        ownerDecision.policyId = "policy.task.owner_mismatch";
        ownerDecision.reason = "task owner mismatch";
        AppendAudit(request, ownerDecision);
        verdict = Verdict::DENY;
        reason = ownerDecision.reason;
        return true;
    }

    PolicyDecision decision = policy_.Evaluate(request);
    if (decision.verdict == Verdict::DENY) {
        AppendAudit(request, decision);
        verdict = Verdict::DENY;
        reason = decision.reason;
        return true;
    }
    if (decision.verdict == Verdict::ALLOW) {
        AppendAudit(request, decision);
        verdict = Verdict::ALLOW;
        reason = decision.reason;
        return true;
    }

    if (approvalId.empty()) {
        IssueApprovalLocked(request, decision, issuedApprovalId, effectDigest);
        AppendAudit(request, decision);
        verdict = decision.verdict;
        reason = decision.reason;
        return true;
    }
    return ConsumeApprovalForRequest(request, approvalId, verdict, reason);
}

void LegacyPreAuthorizeBridge::PruneExpiredApprovalsLocked(int64_t now)
{
    for (auto it = pendingApprovals_.begin(); it != pendingApprovals_.end();) {
        if (now > it->second.approval.issuedAtEpoch + it->second.approval.ttlSeconds) {
            it = pendingApprovals_.erase(it);
        } else {
            ++it;
        }
    }
}

bool LegacyPreAuthorizeBridge::Audit(const std::string& record, bool* throttled)
{
    if (throttled != nullptr) {
        *throttled = false;
    }
    if (record.empty()) {
        return false;
    }
    // 服务层已经把调用方身份钉成 "uid:<uid> pid:<pid> ..." 前缀。审计入口对任何 uid 开放
    // （INV-11），所以必须在这里按主体限流：否则单个非特权进程就能把日志刷满，
    // 既是磁盘可用性打击，也会把真正的证据挤出窗口。
    int32_t callerUid = -1;
    if (record.rfind("uid:", 0) == 0) {
        callerUid = static_cast<int32_t>(std::strtol(record.c_str() + 4, nullptr, 10));
    }
    constexpr size_t MAX_LEGACY_AUDIT_SIZE = 1024;
    const std::string stored = record.size() > MAX_LEGACY_AUDIT_SIZE ?
        record.substr(0, MAX_LEGACY_AUDIT_SIZE) : record;

    std::lock_guard<std::mutex> lock(mutex_);
    if (!auditLimiter_.Allow(callerUid, static_cast<int64_t>(std::time(nullptr)))) {
        if (throttled != nullptr) {
            *throttled = true;
        }
        return false;
    }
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
    if (!auditChain_.Append(std::move(audit), hash)) {
        return false;
    }
    if (auditLog_.IsOpen() && !auditChain_.Records().empty()) {
        std::string logReason;
        if (!auditLog_.Append(auditChain_.Records().back(), logReason)) {
            auditFaulty_ = true;
            return false;
        }
    }
    return true;
}

void LegacyPreAuthorizeBridge::ConfigureAuditRateLimit(size_t limit, int64_t windowSeconds)
{
    std::lock_guard<std::mutex> lock(mutex_);
    auditLimiter_.Configure(limit, windowSeconds);
}

void LegacyPreAuthorizeBridge::ConfigureAuditLogMaxBytes(size_t maxBytes)
{
    std::lock_guard<std::mutex> lock(mutex_);
    auditLog_.SetMaxBytes(maxBytes);
}

bool LegacyPreAuthorizeBridge::VerifyAudit(std::string& reason) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditChain_.Verify(reason);
}

std::vector<std::string> LegacyPreAuthorizeBridge::AuditTail(size_t limit) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<std::string> lines;
    if (limit == 0) {
        return lines;
    }
    const auto& records = auditChain_.Records();
    const size_t begin = records.size() > limit ? records.size() - limit : 0;
    lines.reserve(records.size() - begin);
    for (size_t i = begin; i < records.size(); ++i) {
        const AuditRecord& record = records[i];
        // 只给哈希前缀：完整哈希留给 VerifyAudit，尾读是取证概览而不是校验接口。
        // 带上 seq：重启后 seq 是否接着上次，是“审计链真的落盘回放了”的直接证据。
        const std::string hashPrefix = record.hash.size() > 16 ? record.hash.substr(0, 16) :
            record.hash;
        lines.push_back(std::to_string(record.seq) + " " + hashPrefix + " " + record.decision +
            " " + record.resource);
    }
    return lines;
}

void LegacyPreAuthorizeBridge::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    policy_.ResetTaskState();
    approvalStore_.Reset();
    auditChain_.Clear();
    pendingApprovals_.clear();
    requestSeq_ = 0;
}

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS
