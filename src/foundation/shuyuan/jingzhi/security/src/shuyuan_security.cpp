/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_security.h"

#include <algorithm>
#include <cctype>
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
    return VerifyRecords(records_, reason);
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
}

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS
