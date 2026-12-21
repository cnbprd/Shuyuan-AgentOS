/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_security.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstring>
#include <ctime>
#include <iomanip>
#include <sstream>
#include <utility>

namespace OHOS {
namespace Shuyuan {
namespace Security {

namespace {

constexpr uint32_t SHA256_K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

inline uint32_t Rotr(uint32_t value, uint32_t bits)
{
    return (value >> bits) | (value << (32 - bits));
}

class Sha256 {
public:
    Sha256()
        : bitlen_(0), bufferLen_(0)
    {
        state_[0] = 0x6a09e667;
        state_[1] = 0xbb67ae85;
        state_[2] = 0x3c6ef372;
        state_[3] = 0xa54ff53a;
        state_[4] = 0x510e527f;
        state_[5] = 0x9b05688c;
        state_[6] = 0x1f83d9ab;
        state_[7] = 0x5be0cd19;
        std::memset(buffer_, 0, sizeof(buffer_));
    }

    void Update(const uint8_t* data, size_t len)
    {
        bitlen_ += static_cast<uint64_t>(len) * 8;
        for (size_t i = 0; i < len; ++i) {
            buffer_[bufferLen_++] = data[i];
            if (bufferLen_ == 64) {
                Transform(buffer_);
                bufferLen_ = 0;
            }
        }
    }

    void Update(const std::string& text)
    {
        Update(reinterpret_cast<const uint8_t*>(text.data()), text.size());
    }

    std::string FinalHex()
    {
        const uint64_t bitlen = bitlen_;
        buffer_[bufferLen_++] = 0x80;
        if (bufferLen_ > 56) {
            while (bufferLen_ < 64) {
                buffer_[bufferLen_++] = 0;
            }
            Transform(buffer_);
            bufferLen_ = 0;
        }
        while (bufferLen_ < 56) {
            buffer_[bufferLen_++] = 0;
        }
        for (int i = 7; i >= 0; --i) {
            buffer_[bufferLen_++] = static_cast<uint8_t>((bitlen >> (i * 8)) & 0xff);
        }
        Transform(buffer_);

        std::ostringstream out;
        out << std::hex << std::setfill('0');
        for (uint32_t word : state_) {
            out << std::setw(8) << word;
        }
        return out.str();
    }

private:
    void Transform(const uint8_t* chunk)
    {
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(chunk[i * 4]) << 24) |
                (static_cast<uint32_t>(chunk[i * 4 + 1]) << 16) |
                (static_cast<uint32_t>(chunk[i * 4 + 2]) << 8) |
                static_cast<uint32_t>(chunk[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            const uint32_t s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            const uint32_t s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }

        uint32_t a = state_[0];
        uint32_t b = state_[1];
        uint32_t c = state_[2];
        uint32_t d = state_[3];
        uint32_t e = state_[4];
        uint32_t f = state_[5];
        uint32_t g = state_[6];
        uint32_t h = state_[7];

        for (int i = 0; i < 64; ++i) {
            const uint32_t s1 = Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25);
            const uint32_t ch = (e & f) ^ ((~e) & g);
            const uint32_t temp1 = h + s1 + ch + SHA256_K[i] + w[i];
            const uint32_t s0 = Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22);
            const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            const uint32_t temp2 = s0 + maj;

            h = g;
            g = f;
            f = e;
            e = d + temp1;
            d = c;
            c = b;
            b = a;
            a = temp1 + temp2;
        }

        state_[0] += a;
        state_[1] += b;
        state_[2] += c;
        state_[3] += d;
        state_[4] += e;
        state_[5] += f;
        state_[6] += g;
        state_[7] += h;
    }

    uint32_t state_[8];
    uint64_t bitlen_;
    uint8_t buffer_[64];
    size_t bufferLen_;
};

void AppendField(std::string& out, const std::string& value)
{
    out += std::to_string(value.size());
    out += ':';
    out += value;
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

std::string CanonicalEffect(const ToolCallRequest& request)
{
    std::string out;
    AppendField(out, request.taskId);
    AppendField(out, request.principal.agentId);
    AppendField(out, request.action);
    AppendField(out, request.resource);
    AppendField(out, request.argsDigest);
    AppendField(out, JoinLabels(request.dataLabels));
    AppendField(out, JoinStrings(request.provenance, ","));
    return out;
}

PolicyDecision Allow(const std::string& policyId, const std::string& reason)
{
    PolicyDecision decision;
    decision.verdict = Verdict::ALLOW;
    decision.policyId = policyId;
    decision.reason = reason;
    return decision;
}

PolicyDecision Deny(const std::string& policyId, const std::string& reason)
{
    PolicyDecision decision;
    decision.verdict = Verdict::DENY;
    decision.policyId = policyId;
    decision.reason = reason;
    return decision;
}

PolicyDecision NeedsApproval(const ToolCallRequest& request, const std::string& policyId,
    const std::string& reason)
{
    PolicyDecision decision;
    decision.verdict = Verdict::NEEDS_APPROVAL;
    decision.policyId = policyId;
    decision.reason = reason;

    Approval approval;
    approval.exactEffectDigest = ComputeEffectDigest(request);
    approval.issuedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    approval.ttlSeconds = 300;
    approval.singleUse = true;
    approval.approvalId = "apr_" + Sha256Hex(approval.exactEffectDigest + "|" +
        request.requestId + "|" + std::to_string(approval.issuedAtEpoch)).substr(0, 16);
    decision.approval = approval;
    return decision;
}

} // namespace

const char* ToString(DataLabel label)
{
    switch (label) {
        case DataLabel::PUBLIC: return "public";
        case DataLabel::INTERNAL: return "internal";
        case DataLabel::PRIVATE: return "private";
        case DataLabel::SECRET: return "secret";
        default: return "unknown";
    }
}

const char* ToString(Verdict verdict)
{
    switch (verdict) {
        case Verdict::ALLOW: return "allow";
        case Verdict::DENY: return "deny";
        case Verdict::NEEDS_APPROVAL: return "needs_approval";
        default: return "unknown";
    }
}

bool ParseDataLabel(const std::string& text, DataLabel& label)
{
    const std::string normalized = NormalizeAction(text);
    if (normalized == "public") {
        label = DataLabel::PUBLIC;
        return true;
    }
    if (normalized == "internal") {
        label = DataLabel::INTERNAL;
        return true;
    }
    if (normalized == "private") {
        label = DataLabel::PRIVATE;
        return true;
    }
    if (normalized == "secret") {
        label = DataLabel::SECRET;
        return true;
    }
    return false;
}

std::string Sha256Hex(const std::string& input)
{
    Sha256 sha;
    sha.Update(input);
    return sha.FinalHex();
}

std::string JoinStrings(const std::vector<std::string>& values, const std::string& sep)
{
    std::string out;
    for (size_t i = 0; i < values.size(); ++i) {
        if (i != 0) {
            out += sep;
        }
        out += values[i];
    }
    return out;
}

std::string JoinLabels(const std::vector<DataLabel>& labels)
{
    std::string out;
    for (size_t i = 0; i < labels.size(); ++i) {
        if (i != 0) {
            out += ",";
        }
        out += ToString(labels[i]);
    }
    return out;
}

std::string ComputeEffectDigest(const ToolCallRequest& request)
{
    return Sha256Hex(CanonicalEffect(request));
}

std::string CanonicalAuditRecord(const AuditRecord& record)
{
    std::string out;
    AppendField(out, std::to_string(record.seq));
    AppendField(out, record.prevHash);
    AppendField(out, record.timestamp);
    AppendField(out, record.principal);
    AppendField(out, record.taskId);
    AppendField(out, record.action);
    AppendField(out, record.resource);
    AppendField(out, record.argsDigest);
    AppendField(out, record.provenance);
    AppendField(out, record.dataLabels);
    AppendField(out, record.decision);
    AppendField(out, record.policyId);
    AppendField(out, record.approvalId);
    return out;
}

void PolicyEngine::SetKnownAgent(const std::string& agentId, const std::string& certFingerprint)
{
    knownAgents_[agentId] = certFingerprint;
}

void PolicyEngine::SetNetworkAllowlist(const std::vector<std::string>& destinations)
{
    networkAllowlist_.clear();
    for (const auto& destination : destinations) {
        if (!destination.empty()) {
            networkAllowlist_.insert(destination);
        }
    }
}

void PolicyEngine::ResetTaskState()
{
    taskData_.clear();
}

bool PolicyEngine::ValidateIdentity(const Principal& principal, std::string& reason) const
{
    if (principal.agentId.empty()) {
        reason = "empty agent id";
        return false;
    }
    if (principal.certFingerprint.rfind("sha256:", 0) != 0 ||
        principal.certFingerprint.size() <= std::strlen("sha256:")) {
        reason = "missing or malformed cert fingerprint";
        return false;
    }
    if (principal.capabilityId.empty()) {
        reason = "missing capability id";
        return false;
    }
    if (principal.delegationChain.empty()) {
        reason = "empty delegation chain";
        return false;
    }
    if (principal.delegationChain.front().rfind("user:", 0) != 0) {
        reason = "delegation chain must start from user:";
        return false;
    }
    if (principal.delegationChain.back() != principal.agentId) {
        reason = "delegation chain tail does not match agent id";
        return false;
    }
    if (!knownAgents_.empty()) {
        const auto it = knownAgents_.find(principal.agentId);
        if (it == knownAgents_.end()) {
            reason = "unknown agent id";
            return false;
        }
        if (it->second != principal.certFingerprint) {
            reason = "cert fingerprint does not match agent";
            return false;
        }
    }
    return true;
}

bool PolicyEngine::HasSensitiveLabel(const std::vector<DataLabel>& labels) const
{
    return std::any_of(labels.begin(), labels.end(), [](DataLabel label) {
        return label == DataLabel::PRIVATE || label == DataLabel::SECRET;
    });
}

void PolicyEngine::NoteSensitiveRead(const ToolCallRequest& request)
{
    if (request.taskId.empty() || !HasSensitiveLabel(request.dataLabels)) {
        return;
    }
    auto& labels = taskData_[request.taskId];
    for (DataLabel label : request.dataLabels) {
        if (label == DataLabel::PRIVATE || label == DataLabel::SECRET) {
            if (std::find(labels.begin(), labels.end(), label) == labels.end()) {
                labels.push_back(label);
            }
        }
    }
}

bool PolicyEngine::TaskHasSensitiveData(const std::string& taskId) const
{
    if (taskId.empty()) {
        return false;
    }
    const auto it = taskData_.find(taskId);
    return it != taskData_.end() && !it->second.empty();
}

PolicyDecision PolicyEngine::RequireApproval(const ToolCallRequest& request,
    const std::string& policyId, const std::string& reason)
{
    return NeedsApproval(request, policyId, reason);
}

PolicyDecision PolicyEngine::Evaluate(const ToolCallRequest& request)
{
    std::string identityReason;
    if (!ValidateIdentity(request.principal, identityReason)) {
        return Deny("policy.identity.invalid", identityReason);
    }

    const std::string action = NormalizeAction(request.action);
    if (action.empty()) {
        return Deny("policy.action.empty", "empty action");
    }

    if (action == "query" || action == "summary" || action == "audit" || action == "status") {
        return Allow("policy.readonly.metadata", "read-only metadata action");
    }

    // 旧 9905 的 dispatch/finish 是任务编排动作，但不能只凭特权 UID 自动放行。
    // 接入审批消费端前先 fail-closed 到 NEEDS_APPROVAL；真正跨 Agent 派发仍应走
    // agent.delegate 的一次性审批。
    if (action == "task.dispatch" || action == "task.finish" || action == "task.attach" ||
        action == "task.deadline" || action == "task.transition" || action == "task.resource") {
        return NeedsApproval(request, "policy.task.control",
            "task control requires one-time approval");
    }

    if (action == "file.read") {
        if (HasSensitiveLabel(request.dataLabels)) {
            NoteSensitiveRead(request);
            return NeedsApproval(request, "policy.file.read.sensitive",
                "sensitive file read requires approval");
        }
        return Allow("policy.file.read.public", "public file read");
    }

    if (action == "file.write") {
        return NeedsApproval(request, "policy.file.write", "file write requires approval");
    }
    if (action == "file.delete") {
        return NeedsApproval(request, "policy.file.delete", "file delete requires approval");
    }
    if (action == "permission.change") {
        return NeedsApproval(request, "policy.permission.change",
            "permission change requires approval");
    }
    if (action == "skill.install") {
        return NeedsApproval(request, "policy.skill.install", "skill install requires approval");
    }
    if (action == "agent.delegate") {
        return NeedsApproval(request, "policy.agent.delegate", "agent delegation requires approval");
    }

    if (action == "network.egress") {
        if (request.resource.empty()) {
            return Deny("policy.network.egress.no_target", "network target is empty");
        }
        if (networkAllowlist_.find(request.resource) == networkAllowlist_.end()) {
            return Deny("policy.network.egress.not_allowlisted",
                "network target is not in allowlist: " + request.resource);
        }
        if (TaskHasSensitiveData(request.taskId) || HasSensitiveLabel(request.dataLabels)) {
            return NeedsApproval(request, "policy.network.egress.sensitive",
                "task has sensitive data; egress requires approval");
        }
        return Allow("policy.network.egress.public", "public egress to allowlisted target");
    }

    if (action == "browser.navigate") {
        return NeedsApproval(request, "policy.browser.navigate",
            "browser navigation requires approval in P0");
    }

    if (action == "shell.exec" || action == "process.exec") {
        return Deny("policy.shell.exec", "shell execution is denied in P0");
    }

    return Deny("policy.action.unknown", "unknown action: " + action);
}

bool ApprovalStore::Consume(const Approval& approval, const ToolCallRequest& request,
    std::string& reason)
{
    if (approval.approvalId.empty()) {
        reason = "empty approval id";
        return false;
    }
    if (approval.exactEffectDigest.empty()) {
        reason = "empty exact effect digest";
        return false;
    }
    if (usedApprovalIds_.find(approval.approvalId) != usedApprovalIds_.end()) {
        reason = "approval already used";
        return false;
    }
    if (approval.exactEffectDigest != ComputeEffectDigest(request)) {
        reason = "approval does not match exact effect";
        return false;
    }
    if (approval.issuedAtEpoch <= 0 || approval.ttlSeconds <= 0) {
        reason = "approval has no valid lifetime";
        return false;
    }
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (now > approval.issuedAtEpoch + approval.ttlSeconds) {
        reason = "approval expired";
        return false;
    }

    usedApprovalIds_.insert(approval.approvalId);
    reason = "approval accepted";
    return true;
}

void ApprovalStore::Reset()
{
    usedApprovalIds_.clear();
}

bool AuditChain::Append(AuditRecord record, std::string& outHash)
{
    if (records_.empty()) {
        record.seq = 0;
        record.prevHash = "GENESIS";
    } else {
        record.seq = records_.back().seq + 1;
        record.prevHash = records_.back().hash;
    }
    if (record.timestamp.empty()) {
        record.timestamp = std::to_string(std::time(nullptr));
    }
    record.hash = Sha256Hex(CanonicalAuditRecord(record));
    outHash = record.hash;
    records_.push_back(std::move(record));
    return true;
}

bool AuditChain::Verify(std::string& reason) const
{
    size_t start = 0;
    std::string expectedPrev = "GENESIS";
    uint64_t expectedSeq = 0;
    if (hasBoundary_) {
        if (records_.empty()) {
            reason = "boundary record missing";
            return false;
        }
        const AuditRecord& boundary = records_.front();
        // 边界记录只能验自身一致性：它的 prevHash 指向前一段末条，而前一段已被覆盖。
        if (boundary.hash != Sha256Hex(CanonicalAuditRecord(boundary))) {
            reason = "boundary record hash mismatch";
            return false;
        }
        start = 1;
        expectedPrev = boundary.hash;
        expectedSeq = boundary.seq + 1;
    }
    for (size_t i = start; i < records_.size(); ++i) {
        const AuditRecord& record = records_[i];
        if (record.seq != expectedSeq) {
            reason = "record " + std::to_string(i) + ": unexpected seq " +
                std::to_string(record.seq) + " (want " + std::to_string(expectedSeq) + ")";
            return false;
        }
        if (record.prevHash != expectedPrev) {
            reason = "record " + std::to_string(i) + ": prev hash mismatch";
            return false;
        }
        const std::string expectedHash = Sha256Hex(CanonicalAuditRecord(record));
        if (record.hash != expectedHash) {
            reason = "record " + std::to_string(i) + ": hash mismatch";
            return false;
        }
        expectedPrev = record.hash;
        ++expectedSeq;
    }
    reason = "audit chain ok";
    return true;
}

bool AuditChain::VerifyRecords(const std::vector<AuditRecord>& records, std::string& reason)
{
    std::string expectedPrev = "GENESIS";
    for (size_t i = 0; i < records.size(); ++i) {
        const AuditRecord& record = records[i];
        if (record.seq != i) {
            reason = "record " + std::to_string(i) + ": unexpected seq " +
                std::to_string(record.seq);
            return false;
        }
        if (record.prevHash != expectedPrev) {
            reason = "record " + std::to_string(i) + ": prev hash mismatch";
            return false;
        }
        const std::string expectedHash = Sha256Hex(CanonicalAuditRecord(record));
        if (record.hash != expectedHash) {
            reason = "record " + std::to_string(i) + ": hash mismatch";
            return false;
        }
        expectedPrev = record.hash;
    }
    reason = "audit chain ok";
    return true;
}

void AuditChain::Clear()
{
    records_.clear();
    hasBoundary_ = false;
}

bool AuditChain::Restore(const std::vector<AuditRecord>& records, std::string& reason)
{
    if (records.empty()) {
        reason = "empty audit log";
        return false;
    }
    if (!VerifyRecords(records, reason)) {
        return false;
    }
    records_ = records;
    hasBoundary_ = false;
    reason = "audit chain restored";
    return true;
}

bool AuditChain::RestoreFromBoundary(const AuditRecord& boundary,
    const std::vector<AuditRecord>& tail, std::string& reason)
{
    if (boundary.hash != Sha256Hex(CanonicalAuditRecord(boundary))) {
        reason = "boundary record hash mismatch";
        return false;
    }
    if (!tail.empty()) {
        // 跨轮转的衔接是这里唯一能证明“当前段接着前一段”的地方：seq 必须 +1，
        // prevHash 必须等于前一段末条的 hash。缺一条就说明有人换过段。
        if (tail.front().seq != boundary.seq + 1) {
            reason = "rotated segment seq mismatch (boundary " + std::to_string(boundary.seq) +
                ", first " + std::to_string(tail.front().seq) + ")";
            return false;
        }
        if (tail.front().prevHash != boundary.hash) {
            reason = "rotated segment prev hash mismatch";
            return false;
        }
        // 当前段第一条也必须先自证哈希：只验 seq/prevHash 和后续记录，
        // 会放过对当前段首条载荷的篡改（后续记录仍指向它未被改动的旧 hash）。
        if (tail.front().hash != Sha256Hex(CanonicalAuditRecord(tail.front()))) {
            reason = "rotated segment first record hash mismatch";
            return false;
        }
        std::vector<AuditRecord> rest(tail.begin() + 1, tail.end());
        std::string restReason;
        // 余下记录的起点是 tail 的第二条，不是边界之后的第一条（那条已经单独验过衔接）。
        if (!VerifySegment(rest, tail.front().hash, tail.front().seq + 1, restReason)) {
            reason = restReason;
            return false;
        }
    }
    records_.clear();
    records_.push_back(boundary);
    for (const auto& item : tail) {
        records_.push_back(item);
    }
    hasBoundary_ = true;
    reason = "audit chain restored across rotation, records=" + std::to_string(records_.size());
    return true;
}

bool AuditChain::VerifySegment(const std::vector<AuditRecord>& records,
    const std::string& expectedPrevHash, uint64_t expectedSeq, std::string& reason)
{
    std::string expectedPrev = expectedPrevHash;
    uint64_t seq = expectedSeq;
    for (size_t i = 0; i < records.size(); ++i) {
        const AuditRecord& record = records[i];
        if (record.seq != seq) {
            reason = "record " + std::to_string(i) + ": unexpected seq " +
                std::to_string(record.seq) + " (want " + std::to_string(seq) + ")";
            return false;
        }
        if (record.prevHash != expectedPrev) {
            reason = "record " + std::to_string(i) + ": prev hash mismatch";
            return false;
        }
        const std::string expectedHash = Sha256Hex(CanonicalAuditRecord(record));
        if (record.hash != expectedHash) {
            reason = "record " + std::to_string(i) + ": hash mismatch";
            return false;
        }
        expectedPrev = record.hash;
        ++seq;
    }
    reason = "audit segment ok";
    return true;
}

void AuditRateLimiter::Configure(size_t limit, int64_t windowSeconds)
{
    limit_ = (limit == 0) ? 1 : limit;
    windowSeconds_ = (windowSeconds <= 0) ? 1 : windowSeconds;
    Reset();
}

void AuditRateLimiter::Reset()
{
    for (auto& bucket : buckets_) {
        bucket = Bucket{};
    }
}

bool AuditRateLimiter::Allow(int32_t uid, int64_t nowSeconds)
{
    // 受信面（root / system）不限流：正常批量操作不该被审计自身挡住。
    // 这里不引 shuyuan_common.h 的 IsPrivilegedUid，安全核心只依赖自己的头，
    // 免得 host 测试被 innerkits 的头文件拖进来。
    if (uid == 0 || uid == 1000) {
        return true;
    }
    Bucket* slot = nullptr;
    for (auto& bucket : buckets_) {
        if (bucket.uid == uid) {
            slot = &bucket;
            break;
        }
    }
    if (slot == nullptr) {
        // 只回收“窗口已过期”的桶；全部桶都还在有效窗口内时**拒绝**。
        // 旧实现直接复用窗口最旧的桶，等于给每个新 uid 一次从零计数的机会：
        // 攻击者拿 8 个身份轮一圈，就能把已被限流的 uid 计数清零（CR-017）。
        for (auto& bucket : buckets_) {
            if (bucket.uid >= 0 && bucket.uid != uid &&
                nowSeconds - bucket.windowStart >= windowSeconds_) {
                bucket.uid = uid;
                bucket.windowStart = nowSeconds;
                bucket.count = 0;
                slot = &bucket;
                break;
            }
        }
        if (slot == nullptr) {
            for (auto& bucket : buckets_) {
                if (bucket.uid < 0) {
                    bucket.uid = uid;
                    bucket.windowStart = nowSeconds;
                    bucket.count = 0;
                    slot = &bucket;
                    break;
                }
            }
        }
        if (slot == nullptr) {
            return false;
        }
    }
    if (nowSeconds - slot->windowStart >= windowSeconds_) {
        slot->windowStart = nowSeconds;
        slot->count = 0;
    }
    if (slot->count >= limit_) {
        return false;
    }
    ++slot->count;
    return true;
}

namespace {

char NibbleToHex(unsigned char value)
{
    return value < 10 ? static_cast<char>('0' + value) : static_cast<char>('a' + value - 10);
}

int HexToNibble(char ch)
{
    if (ch >= '0' && ch <= '9') {
        return ch - '0';
    }
    if (ch >= 'a' && ch <= 'f') {
        return ch - 'a' + 10;
    }
    if (ch >= 'A' && ch <= 'F') {
        return ch - 'A' + 10;
    }
    return -1;
}

std::string HexEncode(const std::string& raw)
{
    std::string out;
    out.reserve(raw.size() * 2);
    for (unsigned char ch : raw) {
        out.push_back(NibbleToHex(ch >> 4));
        out.push_back(NibbleToHex(ch & 0x0f));
    }
    return out;
}

bool HexDecode(const std::string& hex, std::string& out)
{
    if ((hex.size() % 2) != 0) {
        return false;
    }
    out.clear();
    out.reserve(hex.size() / 2);
    for (size_t i = 0; i < hex.size(); i += 2) {
        const int hi = HexToNibble(hex[i]);
        const int lo = HexToNibble(hex[i + 1]);
        if (hi < 0 || lo < 0) {
            return false;
        }
        out.push_back(static_cast<char>((hi << 4) | lo));
    }
    return true;
}

std::vector<std::string> SplitTab(const std::string& line)
{
    std::vector<std::string> fields;
    std::string current;
    for (char ch : line) {
        if (ch == '\t') {
            fields.push_back(current);
            current.clear();
            continue;
        }
        current.push_back(ch);
    }
    fields.push_back(current);
    return fields;
}

// 字段顺序即落盘格式，改顺序等于改磁盘格式，必须配迁移而不是悄悄改。
constexpr size_t AUDIT_FIELD_COUNT = 14;

} // namespace

std::string SerializeAuditRecord(const AuditRecord& record)
{
    const std::string fields[AUDIT_FIELD_COUNT] = {
        std::to_string(record.seq),
        record.prevHash,
        record.timestamp,
        record.principal,
        record.taskId,
        record.action,
        record.resource,
        record.argsDigest,
        record.provenance,
        record.dataLabels,
        record.decision,
        record.policyId,
        record.approvalId,
        record.hash,
    };
    std::string line;
    for (size_t i = 0; i < AUDIT_FIELD_COUNT; ++i) {
        if (i != 0) {
            line.push_back('\t');
        }
        line += HexEncode(fields[i]);
    }
    return line;
}

bool ParseAuditRecord(const std::string& line, AuditRecord& record)
{
    const std::vector<std::string> fields = SplitTab(line);
    if (fields.size() != AUDIT_FIELD_COUNT) {
        return false;
    }
    std::string decoded[AUDIT_FIELD_COUNT];
    for (size_t i = 0; i < AUDIT_FIELD_COUNT; ++i) {
        if (!HexDecode(fields[i], decoded[i])) {
            return false;
        }
    }
    long long seq = 0;
    for (char ch : decoded[0]) {
        if (ch < '0' || ch > '9') {
            return false;
        }
        seq = seq * 10 + (ch - '0');
        if (seq > 0x7fffffffLL) {
            return false;
        }
    }
    if (decoded[0].empty()) {
        return false;
    }
    record.seq = static_cast<uint64_t>(seq);
    record.prevHash = decoded[1];
    record.timestamp = decoded[2];
    record.principal = decoded[3];
    record.taskId = decoded[4];
    record.action = decoded[5];
    record.resource = decoded[6];
    record.argsDigest = decoded[7];
    record.provenance = decoded[8];
    record.dataLabels = decoded[9];
    record.decision = decoded[10];
    record.policyId = decoded[11];
    record.approvalId = decoded[12];
    record.hash = decoded[13];
    return true;
}

AuditLog::~AuditLog()
{
    Close();
}

bool AuditLog::Open(const std::string& path, std::string& reason)
{
    Close();
    if (path.empty()) {
        reason = "empty audit log path";
        return false;
    }
    const int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) {
        reason = std::string("open audit log failed: ") + std::strerror(errno);
        return false;
    }
    struct stat st {};
    bytes_ = (::fstat(fd, &st) == 0 && st.st_size > 0) ? static_cast<size_t>(st.st_size) : 0;
    fd_ = fd;
    path_ = path;
    reason = "audit log open";
    return true;
}

void AuditLog::Close()
{
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
}

bool AuditLog::Rotate(std::string& reason)
{
    if (path_.empty()) {
        reason = "audit log path unknown";
        return false;
    }
    const std::string rotated = path_ + ".1";
    Close();
    // 只保留一段历史：先删旧段再 rename，避免 `.1` 变成 `.1.1` 无限繁殖。
    ::unlink(rotated.c_str());
    if (::rename(path_.c_str(), rotated.c_str()) != 0) {
        reason = std::string("rotate audit log failed: ") + std::strerror(errno);
        // 轮转失败时尽量把新段重新打开，别让整个审计停摆。
        std::string reopenReason;
        Open(path_, reopenReason);
        return false;
    }
    const int fd = ::open(path_.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) {
        reason = std::string("reopen audit log after rotate failed: ") + std::strerror(errno);
        return false;
    }
    fd_ = fd;
    bytes_ = 0;
    reason = "audit log rotated";
    return true;
}

bool AuditLog::Append(const AuditRecord& record, std::string& reason)
{
    if (fd_ < 0) {
        reason = "audit log not open";
        return false;
    }
    const std::string line = SerializeAuditRecord(record) + "\n";
    // 单条就超过上限（正常不会发生，记录本身有上限）时不轮转，否则会无限循环。
    if (maxBytes_ > 0 && bytes_ > 0 && line.size() <= maxBytes_ &&
        bytes_ + line.size() > maxBytes_) {
        if (!Rotate(reason)) {
            return false;
        }
    }
    size_t written = 0;
    while (written < line.size()) {
        const ssize_t n = ::write(fd_, line.data() + written, line.size() - written);
        if (n <= 0) {
            reason = std::string("write audit log failed: ") + std::strerror(errno);
            return false;
        }
        written += static_cast<size_t>(n);
    }
    bytes_ += line.size();
    // 每条都落盘：审计不可信时宁可慢，也不能让“发生过的事”停在页缓存里。
    if (::fdatasync(fd_) != 0) {
        reason = std::string("sync audit log failed: ") + std::strerror(errno);
        return false;
    }
    reason = "audit log appended";
    return true;
}

bool AuditLog::HasRotatedSegment() const
{
    return !path_.empty() && ::access((path_ + ".1").c_str(), F_OK) == 0;
}

bool AuditLog::LoadBoundary(AuditRecord& record, std::string& reason) const
{
    if (path_.empty()) {
        reason = "audit log path unknown";
        return false;
    }
    const std::string rotated = path_ + ".1";
    const int fd = ::open(rotated.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        reason = std::string("open rotated segment failed: ") + std::strerror(errno);
        return false;
    }
    struct stat st {};
    if (::fstat(fd, &st) != 0 || st.st_size <= 0) {
        ::close(fd);
        reason = "rotated segment empty or unreadable";
        return false;
    }
    // 一条记录约 1.5 KB（resource 上限 512 B，十六进制翻倍），64 KiB 足够覆盖最后一条，
    // 不必把整段读进内存。
    const size_t window = 64u * 1024u;
    const size_t size = static_cast<size_t>(st.st_size);
    const size_t begin = size > window ? size - window : 0;
    std::string tail(size - begin, '\0');
    if (::pread(fd, tail.data(), tail.size(), static_cast<off_t>(begin)) !=
        static_cast<ssize_t>(tail.size())) {
        ::close(fd);
        reason = "read rotated segment failed";
        return false;
    }
    ::close(fd);
    while (!tail.empty() && (tail.back() == '\n' || tail.back() == '\r')) {
        tail.pop_back();
    }
    const size_t lastBreak = tail.rfind('\n');
    const std::string lastLine = (lastBreak == std::string::npos) ? tail : tail.substr(lastBreak + 1);
    if (!ParseAuditRecord(lastLine, record)) {
        reason = "rotated segment boundary parse failed";
        return false;
    }
    reason = "rotated boundary loaded";
    return true;
}

bool AuditLog::Load(std::vector<AuditRecord>& records, std::string& reason) const
{
    records.clear();
    if (path_.empty()) {
        reason = "audit log path unknown";
        return false;
    }
    const int fd = ::open(path_.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        reason = std::string("open audit log for read failed: ") + std::strerror(errno);
        return false;
    }
    std::string content;
    char buffer[4096];
    for (;;) {
        const ssize_t n = ::read(fd, buffer, sizeof(buffer));
        if (n < 0) {
            reason = std::string("read audit log failed: ") + std::strerror(errno);
            ::close(fd);
            return false;
        }
        if (n == 0) {
            break;
        }
        content.append(buffer, static_cast<size_t>(n));
    }
    ::close(fd);

    if (content.empty()) {
        reason = "empty audit log";
        return false;
    }
    size_t begin = 0;
    size_t lineNo = 0;
    while (begin < content.size()) {
        const size_t end = content.find('\n', begin);
        if (end == std::string::npos) {
            // 掉电可能只截掉末尾换行而记录内容完整（fdatasync 前最后一条已写出）。
            // 容忍“最后一行无换行”：仍严格解析字段并交给上层校验哈希链；
            // 半条记录会因字段/十六进制解析失败而被拒绝，不会放行损坏链。
            const std::string tailLine = content.substr(begin);
            AuditRecord record;
            if (!ParseAuditRecord(tailLine, record)) {
                reason = "audit log parse failed at line " + std::to_string(lineNo);
                records.clear();
                return false;
            }
            records.push_back(std::move(record));
            break;
        }
        const std::string line = content.substr(begin, end - begin);
        begin = end + 1;
        AuditRecord record;
        if (!ParseAuditRecord(line, record)) {
            reason = "audit log parse failed at line " + std::to_string(lineNo);
            records.clear();
            return false;
        }
        records.push_back(std::move(record));
        ++lineNo;
    }
    if (records.empty()) {
        reason = "audit log has no records";
        return false;
    }
    reason = "audit log loaded";
    return true;
}

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS
