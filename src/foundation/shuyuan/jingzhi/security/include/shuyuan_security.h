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
    // 调用方内核 UID（由服务层按 IPCSkeleton 取值传入）。只用于审计分道与日志归属，
    // 不参与效果摘要：摘要里已有 provenance 的 uid 字段，重复进去只会让历史凭证失效。
    int32_t callerUid = -1;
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
    /** 校一段记录：从 expectedPrevHash / expectedSeq 开始逐条验 seq、prevHash、自身哈希。 */
    static bool VerifySegment(const std::vector<AuditRecord>& records,
        const std::string& expectedPrevHash, uint64_t expectedSeq, std::string& reason);

    /** 从落盘记录恢复：先整体校验，校验通过才替换内存链；失败时不改动现有链。 */
    bool Restore(const std::vector<AuditRecord>& records, std::string& reason);

    /**
     * 从“轮转边界”恢复。日志按段轮转后，当前段的第一条 `prevHash` 指向前一段的末条，
     * 而前一段已经不完整了；所以边界记录只能校验它**自身**的哈希（内部一致性），
     * 不能要求它可追溯到 GENESIS。边界之后的记录仍按 seq 连续 + prevHash 衔接逐条校验。
     */
    bool RestoreFromBoundary(const AuditRecord& boundary,
        const std::vector<AuditRecord>& tail, std::string& reason);

    bool HasBoundary() const { return hasBoundary_; }
    const std::vector<AuditRecord>& Records() const { return records_; }
    void Clear();

private:
    std::vector<AuditRecord> records_;
    bool hasBoundary_ = false;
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

    /** 单段上限：超过就轮转到 `<path>.1`（覆盖更早的段）。磁盘占用上界 = 2 × maxBytes。 */
    static constexpr size_t kDefaultMaxBytes = 4u * 1024u * 1024u;

    bool Open(const std::string& path, std::string& reason);
    bool Append(const AuditRecord& record, std::string& reason);
    bool Load(std::vector<AuditRecord>& records, std::string& reason) const;
    /** 读轮转段（`<path>.1`）的最后一条记录，作为当前段的边界锚；没有轮转段返回 false。 */
    bool LoadBoundary(AuditRecord& record, std::string& reason) const;
    bool HasRotatedSegment() const;
    std::string RotatedPath() const { return path_.empty() ? std::string() : (path_ + ".1"); }
    void Close();
    bool IsOpen() const { return fd_ >= 0; }
    const std::string& Path() const { return path_; }
    size_t MaxBytes() const { return maxBytes_; }
    /** 只给测试用：调小上限以便在少量记录内触发轮转。0 表示不轮转。 */
    void SetMaxBytes(size_t maxBytes) { maxBytes_ = maxBytes; }

private:
    bool Rotate(std::string& reason);

    int fd_ = -1;
    std::string path_;
    size_t maxBytes_ = kDefaultMaxBytes;
    size_t bytes_ = 0;   // 当前段已写字节数，Open/轮转时按实际文件大小重置
};

/**
 * 审计写入限流：按主体分桶的滑动窗口。
 *
 * 为什么要在“审计”这种只该追加的地方限流：`Audit` 对任何 uid 开放（INV-11），
 * 单个非特权进程就可以把日志刷满——既是磁盘可用性打击，也会把真正的证据挤出窗口。
 * 限流不改变“谁能写”，只限制“多快能写”。
 */
class AuditRateLimiter {
public:
    void Configure(size_t limit, int64_t windowSeconds);
    /** uid 0 / 1000 视为受信面，不限流。 */
    bool Allow(int32_t uid, int64_t nowSeconds);
    void Reset();

private:
    struct Bucket {
        int32_t uid = -1;
        int64_t windowStart = 0;
        size_t count = 0;
    };
    // 64 个桶：正常系统里 uid 数量远小于此；桶表满且没有过期窗口时**拒绝**，
    // 不再“复用窗口最旧的桶”——复用会把一个已被限流的 uid 计数清零，
    // 攻击者换 8 个身份轮一圈就能把配额重置（CR-017）。
    static constexpr size_t kBucketCount = 64;

    size_t limit_ = 60;
    int64_t windowSeconds_ = 60;
    Bucket buckets_[kBucketCount];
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
