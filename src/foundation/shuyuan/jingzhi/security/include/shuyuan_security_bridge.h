/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 9905 旧 IPC 到 P0 安全核心的过渡桥。
 *
 * 旧接口只有 subject + 字符串动作 + 调用方 UID，没有证书、委托链或结构化参数。
 * 本桥用 UID 生成“占位身份”，把旧动作映射成安全核心能理解的请求，先让 9905
 * 的放行路径真正经过 PolicyEngine，而不是继续维护两套独立策略。
 *
 * 重要：占位身份不是身份认证。真正的 Agent 身份要等 L0 证书/委托链接入后替换。
 */
#ifndef SHUYUAN_SECURITY_BRIDGE_H
#define SHUYUAN_SECURITY_BRIDGE_H

#include "shuyuan_security.h"

#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace OHOS {
namespace Shuyuan {
namespace Security {

class LegacyPreAuthorizeBridge {
public:
    /**
     * 审批确认结果。安全核心不依赖 shuyuan_common.h：错误码由服务层映射，
     * 这样核心库可以在主机上独立编译、独立做红队用例。
     */
    enum class ApprovalOutcome {
        OK = 0,
        INVALID_PARAM = 1,
        NOT_FOUND = 2,
        EXPIRED = 3,
        ALREADY_APPROVED = 4,
    };

    LegacyPreAuthorizeBridge() = default;

    /**
     * 任务属主查询回调。服务层必须注入（查灵台 9901）；返回 false 表示查询失败，
     * 安全核心按 fail-closed 处理。主机单元测试用 lambda 注入。
     */
    using TaskOwnerLookup = std::function<bool(const std::string& taskId, int32_t& ownerUid)>;
    void SetTaskOwnerLookup(TaskOwnerLookup lookup);

    /**
     * 处理旧 PreAuthorize 请求。
     * @return false 仅当 action 为空；其余情况返回裁决并由调用方映射为 VERDICT_*。
     */
    bool PreAuthorize(const std::string& subject, const std::string& action,
        int32_t callerUid, Verdict& verdict, std::string& reason);

    /**
     * 请求一次性审批：把 NEEDS_APPROVAL 裁决转成可消费凭证。
     * @return false 仅当 action 为空；其余情况返回裁决，approvalId 只在 PENDING 时非空。
     */
    bool RequestApproval(const std::string& subject, const std::string& action, int32_t callerUid,
        Verdict& verdict, std::string& approvalId, std::string& effectDigest,
        std::string& reason);

    /**
     * 审批人确认。调用方必须先确认 approverUid 是允许的审批身份
     * （本桥不判断 UID 策略，避免把服务层策略埋进安全核心）。
     */
    ApprovalOutcome Approve(const std::string& approvalId, int32_t approverUid,
        std::string& reason);

    /**
     * 带审批执行：校验效果摘要、确认状态、一次性与 TTL，通过后才返回 ALLOW。
     */
    bool PreAuthorizeWithApproval(const std::string& subject, const std::string& action,
        const std::string& approvalId, int32_t callerUid, Verdict& verdict, std::string& reason);

    /**
     * 结构化工具调用授权：把 taskId / action / resource / argsDigest / dataLabel
     * 一起绑定到审批效果摘要。空 approvalId 时评估策略并按需签发凭证；
     * 非空时消费已确认凭证。策略本身 DENY 的动作不能被凭证升级。
     */
    bool AuthorizeToolCall(const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, const std::string& argsDigest,
        int32_t dataLabel, int32_t callerUid, const std::string& approvalId,
        Verdict& verdict, std::string& issuedApprovalId, std::string& effectDigest,
        std::string& reason);

    /**
     * 旧 Audit 文本入口：包装成结构化审计记录后进入哈希链。
     * `throttled` 为真表示被审计限流挡下（调用方应按“拒绝”处理，而不是按“参数错误”）。
     */
    bool Audit(const std::string& record, bool* throttled = nullptr);

