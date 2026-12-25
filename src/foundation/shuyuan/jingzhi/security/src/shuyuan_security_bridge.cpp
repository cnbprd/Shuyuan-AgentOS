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

// 审计分道（CR-017 / CR-020）：root、system 与其余主体各一条链/文件。
// CR-017 只把 root/system 与其余主体分开；但 system 道没有限流，system 刷满 4 MiB 即可
// 轮转掉同道的 root 证据。CR-020 起 root 单独成道，system 的洪水碰不到它。
enum class AuditLane {
    UNTRUSTED = 0,
    SYSTEM = 1,
    ROOT = 2,
};

AuditLane AuditLaneForUid(int32_t uid)
{
    if (uid == 0) {
        return AuditLane::ROOT;
    }
    if (uid == 1000) {
        return AuditLane::SYSTEM;
    }
    return AuditLane::UNTRUSTED;
}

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

bool LegacyFieldsWithinBounds(const std::string& subject, const std::string& action)
{
    return subject.size() <= LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes &&
        action.size() <= LegacyPreAuthorizeBridge::kMaxLegacyActionBytes;
}

// 审计尾读是一行一条的文本视图；旧 Audit() 原文可由任意 uid 写入并允许换行/控制字符。
// 若原样拼进返回行，调用方就能伪造额外的尾读行（例如冒充 root 道），所以输出前把
// 换行、制表与 C0/DEL 控制字符压平，同时保留 UTF-8 非 ASCII 字节。
std::string SanitizeAuditTailField(const std::string& value)
{
    std::string out;
    out.reserve(value.size());
    for (unsigned char c : value) {
        if (c == '\n' || c == '\r' || c == '\t') {
            out.push_back(' ');
        } else if (c < 0x20 || c == 0x7F) {
            out.push_back('?');
        } else {
            out.push_back(static_cast<char>(c));
        }
    }
    return out;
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
    request.callerUid = callerUid;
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
    // 策略层默认 300 秒；CR-022 起由桥统一改写为可配置 TTL，
    // 让“过期即拒”能在设备上一次启动内被证伪，而不是只在主机上声明。
    decision.approval->ttlSeconds = static_cast<int32_t>(approvalTtlSeconds_);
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
        if (KnownExpiredLocked(approvalId)) {
            // 过期被清理后再来消费：必须报“已过期”，不能退化成“未知 ID”，
            // 否则审计里分不清“过期重放”和“凭空伪造凭证”。
            return reject("policy.approval.expired", "approval expired", Verdict::DENY);
        }
        return reject("policy.approval.unknown", "unknown approval id", Verdict::DENY);
    }
    const int64_t nowEpoch = static_cast<int64_t>(std::time(nullptr));
    if (nowEpoch > it->second.approval.issuedAtEpoch + it->second.approval.ttlSeconds) {
        RecordExpiredLocked(approvalId);
        pendingApprovals_.erase(it);
        return reject("policy.approval.expired", "approval expired", Verdict::DENY);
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
    // 分道：root / system / 普通进程各走各的文件与哈希链。
    // 否则一个非特权或 system 进程刷满日志就会把 root 的证据一起轮转掉。
    const AuditLane lane = AuditLaneForUid(request.callerUid);
    AuditChain& chain = lane == AuditLane::ROOT ? rootChain_ :
        (lane == AuditLane::SYSTEM ? trustedChain_ : auditChain_);
    AuditLog& log = lane == AuditLane::ROOT ? rootLog_ :
        (lane == AuditLane::SYSTEM ? trustedLog_ : auditLog_);
    std::string hash;
    chain.Append(std::move(record), hash);

    // 落盘失败 = 这条决策没有可追责的记录。标记 faulty，后续授权一律 DENY（fail-closed）。
    if (log.IsOpen() && !chain.Records().empty()) {
        std::string logReason;
        if (!log.Append(chain.Records().back(), logReason)) {
            auditFaulty_ = true;
        }
    }
}

namespace {

/**
 * 配置一条审计道：打开文件、校验回放、恢复哈希链。
 * 同一段逻辑要给受信/不受信两条道各跑一次，抽出来避免两处语义漂移。
 */
bool ConfigureAuditLane(AuditLog& log, AuditChain& chain, const std::string& path,
    const std::string& lane, std::string& reason)
{
    log.Close();
    std::vector<AuditRecord> loaded;
    AuditLog probe;
    const bool exists = (::access(path.c_str(), F_OK) == 0);
    const bool rotated = (::access((path + ".1").c_str(), F_OK) == 0);
    if (!exists && !rotated) {
        chain.Clear();
    } else {
        AuditRecord boundary;
        bool haveBoundary = false;
        if (rotated) {
            std::string boundaryReason;
            if (!probe.Open(path, boundaryReason) || !probe.LoadBoundary(boundary, boundaryReason)) {
                reason = lane + " log unreadable: " + boundaryReason;
                return false;
            }
            haveBoundary = true;
        }
        if (exists) {
            std::string loadReason;
            // 先 Open 再 Load：AuditLog 用成员 path_ 记位置，未 Open 的实例读不了。
            if (!probe.Open(path, loadReason)) {
                reason = lane + " log unreadable: " + loadReason;
                return false;
            }
            if (!probe.Load(loaded, loadReason)) {
                // 轮转刚发生、当前段还是空文件，或者这条道本来就没有记录（受信道常见），
                // 都按“空段”处理。空文件与“文件不存在”在取证上一样不可区分——
                // 删除整份文件本来就被当成全新设备，这里不额外制造第二种语义。
                if (loadReason == "empty audit log") {
                    loaded.clear();
                } else {
                    reason = lane + " log unreadable: " + loadReason;
                    return false;
                }
            }
        }
        std::string restoreReason;
        if (loaded.empty() && !haveBoundary) {
            // 空文件 + 无历史段：这条道还没有任何记录（受信道常见），清链即可。
            chain.Clear();
        } else if (!(haveBoundary
                ? chain.RestoreFromBoundary(boundary, loaded, restoreReason)
                : chain.Restore(loaded, restoreReason))) {
            reason = lane + " log tampered: " + restoreReason;
            return false;
        }
    }

    std::string openReason;
    if (!log.Open(path, openReason)) {
        reason = lane + " log: " + openReason;
        return false;
    }
    if (!exists && !rotated) {
        reason = lane + " log created, records=0";
    } else if (rotated) {
        reason = lane + " log restored across rotation, records=" +
            std::to_string(chain.Records().size());
    } else {
        reason = lane + " log restored, records=" + std::to_string(chain.Records().size());
    }
    return true;
}

} // namespace

bool LegacyPreAuthorizeBridge::ConfigureAuditLog(const std::string& path, std::string& reason)
{
    std::lock_guard<std::mutex> lock(mutex_);
    auditFaulty_ = false;

    std::string untrustedReason;
    std::string trustedReason;
    std::string rootReason;
    const bool untrustedOk = ConfigureAuditLane(auditLog_, auditChain_, path, "audit",
        untrustedReason);
    const bool trustedOk = untrustedOk && ConfigureAuditLane(trustedLog_, trustedChain_,
        path + ".trusted", "system", trustedReason);
    const bool rootOk = trustedOk && ConfigureAuditLane(rootLog_, rootChain_,
        path + ".root", "root", rootReason);
    reason = untrustedReason;
    if (untrustedOk) {
        reason += "; " + trustedReason;
    }
    if (trustedOk) {
        reason += "; " + rootReason;
    }
    if (!untrustedOk || !trustedOk || !rootOk) {
        auditFaulty_ = true;
        auditLog_.Close();
        trustedLog_.Close();
        rootLog_.Close();
        return false;
    }
    return true;
}

bool LegacyPreAuthorizeBridge::AuditFaulty() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditFaulty_;
}

size_t LegacyPreAuthorizeBridge::TrustedAuditRecordCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return trustedChain_.Records().size();
}

size_t LegacyPreAuthorizeBridge::RootAuditRecordCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return rootChain_.Records().size();
}

size_t LegacyPreAuthorizeBridge::AuditRecordCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return auditChain_.Records().size() + trustedChain_.Records().size() +
        rootChain_.Records().size();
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
    if (!LegacyFieldsWithinBounds(subject, action)) {
        verdict = Verdict::DENY;
        reason = "legacy subject/action exceeds limit";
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
    if (!LegacyFieldsWithinBounds(subject, action)) {
        verdict = Verdict::DENY;
        reason = "legacy subject/action exceeds limit";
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
    if (approvalId.size() > kMaxApprovalIdBytes) {
        reason = "approval id exceeds limit";
        return ApprovalOutcome::INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = pendingApprovals_.find(approvalId);
    if (it == pendingApprovals_.end()) {
        if (KnownExpiredLocked(approvalId)) {
            reason = "approval expired";
            return ApprovalOutcome::EXPIRED;
        }
        reason = "unknown approval id";
        return ApprovalOutcome::NOT_FOUND;
    }
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (now > it->second.approval.issuedAtEpoch + it->second.approval.ttlSeconds) {
        RecordExpiredLocked(approvalId);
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

bool LegacyPreAuthorizeBridge::DescribeApproval(const std::string& approvalId,
    ApprovalSnapshot& out, std::string& reason)
{
    out = ApprovalSnapshot();
    reason.clear();
    if (approvalId.empty()) {
        reason = "empty approval id";
        return false;
    }
    if (approvalId.size() > kMaxApprovalIdBytes) {
        reason = "approval id exceeds limit";
        return false;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = pendingApprovals_.find(approvalId);
    if (it == pendingApprovals_.end()) {
        if (KnownExpiredLocked(approvalId)) {
            out.state = ApprovalState::EXPIRED;
            reason = "approval expired";
            return true;
        }
        out.state = ApprovalState::NOT_FOUND;
        reason = "unknown approval id";
        return true;
    }
    const PendingApproval& pending = it->second;
    out.approvalId = approvalId;
    out.requesterUid = pending.request.callerUid;
    out.subject = pending.request.principal.agentId;
    out.action = pending.request.action;
    out.taskId = pending.request.taskId;
    out.resource = pending.request.resource;
    out.argsDigest = pending.request.argsDigest;
    out.effectDigest = pending.approval.exactEffectDigest;
    out.dataLabel = pending.request.dataLabels.empty() ? -1 :
        static_cast<int32_t>(pending.request.dataLabels.front());
    out.approverUid = pending.approverUid;
    out.issuedAtEpoch = pending.approval.issuedAtEpoch;
    out.ttlSeconds = pending.approval.ttlSeconds;
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (now > pending.approval.issuedAtEpoch + pending.approval.ttlSeconds) {
        // 只读：不清理、不记墓碑（那是 Approve / 消费路径的副作用），只报告已过期。
        out.state = ApprovalState::EXPIRED;
        reason = "approval expired";
        return true;
    }
    if (pending.approved) {
        out.state = ApprovalState::CONFIRMED;
        reason = "confirmed by uid=" + std::to_string(pending.approverUid);
        return true;
    }
    out.state = ApprovalState::PENDING;
    reason = "approval pending";
    return true;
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
    if (!LegacyFieldsWithinBounds(subject, action)) {
        verdict = Verdict::DENY;
        reason = "legacy subject/action exceeds limit";
        return false;
    }
    if (approvalId.size() > kMaxApprovalIdBytes) {
        verdict = Verdict::DENY;
        reason = "approval id exceeds limit";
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
    // 结构化请求字段会原样进审计记录并落盘（十六进制翻倍）；无上界时一次特权调用
    // 就能写出超过段上限的单条记录，轮转后 LoadBoundary 的 64 KiB 窗口也读不回边界，
    // 下次启动会把审计链判为损坏而全量 fail-closed。这里与灵台任务/代理上界对齐。
    constexpr size_t kMaxStructuredSubjectBytes = 128;
    constexpr size_t kMaxStructuredTaskIdBytes = 128;
    constexpr size_t kMaxStructuredActionBytes = 128;
    constexpr size_t kMaxStructuredResourceBytes = 512;
    if (subject.empty() || taskId.empty() || action.empty() || resource.empty() ||
        subject.size() > kMaxStructuredSubjectBytes ||
        taskId.size() > kMaxStructuredTaskIdBytes ||
        action.size() > kMaxStructuredActionBytes ||
        resource.size() > kMaxStructuredResourceBytes ||
        approvalId.size() > kMaxApprovalIdBytes ||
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
        // 自动放行的动作不会消费审批凭证：调用方若仍携带非空 approvalId（伪造、过期
        // 或上一次请求遗留），不能把它当成“持凭证消费后的 ALLOW”。旧行为直接忽略
        // approvalId 返回 ALLOW，服务层据此把任务从 pending_approval 改成 approved，
        // 清掉 PENDING 锁后可绕过审批直接 BeginDispatch。这里 fail-closed 拒绝。
        if (!approvalId.empty()) {
            PolicyDecision notApplicable;
            notApplicable.verdict = Verdict::DENY;
            notApplicable.policyId = "policy.approval.not_applicable";
            notApplicable.reason = "approval id supplied but action does not require approval";
            AppendAudit(request, notApplicable);
            verdict = Verdict::DENY;
            reason = notApplicable.reason;
            return true;
        }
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
            RecordExpiredLocked(it->first);
            it = pendingApprovals_.erase(it);
        } else {
            ++it;
        }
    }
}

void LegacyPreAuthorizeBridge::RecordExpiredLocked(const std::string& approvalId)
{
    if (approvalId.empty()) {
        return;
    }
    expiredApprovals_.emplace_back(approvalId, static_cast<int64_t>(std::time(nullptr)));
    while (expiredApprovals_.size() > kMaxExpiredTombstones) {
        expiredApprovals_.pop_front();
    }
}

bool LegacyPreAuthorizeBridge::KnownExpiredLocked(const std::string& approvalId) const
{
    for (const auto& item : expiredApprovals_) {
        if (item.first == approvalId) {
            return true;
        }
    }
    return false;
}

void LegacyPreAuthorizeBridge::ConfigureApprovalTtl(int64_t seconds)
{
    // 夹到 [1, 86400]：0 或负数会让新凭证立即过期（等于把审批功能关掉），
    // 超过一天则让“一次性凭证”长期悬空，都不该由配置随手设出来。
    if (seconds < 1) {
        seconds = 1;
    } else if (seconds > 86400) {
        seconds = 86400;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    approvalTtlSeconds_ = seconds;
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
    if (record.size() > MAX_LEGACY_AUDIT_SIZE) {
        // 旧实现是静默截断：两条只有 1024 字节之后不同的记录会变成同一条，
        // 攻击者可以把真正的载荷藏在截断点之后，审计无法区分（CR-017）。
        // 这里改成直接拒绝，由服务层返回参数错误。
        return false;
    }

    std::lock_guard<std::mutex> lock(mutex_);
    const AuditLane lane = AuditLaneForUid(callerUid);
    // 非受信面按 uid 配额，防止单进程刷满；system 道与 root 道不限额（受信管理面）。
    if (lane == AuditLane::UNTRUSTED &&
        !auditLimiter_.Allow(callerUid, static_cast<int64_t>(std::time(nullptr)))) {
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
    audit.resource = record;
    audit.argsDigest = "sha256:" + Sha256Hex(record);
    audit.provenance = "legacy.ipc";
    audit.dataLabels = "public";
    audit.decision = "recorded";
    audit.policyId = "legacy.audit";
    audit.approvalId = "";
    std::string hash;
    AuditChain& chain = lane == AuditLane::ROOT ? rootChain_ :
        (lane == AuditLane::SYSTEM ? trustedChain_ : auditChain_);
    AuditLog& log = lane == AuditLane::ROOT ? rootLog_ :
        (lane == AuditLane::SYSTEM ? trustedLog_ : auditLog_);
    if (!chain.Append(std::move(audit), hash)) {
        return false;
    }
    if (log.IsOpen() && !chain.Records().empty()) {
        std::string logReason;
        if (!log.Append(chain.Records().back(), logReason)) {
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
    trustedLog_.SetMaxBytes(maxBytes);
    rootLog_.SetMaxBytes(maxBytes);
}

bool LegacyPreAuthorizeBridge::VerifyAudit(std::string& reason) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    std::string untrustedReason;
    if (!auditChain_.Verify(untrustedReason)) {
        reason = "untrusted lane: " + untrustedReason;
        return false;
    }
    std::string trustedReason;
    if (!trustedChain_.Verify(trustedReason)) {
        reason = "system lane: " + trustedReason;
        return false;
    }
    std::string rootReason;
    if (!rootChain_.Verify(rootReason)) {
        reason = "root lane: " + rootReason;
        return false;
    }
    reason = "all lanes verified";
    return true;
}

std::vector<std::string> LegacyPreAuthorizeBridge::AuditTail(size_t limit) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<std::string> lines;
    if (limit == 0) {
        return lines;
    }
    struct TailEntry {
        const AuditRecord* record;
        std::string lane;
    };
    // 三道各自只取尾部 limit 条，再按时间合并；各道 seq 各自从 0 起，不能拿来互比。
    std::vector<TailEntry> merged;
    merged.reserve(limit * 3);
    auto collect = [&merged](const std::vector<AuditRecord>& records, const char* lane,
                             size_t want) {
        const size_t begin = records.size() > want ? records.size() - want : 0;
        for (size_t i = begin; i < records.size(); ++i) {
            merged.push_back(TailEntry{&records[i], lane});
        }
    };
    collect(auditChain_.Records(), "untrusted", limit);
    collect(trustedChain_.Records(), "system", limit);
    collect(rootChain_.Records(), "root", limit);
    std::stable_sort(merged.begin(), merged.end(), [](const TailEntry& left, const TailEntry& right) {
        if (left.record->timestamp != right.record->timestamp) {
            return left.record->timestamp < right.record->timestamp;
        }
        return left.lane < right.lane;
    });
    const size_t begin = merged.size() > limit ? merged.size() - limit : 0;
    lines.reserve(merged.size() - begin);
    for (size_t i = begin; i < merged.size(); ++i) {
        const AuditRecord& record = *merged[i].record;
        // 只给哈希前缀：完整哈希留给 VerifyAudit，尾读是取证概览而不是校验接口。
        // 带上 seq 与 lane：前者证明链真的回放了，后者证明记录进了哪条道。
        const std::string hashPrefix = record.hash.size() > 16 ? record.hash.substr(0, 16) :
            record.hash;
        lines.push_back(std::to_string(record.seq) + " " + SanitizeAuditTailField(hashPrefix) +
            " " + SanitizeAuditTailField(record.decision) + " " + merged[i].lane + " " +
            SanitizeAuditTailField(record.resource));
    }
    return lines;
}

void LegacyPreAuthorizeBridge::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    policy_.ResetTaskState();
    approvalStore_.Reset();
    auditChain_.Clear();
    trustedChain_.Clear();
    rootChain_.Clear();
    pendingApprovals_.clear();
    expiredApprovals_.clear();
    auditLog_.Close();
    trustedLog_.Close();
    rootLog_.Close();
    auditLimiter_.Reset();
    auditFaulty_ = false;
    requestSeq_ = 0;
}

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS
