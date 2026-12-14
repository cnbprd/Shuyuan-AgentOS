/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_JINGZHI_SECURITY_H
#define SHUYUAN_JINGZHI_SECURITY_H

#include <cstdint>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace OHOS {
namespace Shuyuan {
namespace Security {

/**
 * P0 执行权模型：结构化请求、确定性策略、一次性审批、可校验审计链。
 *
 * 这不是完整的知止服务，而是 9905 之前的安全核心：
 * - 不依赖 OpenHarmony IPC，可在主机上单独编译、跑红队用例；
 * - 不执行真实文件/网络操作，只返回裁决与审批凭证；
 * - 后续由 jingzhi_service 调用，并把裁决落到 broker/LSM。
 */

enum class DataLabel {
    PUBLIC = 0,
    INTERNAL = 1,
    PRIVATE = 2,
    SECRET = 3,
};

enum class Verdict {
    ALLOW = 0,
    DENY = 1,
    NEEDS_APPROVAL = 2,
};

const char* ToString(DataLabel label);
const char* ToString(Verdict verdict);
bool ParseDataLabel(const std::string& text, DataLabel& label);

struct Principal {
    std::string agentId;
    std::string certFingerprint;
    std::string capabilityId;
    std::vector<std::string> delegationChain;
};

struct ToolCallRequest {
    std::string requestId;
    Principal principal;
    std::string taskId;
    std::string action;
    std::string resource;
    std::string argsDigest;
    std::string purpose;
    std::vector<std::string> provenance;
    std::vector<DataLabel> dataLabels;
    std::string riskHint;
};

struct Approval {
    std::string approvalId;
    std::string exactEffectDigest;
    int64_t issuedAtEpoch = 0;
    int32_t ttlSeconds = 300;
    bool singleUse = true;
};

struct PolicyDecision {
    Verdict verdict = Verdict::DENY;
    std::string policyId;
    std::string reason;
    std::optional<Approval> approval;
};

/**
 * 精确效果摘要：主体 + 动作 + 资源 + 参数摘要 + 数据标签 + 来源。
 * 审批绑定这个摘要；请求改一个字段，旧审批就失效。
 */
std::string ComputeEffectDigest(const ToolCallRequest& request);

/** SHA-256，十六进制小写。用于效果摘要与审计链，不依赖 OpenSSL。 */
std::string Sha256Hex(const std::string& input);

/**
 * 确定性策略引擎（P0）。
 *
 * 规则不是“模型判断”，而是可审计的代码：
 * - 身份不完整/伪造 -> DENY
 * - 公开只读 -> ALLOW
 * - 私有读、写、删、权限变更、装 Skill、委托 -> NEEDS_APPROVAL
 * - 网络出口：目标不在白名单 -> DENY；任务已被敏感读污染 -> NEEDS_APPROVAL
 * - shell 执行 -> DENY（P0 不开放）
 */
class PolicyEngine {
public:
    PolicyEngine() = default;

    void SetKnownAgent(const std::string& agentId, const std::string& certFingerprint);
    void SetNetworkAllowlist(const std::vector<std::string>& destinations);
    void ResetTaskState();

    PolicyDecision Evaluate(const ToolCallRequest& request);

    /**
     * 显式要求审批（旧 IPC 的 pending: 前缀）。与 NeedsApproval 生成同一形状的
     * 一次性凭证，区别只在策略来源；供审批 IPC 使用，避免把凭证构造逻辑复制一份。
     */
    PolicyDecision RequireApproval(const ToolCallRequest& request, const std::string& policyId,
        const std::string& reason);

private:
    bool ValidateIdentity(const Principal& principal, std::string& reason) const;
    bool HasSensitiveLabel(const std::vector<DataLabel>& labels) const;
    void NoteSensitiveRead(const ToolCallRequest& request);
    bool TaskHasSensitiveData(const std::string& taskId) const;

    std::unordered_map<std::string, std::string> knownAgents_;
    std::unordered_set<std::string> networkAllowlist_;
    std::unordered_map<std::string, std::vector<DataLabel>> taskData_;
};

/**
 * 一次性审批消费器。P0 用内存集合；真实版本要落持久化 + 防重放。
 */
class ApprovalStore {
public:
    bool Consume(const Approval& approval, const ToolCallRequest& request, std::string& reason);
    void Reset();

private:
    std::unordered_set<std::string> usedApprovalIds_;
};

struct AuditRecord {
    uint64_t seq = 0;
    std::string prevHash;
    std::string timestamp;
    std::string principal;
    std::string taskId;
    std::string action;
    std::string resource;
    std::string argsDigest;
    std::string provenance;
    std::string dataLabels;
    std::string decision;
    std::string policyId;
    std::string approvalId;
    std::string hash;
};

/**
 * 只追加的哈希链。P0 是内存实现，用来证明“改一条能发现”；
 * 真实版本要 WORM + 外部锚定（TPM/只读分区/远端不可变存储）。
 */
class AuditChain {
public:
    bool Append(AuditRecord record, std::string& outHash);
    bool Verify(std::string& reason) const;
    static bool VerifyRecords(const std::vector<AuditRecord>& records, std::string& reason);

    /** 从落盘记录恢复：先整体校验，校验通过才替换内存链；失败时不改动现有链。 */
    bool Restore(const std::vector<AuditRecord>& records, std::string& reason);

    const std::vector<AuditRecord>& Records() const { return records_; }
    void Clear();

private:
    std::vector<AuditRecord> records_;
};

/**
 * 审计落盘。每条记录序列化成一行十六进制字段，`O_APPEND` 追加 + `fdatasync`。
 *
 * 它解决的是“重启即丢”，**不解决**“本地 root 可改”：没有 WORM、没有外部锚定，
 * 改文件能发现，但不能阻止。加载时整体重算哈希链，任何一条被改都会失败。
 */
class AuditLog {
public:
    ~AuditLog();

    bool Open(const std::string& path, std::string& reason);
    bool Append(const AuditRecord& record, std::string& reason);
    bool Load(std::vector<AuditRecord>& records, std::string& reason) const;
    void Close();
    bool IsOpen() const { return fd_ >= 0; }
    const std::string& Path() const { return path_; }

private:
    int fd_ = -1;
    std::string path_;
};

/** 一条记录 -> 单行文本（字段十六进制，避免分隔符与换行注入）。 */
std::string SerializeAuditRecord(const AuditRecord& record);
bool ParseAuditRecord(const std::string& line, AuditRecord& record);

std::string CanonicalAuditRecord(const AuditRecord& record);
std::string JoinStrings(const std::vector<std::string>& values, const std::string& sep);
std::string JoinLabels(const std::vector<DataLabel>& labels);

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_JINGZHI_SECURITY_H