    /**
     * 打开审计落盘文件，并把已有记录校验后恢复进内存链。
     * 文件不存在视为全新设备（正常）；文件存在但解析/校验失败视为被篡改或损坏，
     * 标记 `AuditFaulty()`，此后所有授权请求一律 DENY——审计不可信就不放行动作。
     */
    bool ConfigureAuditLog(const std::string& path, std::string& reason);

    /** 审计是否处于“不可信/不可写”状态。为真时授权一律 DENY。 */
    bool AuditFaulty() const;

    /**
     * 审计分道（CR-017 / CR-020）：root（uid 0）、system（uid 1000）与其余主体各写不同文件、
     * 各自独立哈希链。system 道固定为 `<path>.trusted`，root 道固定为 `<path>.root`。
     * CR-020 之前 root 与 system 共用一条道：system 没有限流，可以刷满 4 MiB 触发轮转，
     * 把 root 的证据一起删掉。返回各道记录条数，供探针确认路由生效。
     */
    size_t TrustedAuditRecordCount() const;
    size_t RootAuditRecordCount() const;

    /** 审计限流参数（默认 60 条 / 60 秒 / 非特权 uid）。测试用来把窗口调到可触发。 */
    void ConfigureAuditRateLimit(size_t limit, int64_t windowSeconds);

    /** 审计段大小上限（默认 4 MiB）。测试用来把轮转压到几十条记录内触发。 */
    void ConfigureAuditLogMaxBytes(size_t maxBytes);

    /** 当前内存链的记录条数（含启动时恢复的记录）。 */
    size_t AuditRecordCount() const;

    /** 校验审计链完整性。 */
    bool VerifyAudit(std::string& reason) const;

    /**
     * 读审计链尾部，供 root 取证与 UI 展示。两道合并后按时间升序输出，每行格式：
     * `<seq> <hash 前 16 位> <decision> <lane> <原文>`（lane = trusted / untrusted）。
     * 哈希链本身不是 WORM，可读不等于可作司法证据（见 SECURITY_MODEL 的 INV-5 边界）。
     */
    std::vector<std::string> AuditTail(size_t limit) const;

    /** 测试/OnStop 用：清空任务污点、审批和审计链。 */
    void Reset();

private:
    ToolCallRequest MakeRequest(const std::string& subject, const std::string& action,
        int32_t callerUid);
    ToolCallRequest PrepareRequest(const std::string& subject, const std::string& normalized,
        int32_t callerUid);
    ToolCallRequest MakeToolCallRequest(const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, const std::string& argsDigest,
        int32_t dataLabel, int32_t callerUid);
    bool IssueApprovalLocked(const ToolCallRequest& request, PolicyDecision& decision,
        std::string& approvalId, std::string& effectDigest);
    bool ConsumeApprovalForRequest(const ToolCallRequest& request, const std::string& approvalId,
        Verdict& verdict, std::string& reason);
    void AppendAudit(const ToolCallRequest& request, const PolicyDecision& decision);
    void PruneExpiredApprovalsLocked(int64_t now);

    struct PendingApproval {
        Approval approval;
        ToolCallRequest request;
        bool approved = false;
        int32_t approverUid = -1;
    };

    // 待审批表上限：防止调用方刷 approvalId 把内存撑爆。
    static constexpr size_t kMaxPendingApprovals = 64;

    mutable std::mutex mutex_;
    PolicyEngine policy_;
    ApprovalStore approvalStore_;
    // 不受信道：任何非 root/system uid 的记录都落在这里，单独限流、单独轮转。
    AuditChain auditChain_;
    AuditLog auditLog_;
    // system 道（uid 1000）：与不受信道物理分离，非特权洪水碰不到这条文件。
    AuditChain trustedChain_;
    AuditLog trustedLog_;
    // root 道（uid 0）：CR-020 起单独成道。system 道没有限流，共道时 system 可刷满
    // 4 MiB 触发轮转，把 root 的证据一起删掉。
    AuditChain rootChain_;
    AuditLog rootLog_;
    AuditRateLimiter auditLimiter_;
    bool auditFaulty_ = false;
    std::unordered_map<std::string, PendingApproval> pendingApprovals_;
    TaskOwnerLookup taskOwnerLookup_;
    uint64_t requestSeq_ = 0;
};

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_SECURITY_BRIDGE_H
