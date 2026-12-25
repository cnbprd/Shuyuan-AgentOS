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
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace OHOS {
namespace Shuyuan {
namespace Security {

class LegacyPreAuthorizeBridge {
public:
    // 旧 IPC（PreAuthorize / RequestApproval / PreAuthorizeWithApproval）的输入上界。
    // subject 进入审计 principal（十六进制落盘后翻倍），action 进入 argsDigest 与审计；
    // 无上界时特权调用方可写出超过审计段上限的单条记录，导致下次启动回放失败并全量
    // fail-closed。128/256 B 覆盖现有调用（最长是 "dispatch:" + 128 B taskId = 137 B）。
    static constexpr size_t kMaxLegacySubjectBytes = 128;
    static constexpr size_t kMaxLegacyActionBytes = 256;
    // 审批凭证由核心生成：apr_ + 64 位十六进制 = 68 B。128 B 留足余量，同时挡住
    // 调用方用超长 approvalId 做哈希查找、过期墓碑比较和 HiLog 日志放大。
    static constexpr size_t kMaxApprovalIdBytes = 128;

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

    /**
     * 一张审批凭证的状态（D1070 / CR-043，DescribeApproval 用）。
     * 数值与 IJingzhiService::GetApprovalInfo 的 state 输出、以及
     * tools/shuyuan_status/approver_gate.h 的 APPROVAL_STATE_* 一一对应。
     */
    enum class ApprovalState {
        NOT_FOUND = 0,
        PENDING = 1,   // 已签发、未确认
        CONFIRMED = 2, // 已确认、未消费
        EXPIRED = 3,   // 已过期（含过期墓碑）
    };

    /**
     * 审批快照：把一张凭证绑定的申请事实只读地告诉审批人，让 root 在 Approve
     * 之前能核对「批的是什么」。只读、不消费、不改状态；调用方（服务层）负责
     * 限定只有审批人 root 能调用。
     */
    struct ApprovalSnapshot {
        ApprovalState state = ApprovalState::NOT_FOUND;
        std::string approvalId;
        std::string subject;      // request.principal.agentId（申请方自报）
        std::string action;       // 桥映射后的动作（legacy 为 task.*；structured 为原动作）
        std::string taskId;       // legacy 为 "legacy-task-<uid>"；structured 为请求 taskId
        std::string resource;     // legacy 为 "ipc:preauthorize"
        std::string argsDigest;   // 申请绑定的参数摘要
        std::string effectDigest; // 凭证绑定的精确效果摘要
        int32_t requesterUid = -1; // request.callerUid（服务端按 IPCSkeleton 填）
        int32_t dataLabel = -1;    // 首个数据标签（legacy=PUBLIC=0；structured=请求 label）
        int32_t approverUid = -1;  // 已确认时为确认者 UID
        int64_t issuedAtEpoch = 0;
        int32_t ttlSeconds = 0;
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
     * @return false 当 action 为空，或 subject/action 超过上界；其余情况返回裁决并由调用方映射为 VERDICT_*。
     */
    bool PreAuthorize(const std::string& subject, const std::string& action,
        int32_t callerUid, Verdict& verdict, std::string& reason);

    /**
     * 请求一次性审批：把 NEEDS_APPROVAL 裁决转成可消费凭证。
     * @return false 当 action 为空，或 subject/action 超过上界；其余情况返回裁决，approvalId 只在 PENDING 时非空。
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
     * 只读描述一张凭证绑定的申请（D1070 / CR-043）：approvalId 为空或超上界返回
     * false；其余返回 true 并由 out.state 给出 NOT_FOUND / PENDING / CONFIRMED /
     * EXPIRED。不消费、不清理、不写审计（服务层已限定仅 root 可调用）。
     */
    bool DescribeApproval(const std::string& approvalId, ApprovalSnapshot& out,
        std::string& reason);

    /**
     * 带审批执行：校验效果摘要、确认状态、一次性与 TTL，通过后才返回 ALLOW。
     */
    bool PreAuthorizeWithApproval(const std::string& subject, const std::string& action,
        const std::string& approvalId, int32_t callerUid, Verdict& verdict, std::string& reason);

    /**
     * 结构化工具调用授权：把 taskId / action / resource / argsDigest / dataLabel
     * 一起绑定到审批效果摘要。空 approvalId 时评估策略并按需签发凭证；
     * 非空时消费已确认凭证。策略本身 DENY 的动作不能被凭证升级；策略直接 ALLOW
     * 的动作若携带非空 approvalId 也按 DENY 拒绝（未消费凭证不得被当作已审批）。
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

    /**
     * 审批凭证有效期（秒，默认 300）。CR-022：
     * 只影响此后签发的凭证，已签发凭证保留签发时的 TTL。
     * 存在的理由有两个：一是让“过期即拒”能在单次启动窗口内被设备证据覆盖
     * （300 秒装不进一次 QEMU 前台运行）；二是把 TTL 从散落常量变成单一配置点。
     * 服务层限定 root 才可改：TTL 变更只影响新的审批请求，不影响已批准凭证。
     */
    void ConfigureApprovalTtl(int64_t seconds);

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
    // 过期墓碑：清理后的凭证再被消费时，必须报“已过期”而不是“未知 ID”。
    void RecordExpiredLocked(const std::string& approvalId);
    bool KnownExpiredLocked(const std::string& approvalId) const;

    struct PendingApproval {
        Approval approval;
        ToolCallRequest request;
        bool approved = false;
        int32_t approverUid = -1;
    };

    // 待审批表上限：防止调用方刷 approvalId 把内存撑爆。
    static constexpr size_t kMaxPendingApprovals = 64;
    // 过期墓碑上限：只用于把“过期重放”和“伪造 ID”区分开，不需要无限记忆。
    static constexpr size_t kMaxExpiredTombstones = 256;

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
    // 过期墓碑（id + 过期时刻），用于把“凭证过期”与“伪造 ID”在取证上分开。
    std::deque<std::pair<std::string, int64_t>> expiredApprovals_;
    int64_t approvalTtlSeconds_ = 300;
    TaskOwnerLookup taskOwnerLookup_;
    uint64_t requestSeq_ = 0;
};

} // namespace Security
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_SECURITY_BRIDGE_H
