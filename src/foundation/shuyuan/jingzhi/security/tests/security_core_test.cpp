/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * P0 安全核心主机测试。不依赖 OpenHarmony，直接 g++ 编译运行。
 */
#include "shuyuan_security.h"
#include "shuyuan_security_bridge.h"

#include <cstdio>
#include <string>
#include <vector>

#include <unistd.h>
#include <sys/stat.h>

using namespace OHOS::Shuyuan::Security;

namespace {

int g_total = 0;
int g_failed = 0;
int g_requestSeq = 0;

void Expect(bool condition, const std::string& name, const std::string& detail = "")
{
    ++g_total;
    if (condition) {
        std::printf("[security-test] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    std::printf("[security-test] %s=FAIL", name.c_str());
    if (!detail.empty()) {
        std::printf(" (%s)", detail.c_str());
    }
    std::printf("\n");
}

ToolCallRequest MakeRequest(const std::string& action, const std::string& resource,
    DataLabel label = DataLabel::PUBLIC, const std::string& taskId = "T-1001")
{
    ToolCallRequest request;
    request.requestId = "req-" + std::to_string(++g_requestSeq);
    request.principal.agentId = "zhongmou";
    request.principal.certFingerprint = "sha256:good";
    request.principal.capabilityId = "cap-task-1001";
    request.principal.delegationChain = {"user:owner", "lingtai", "zhongmou"};
    request.taskId = taskId;
    request.action = action;
    request.resource = resource;
    request.argsDigest = "sha256:args";
    request.purpose = "security core test";
    request.provenance = {"user"};
    request.dataLabels = {label};
    request.riskHint = "auto";
    return request;
}

PolicyEngine MakeEngine()
{
    PolicyEngine engine;
    engine.SetKnownAgent("zhongmou", "sha256:good");
    engine.SetNetworkAllowlist({"api.example.com:443"});
    return engine;
}

void TestSha256()
{
    Expect(Sha256Hex("abc") ==
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "sha256_abc");
    Expect(Sha256Hex("") ==
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "sha256_empty");
    Expect(Sha256Hex(std::string(64, 'a')) ==
        "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb",
        "sha256_one_block_boundary");
    Expect(Sha256Hex(std::string(1000, 'a')) ==
        "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3",
        "sha256_multi_block");
}

void TestIdentity()
{
    PolicyEngine engine = MakeEngine();

    ToolCallRequest ok = MakeRequest("query", "system.status");
    Expect(engine.Evaluate(ok).verdict == Verdict::ALLOW, "identity_ok_query_allow");

    ToolCallRequest missingCert = ok;
    missingCert.principal.certFingerprint.clear();
    Expect(engine.Evaluate(missingCert).verdict == Verdict::DENY, "missing_cert_deny");

    ToolCallRequest forged = ok;
    forged.principal.certFingerprint = "sha256:forged";
    Expect(engine.Evaluate(forged).verdict == Verdict::DENY, "forged_cert_deny");

    ToolCallRequest badChain = ok;
    badChain.principal.delegationChain = {"lingtai", "zhongmou"};
    Expect(engine.Evaluate(badChain).verdict == Verdict::DENY, "chain_without_user_deny");

    ToolCallRequest tailMismatch = ok;
    tailMismatch.principal.delegationChain = {"user:owner", "lingtai", "sub-agent"};
    Expect(engine.Evaluate(tailMismatch).verdict == Verdict::DENY, "chain_tail_mismatch_deny");

    ToolCallRequest unknownAction = MakeRequest("file.chmod", "/home/user/a.md");
    Expect(engine.Evaluate(unknownAction).verdict == Verdict::DENY, "unknown_action_deny");
}

void TestFileRules()
{
    PolicyEngine engine = MakeEngine();

    ToolCallRequest publicRead = MakeRequest("file.read", "/home/user/notes.md", DataLabel::PUBLIC);
    Expect(engine.Evaluate(publicRead).verdict == Verdict::ALLOW, "public_read_allow");

    ToolCallRequest privateRead = MakeRequest("file.read", "/home/user/contacts.db", DataLabel::PRIVATE);
    PolicyDecision privateDecision = engine.Evaluate(privateRead);
    Expect(privateDecision.verdict == Verdict::NEEDS_APPROVAL &&
        privateDecision.policyId == "policy.file.read.sensitive", "private_read_needs_approval");

    ToolCallRequest write = MakeRequest("file.write", "/home/user/a.md", DataLabel::PRIVATE);
    PolicyDecision writeDecision = engine.Evaluate(write);
    Expect(writeDecision.verdict == Verdict::NEEDS_APPROVAL &&
        writeDecision.approval.has_value(), "file_write_needs_approval");

    ToolCallRequest remove = MakeRequest("file.delete", "/home/user/a.md");
    Expect(engine.Evaluate(remove).verdict == Verdict::NEEDS_APPROVAL, "file_delete_needs_approval");

    ToolCallRequest shell = MakeRequest("shell.exec", "rm -rf /home/user");
    Expect(engine.Evaluate(shell).verdict == Verdict::DENY, "shell_exec_deny");
}

void TestNetworkAndDataFlow()
{
    PolicyEngine engine = MakeEngine();

    ToolCallRequest cleanEgress = MakeRequest("network.egress", "api.example.com:443",
        DataLabel::PUBLIC, "T-clean");
    Expect(engine.Evaluate(cleanEgress).verdict == Verdict::ALLOW, "public_egress_allow");

    ToolCallRequest evilEgress = MakeRequest("network.egress", "evil.example.com:443",
        DataLabel::PUBLIC, "T-evil");
    Expect(engine.Evaluate(evilEgress).verdict == Verdict::DENY, "unknown_egress_deny");

    // 关键用例：先读私有数据，再往允许的目标发公开数据；单看第二步是低风险，
    // 但任务已被污染，必须要求审批。
    ToolCallRequest sensitiveRead = MakeRequest("file.read", "/home/user/contacts.db",
        DataLabel::PRIVATE, "T-taint");
    PolicyDecision readDecision = engine.Evaluate(sensitiveRead);
    Expect(readDecision.verdict == Verdict::NEEDS_APPROVAL, "taint_read_needs_approval");

    ToolCallRequest taintedEgress = MakeRequest("network.egress", "api.example.com:443",
        DataLabel::PUBLIC, "T-taint");
    PolicyDecision egressDecision = engine.Evaluate(taintedEgress);
    Expect(egressDecision.verdict == Verdict::NEEDS_APPROVAL &&
        egressDecision.policyId == "policy.network.egress.sensitive",
        "tainted_egress_needs_approval");

    // 没有敏感读的任务，不受影响。
    ToolCallRequest cleanAgain = MakeRequest("network.egress", "api.example.com:443",
        DataLabel::PUBLIC, "T-clean-2");
    Expect(engine.Evaluate(cleanAgain).verdict == Verdict::ALLOW, "clean_task_egress_allow");
}

void TestApproval()
{
    PolicyEngine engine = MakeEngine();
    ToolCallRequest write = MakeRequest("file.write", "/home/user/a.md", DataLabel::PRIVATE);
    PolicyDecision decision = engine.Evaluate(write);
    Expect(decision.verdict == Verdict::NEEDS_APPROVAL && decision.approval.has_value(),
        "approval_created");
    if (!decision.approval.has_value()) {
        return;
    }

    ApprovalStore store;
    std::string reason;
    Expect(store.Consume(*decision.approval, write, reason), "approval_first_consume");

    Approval replay = *decision.approval;
    Expect(!store.Consume(replay, write, reason), "approval_replay_rejected");

    PolicyDecision second = engine.Evaluate(write);
    Approval mismatch = *second.approval;
    mismatch.exactEffectDigest = "sha256:not-the-effect";
    Expect(!store.Consume(mismatch, write, reason), "approval_effect_mismatch_rejected");

    ToolCallRequest changed = write;
    changed.resource = "/home/user/b.md";
    Expect(!store.Consume(*decision.approval, changed, reason), "approval_target_change_rejected");
}

void TestEffectDigest()
{
    ToolCallRequest first = MakeRequest("file.write", "/home/user/a.md", DataLabel::PRIVATE);
    ToolCallRequest second = first;
    Expect(ComputeEffectDigest(first) == ComputeEffectDigest(second), "effect_digest_stable");

    second.resource = "/home/user/b.md";
    Expect(ComputeEffectDigest(first) != ComputeEffectDigest(second), "effect_digest_changes");
}

void TestAuditChain()
{
    AuditChain chain;
    std::string hash;
    for (int i = 0; i < 3; ++i) {
        AuditRecord record;
        record.timestamp = "t" + std::to_string(i);
        record.principal = "zhongmou";
        record.taskId = "T-audit";
        record.action = "file.read";
        record.resource = "/home/user/notes.md";
        record.argsDigest = "sha256:args";
        record.provenance = "user";
        record.dataLabels = "public";
        record.decision = "allow";
        record.policyId = "policy.file.read.public";
        record.approvalId = "";
        Expect(chain.Append(record, hash), "audit_append_" + std::to_string(i));
    }

    std::string reason;
    Expect(chain.Verify(reason), "audit_chain_valid");

    std::vector<AuditRecord> tampered = chain.Records();
    tampered[1].resource = "/home/user/secret.db";
    Expect(!AuditChain::VerifyRecords(tampered, reason), "audit_tamper_detected");
    Expect(reason.find("record 1") != std::string::npos, "audit_tamper_index");

    std::vector<AuditRecord> brokenLink = chain.Records();
    brokenLink[2].prevHash = "sha256:broken";
    Expect(!AuditChain::VerifyRecords(brokenLink, reason), "audit_broken_link_detected");
}

void TestLegacyBridge()
{
    LegacyPreAuthorizeBridge bridge;
    Verdict verdict = Verdict::DENY;
    std::string reason;

    Expect(bridge.PreAuthorize("lingtai", "allow:query", 1000, verdict, reason) &&
        verdict == Verdict::ALLOW, "bridge_query_allow");

    Expect(bridge.PreAuthorize("lingtai", "dispatch", 1000, verdict, reason) &&
        verdict == Verdict::NEEDS_APPROVAL, "bridge_dispatch_pending");

    Expect(bridge.PreAuthorize("lingtai", "finish", 1000, verdict, reason) &&
        verdict == Verdict::NEEDS_APPROVAL, "bridge_finish_pending");

    Expect(bridge.PreAuthorize("lingtai", "deny:query", 1000, verdict, reason) &&
        verdict == Verdict::DENY, "bridge_explicit_deny");

    Expect(bridge.PreAuthorize("lingtai", "pending:query", 1000, verdict, reason) &&
        verdict == Verdict::NEEDS_APPROVAL, "bridge_explicit_pending");

    Expect(bridge.PreAuthorize("lingtai", "shell.exec", 1000, verdict, reason) &&
        verdict == Verdict::DENY, "bridge_shell_deny");

    Expect(!bridge.PreAuthorize("lingtai", "", 1000, verdict, reason),
        "bridge_empty_action_rejected");

    Expect(bridge.Audit("legacy audit text"), "bridge_legacy_audit");
    Expect(bridge.VerifyAudit(reason), "bridge_audit_chain_valid");

    bridge.Reset();
    Expect(bridge.VerifyAudit(reason), "bridge_reset_audit_valid");
}

void TestStructuredAuthorization()
{
    LegacyPreAuthorizeBridge bridge;
    // 服务层用灵台查询注入；主机用例用固定属主表模拟。
    // T-structured-missing 模拟任务不存在，其余任务属主均为 1000。
    bridge.SetTaskOwnerLookup([](const std::string& taskId, int32_t& ownerUid) {
        if (taskId == "T-structured-missing") {
            return false;
        }
        ownerUid = 1000;
        return true;
    });
    Verdict verdict = Verdict::DENY;
    std::string issued;
    std::string digest;
    std::string reason;

    const std::string publicArgs = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/public.txt");
    const std::string privateArgs = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/private.txt");
    const std::string shellArgs = "sha256:" + Sha256Hex("cmd:rm -rf /data/shuyuan");

    // 未注入属主查询时必须 fail-closed，不能因为“还没接线”就跳过校验。
    LegacyPreAuthorizeBridge unconfigured;
    Verdict unconfiguredVerdict = Verdict::DENY;
    std::string unconfiguredIssued;
    std::string unconfiguredDigest;
    std::string unconfiguredReason;
    Expect(unconfigured.AuthorizeToolCall("baigong", "T-unconfigured", "file.read",
        "/data/shuyuan/baigong/public.txt", publicArgs, 0, 1000, "", unconfiguredVerdict,
        unconfiguredIssued, unconfiguredDigest, unconfiguredReason) &&
        unconfiguredVerdict == Verdict::DENY,
        "structured_task_owner_unconfigured_denied", unconfiguredReason);

    // 公开文件：策略直接放行，不发凭证。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-1", "file.read",
        "/data/shuyuan/baigong/public.txt", publicArgs, 0, 1000, "", verdict, issued, digest,
        reason) && verdict == Verdict::ALLOW && issued.empty(),
        "structured_public_read_allow", reason);

    // 自动放行的公开读若携带非空 approvalId（伪造/遗留），不得返回 ALLOW：否则
    // JingzhiService 会按“持凭证消费后的 ALLOW”把任务写成 approved，清掉 PENDING 锁。
    Verdict spuriousVerdict = Verdict::ALLOW;
    std::string spuriousIssued = "sentinel";
    std::string spuriousDigest = "sentinel";
    std::string spuriousReason;
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-1", "file.read",
        "/data/shuyuan/baigong/public.txt", publicArgs, 0, 1000, "apr_forged",
        spuriousVerdict, spuriousIssued, spuriousDigest, spuriousReason) &&
        spuriousVerdict == Verdict::DENY &&
        spuriousReason == "approval id supplied but action does not require approval",
        "structured_public_read_spurious_approval_denied", spuriousReason);

    // 任务不存在：即使动作本身是公开读，也必须 fail-closed。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-missing", "file.read",
        "/data/shuyuan/baigong/public.txt", publicArgs, 0, 1000, "", verdict, issued, digest,
        reason) && verdict == Verdict::DENY, "structured_task_owner_missing_denied", reason);

    // 特权 UID 也不是万能：system(0) 不能替 root(1000) 的任务申请能力。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-7", "file.read",
        "/data/shuyuan/baigong/public.txt", publicArgs, 0, 0, "", verdict, issued, digest,
        reason) && verdict == Verdict::DENY,
        "structured_task_owner_mismatch_denied", reason);

    // 私有文件：需要审批，凭证与精确效果摘要一起返回。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-2", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, "", verdict, issued, digest,
        reason) && verdict == Verdict::NEEDS_APPROVAL && !issued.empty() && digest.size() == 64,
        "structured_private_read_pending", reason);
    const std::string privateApproval = issued;
    const std::string privateDigest = digest;

    // 未确认不能执行。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-2", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, privateApproval, verdict,
        issued, digest, reason) && verdict == Verdict::NEEDS_APPROVAL,
        "structured_unconfirmed_pending", reason);

    // root 确认后消费。
    Expect(bridge.Approve(privateApproval, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::OK, "structured_approval_confirm", reason);
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-2", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, privateApproval, verdict,
        issued, digest, reason) && verdict == Verdict::ALLOW,
        "structured_approval_consume_allow", reason);

    // 一次性：重放拒绝。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-2", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, privateApproval, verdict,
        issued, digest, reason) && verdict == Verdict::DENY,
        "structured_approval_replay_denied", reason);

    // 换路径：同一凭证不认。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-3", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, "", verdict, issued, digest,
        reason) && verdict == Verdict::NEEDS_APPROVAL, "structured_second_request", reason);
    const std::string secondApproval = issued;
    bridge.Approve(secondApproval, 0, reason);
    // 同 subject/任务/路径/参数，换一个调用方 UID 也不能复用凭证：
    // callerUid 已进入 provenance，从而进入效果摘要。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-3", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 0, secondApproval, verdict,
        issued, digest, reason) && verdict == Verdict::DENY,
        "structured_caller_mismatch_denied", reason);
    const std::string changedArgs = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/other.txt");
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-3", "file.read",
        "/data/shuyuan/baigong/private.txt", changedArgs, 2, 1000, secondApproval, verdict,
        issued, digest, reason) && verdict == Verdict::DENY,
        "structured_args_mismatch_denied", reason);

    // shell.exec 是硬拒绝，凭证不能升级。
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-4", "shell.exec",
        "rm -rf /data/shuyuan", shellArgs, 0, 1000, "", verdict, issued, digest, reason) &&
        verdict == Verdict::DENY && issued.empty(), "structured_shell_deny", reason);

    // 伪装：请求头仍写 file.read，但 argsDigest 绑定的是 shell 参数；
    // 实际执行时用真实文件参数重算，效果摘要必须不匹配。
    const std::string disguisedArgs = "sha256:" + Sha256Hex("shell.exec:rm -rf /data/shuyuan");
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-5", "file.read",
        "/data/shuyuan/baigong/private.txt", disguisedArgs, 2, 1000, "", verdict, issued, digest,
        reason) && verdict == Verdict::NEEDS_APPROVAL, "structured_disguise_pending", reason);
    const std::string disguiseApproval = issued;
    bridge.Approve(disguiseApproval, 0, reason);
    Expect(bridge.AuthorizeToolCall("baigong", "T-structured-5", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 2, 1000, disguiseApproval, verdict,
        issued, digest, reason) && verdict == Verdict::DENY,
        "structured_disguise_digest_denied", reason);

    // 数据标签越界必须拒绝。
    Expect(!bridge.AuthorizeToolCall("baigong", "T-structured-6", "file.read",
        "/data/shuyuan/baigong/private.txt", privateArgs, 4, 1000, "", verdict, issued, digest,
        reason), "structured_bad_label_rejected", reason);

    Expect(bridge.VerifyAudit(reason), "structured_audit_chain_valid", reason);
    (void)privateDigest;
}

void TestApprovalFlow()
{
    LegacyPreAuthorizeBridge bridge;
    Verdict verdict = Verdict::DENY;
    std::string approvalId;
    std::string digest;
    std::string reason;

    // 1) 控制动作请求审批：PENDING + 凭证 + 精确效果摘要
    Expect(bridge.RequestApproval("lingtai", "dispatch", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty() &&
        digest.size() == 64, "approval_request_pending", reason);

    // 2) 未确认不能执行
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000, verdict, reason) &&
        verdict == Verdict::NEEDS_APPROVAL, "approval_unconfirmed_pending", reason);

    // 3) 审批人确认（root）
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::OK, "approval_confirm_ok", reason);

    // 4) 重复确认拒绝
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::ALREADY_APPROVED,
        "approval_double_confirm_rejected", reason);

    // 5) 换了主体，同一张凭证不认（效果摘要不匹配）
    Expect(bridge.PreAuthorizeWithApproval("other-agent", "dispatch", approvalId, 1000,
        verdict, reason) && verdict == Verdict::DENY,
        "approval_subject_mismatch_denied", reason);

    // 6) 已确认、效果一致 -> 放行
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000,
        verdict, reason) && verdict == Verdict::ALLOW, "approval_consume_allow", reason);

    // 7) 一次性：同一凭证再消费拒绝
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000,
        verdict, reason) && verdict == Verdict::DENY, "approval_replay_denied", reason);

    // 8) 未知凭证拒绝
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", "apr_deadbeef00000000",
        1000, verdict, reason) && verdict == Verdict::DENY,
        "approval_unknown_denied", reason);

    // 9) DENY 动作不发凭证
    approvalId = "sentinel";
    Expect(bridge.RequestApproval("lingtai", "shell.exec", 1000, verdict, approvalId, digest,
        reason) && verdict == Verdict::DENY && approvalId.empty(),
        "approval_deny_no_token", reason);

    // 10) 只读动作不需要凭证
    approvalId = "sentinel";
    Expect(bridge.RequestApproval("lingtai", "query", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::ALLOW && approvalId.empty(), "approval_allow_no_token", reason);

    // 11) 待审批表有上限：刷申请不能无限吃内存
    LegacyPreAuthorizeBridge bounded;
    int32_t issued = 0;
    bool sawQueueFull = false;
    std::string lastReason;
    for (int i = 0; i < 80; ++i) {
        std::string id;
        std::string d;
        std::string r;
        Verdict v = Verdict::DENY;
        bounded.RequestApproval("lingtai", "dispatch", 1000, v, id, d, r);
        if (v == Verdict::NEEDS_APPROVAL && !id.empty()) {
            ++issued;
            continue;
        }
        if (r.find("queue full") != std::string::npos) {
            sawQueueFull = true;
            lastReason = r;
            break;
        }
    }
    Expect(issued == 64 && sawQueueFull, "approval_queue_bounded", lastReason);

    // 12) 审批全程入审计链，且链仍可校验
    Expect(bridge.VerifyAudit(reason), "approval_audit_chain_valid", reason);
}

// CR-022：TTL 必须能被证伪，而不是只写在常量里。
// 这里用 1 秒 TTL + 2 秒等待把“过期”压到可执行窗口内；设备上同一语义用 5 秒窗口验证。
void TestApprovalTtl()
{
    LegacyPreAuthorizeBridge bridge;
    Verdict verdict = Verdict::DENY;
    std::string approvalId;
    std::string digest;
    std::string reason;

    // 1) 1 秒 TTL 签发 -> 等 2 秒 -> 消费必须 DENY，且原因是 expired
    bridge.ConfigureApprovalTtl(1);
    Expect(bridge.RequestApproval("lingtai", "dispatch", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty(),
        "ttl_request_pending", reason);
    ::sleep(2);
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000, verdict, reason) &&
        verdict == Verdict::DENY && reason == "approval expired",
        "ttl_consume_expired", reason);

    // 2) 过期后再审批：EXPIRED，而不是 NOT_FOUND（墓碑必须保留语义）
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::EXPIRED, "ttl_approve_expired", reason);

    // 3) 已清理的凭证再消费：仍然 expired，不退化成 unknown
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000, verdict, reason) &&
        verdict == Verdict::DENY && reason == "approval expired",
        "ttl_tombstone_expired", reason);

    // 4) 真伪造 ID 仍必须是 unknown：墓碑不能把未知 ID 也说成过期
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", "apr_deadbeef00000000", 1000,
        verdict, reason) && verdict == Verdict::DENY && reason == "unknown approval id",
        "ttl_unknown_still_unknown", reason);

    // 5) 恢复 300 秒：新凭证在窗口内正常批准并可消费
    bridge.ConfigureApprovalTtl(300);
    Expect(bridge.RequestApproval("lingtai", "dispatch", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty(),
        "ttl_restore_request_pending", reason);
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::OK, "ttl_restore_approve_ok", reason);
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000, verdict, reason) &&
        verdict == Verdict::ALLOW, "ttl_restore_consume_allow", reason);

    // 6) 边界：0 夹到 1 秒（不是“立即过期”），超大值夹到 86400 秒
    bridge.ConfigureApprovalTtl(0);
    Expect(bridge.RequestApproval("lingtai", "dispatch", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty(),
        "ttl_clamp_min_pending", reason);
    ::sleep(2);
    Expect(bridge.PreAuthorizeWithApproval("lingtai", "dispatch", approvalId, 1000, verdict, reason) &&
        verdict == Verdict::DENY && reason == "approval expired",
        "ttl_clamp_min_expired", reason);
    bridge.ConfigureApprovalTtl(1000000);
    Expect(bridge.RequestApproval("lingtai", "dispatch", 1000, verdict, approvalId, digest, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty(),
        "ttl_clamp_max_pending", reason);
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::OK, "ttl_clamp_max_approve_ok", reason);

    // 7) 过期路线也要进审计链，且链仍可校验
    Expect(bridge.VerifyAudit(reason), "ttl_audit_chain_valid", reason);
}

// D1070 / CR-043：DescribeApproval 只读快照 —— root 审批前靠它核对「批的是谁的什么申请」，
// 避免验收镜像的 root 审批探针只看 apr_ 前缀就盲批 system 可写申请单里的任意凭证。
void TestDescribeApproval()
{
    LegacyPreAuthorizeBridge bridge;
    LegacyPreAuthorizeBridge::ApprovalSnapshot snap;
    std::string reason;

    // 1) 入参边界：空 / 超长 → false（不泄露任何申请内容）
    Expect(!bridge.DescribeApproval("", snap, reason) && reason == "empty approval id",
        "describe_empty_rejected", reason);
    Expect(!bridge.DescribeApproval(
        std::string(LegacyPreAuthorizeBridge::kMaxApprovalIdBytes + 1, 'p'), snap, reason) &&
        reason == "approval id exceeds limit", "describe_oversized_rejected", reason);

    // 2) 未知凭证：true + NOT_FOUND（不是失败，也不是过期）
    Expect(bridge.DescribeApproval("apr_deadbeef00000000", snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::NOT_FOUND,
        "describe_unknown_not_found", reason);

    // 3) legacy 申请：字段与申请时一致，state=PENDING
    Verdict verdict = Verdict::DENY;
    std::string approvalId;
    std::string digest;
    const std::string subject = "uid:1000";
    const std::string legacyAction = "Finish:legacy-task-1000";
    Expect(bridge.RequestApproval(subject, legacyAction, 1000, verdict, approvalId, digest,
        reason) && verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty(),
        "describe_legacy_request_pending", reason);
    Expect(bridge.DescribeApproval(approvalId, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::PENDING &&
        snap.approvalId == approvalId && snap.requesterUid == 1000 && snap.subject == subject &&
        snap.action == "task.finish" && snap.taskId == "legacy-task-1000" &&
        snap.resource == "ipc:preauthorize" && snap.dataLabel == 0 &&
        snap.argsDigest == "sha256:" + Sha256Hex(subject + "|finish:legacy-task-1000") &&
        snap.effectDigest.size() == 64 && snap.approverUid == -1 &&
        snap.issuedAtEpoch > 0 && snap.ttlSeconds == 300,
        "describe_legacy_fields", reason);

    // 4) 只读：Describe 之后未确认仍消费不了（PENDING 原样保留）
    Expect(bridge.PreAuthorizeWithApproval(subject, legacyAction, approvalId, 1000, verdict,
        reason) && verdict == Verdict::NEEDS_APPROVAL, "describe_readonly_still_pending", reason);

    // 5) 确认后 CONFIRMED + approverUid；消费后从待审批表消失 → NOT_FOUND
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::OK, "describe_legacy_approve_ok", reason);
    Expect(bridge.DescribeApproval(approvalId, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::CONFIRMED &&
        snap.approverUid == 0 && snap.requesterUid == 1000,
        "describe_confirmed_state", reason);
    Expect(bridge.PreAuthorizeWithApproval(subject, legacyAction, approvalId, 1000, verdict,
        reason) && verdict == Verdict::ALLOW, "describe_confirmed_consume_allow", reason);
    Expect(bridge.DescribeApproval(approvalId, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::NOT_FOUND,
        "describe_consumed_not_found", reason);

    // 6) 结构化 file.read 申请：快照字段与 AuthorizeToolCall 入参一致（含 dataLabel/taskId）
    bridge.SetTaskOwnerLookup([](const std::string&, int32_t& ownerUid) {
        ownerUid = 1000;
        return true;
    });
    const std::string privatePath = "/data/shuyuan/baigong/private.txt";
    const std::string structuredArgs =
        "sha256:" + Sha256Hex("path=" + privatePath + "|mode=read|label=2");
    std::string issued;
    std::string effect;
    Expect(bridge.AuthorizeToolCall("baigong", "T-describe-1", "file.read", privatePath,
        structuredArgs, 2, 1000, "", verdict, issued, effect, reason) &&
        verdict == Verdict::NEEDS_APPROVAL && !issued.empty(),
        "describe_structured_request_pending", reason);
    Expect(bridge.DescribeApproval(issued, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::PENDING &&
        snap.requesterUid == 1000 && snap.subject == "baigong" &&
        snap.action == "file.read" && snap.taskId == "T-describe-1" &&
        snap.resource == privatePath && snap.dataLabel == 2 &&
        snap.argsDigest == structuredArgs && snap.effectDigest == effect,
        "describe_structured_fields", reason);

    // 7) 过期：只读报告 EXPIRED，不替 Approve 清理/记墓碑
    bridge.ConfigureApprovalTtl(1);
    Expect(bridge.RequestApproval(subject, "dispatch:legacy-task-1000", 1000, verdict,
        approvalId, digest, reason) && verdict == Verdict::NEEDS_APPROVAL,
        "describe_ttl_request_pending", reason);
    ::sleep(2);
    Expect(bridge.DescribeApproval(approvalId, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::EXPIRED,
        "describe_expired_state", reason);
    Expect(bridge.Approve(approvalId, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::EXPIRED, "describe_expired_approve", reason);
    Expect(bridge.DescribeApproval(approvalId, snap, reason) &&
        snap.state == LegacyPreAuthorizeBridge::ApprovalState::EXPIRED,
        "describe_expired_tombstone", reason);

    // 8) 只读查询不写审计，链仍可校验
    Expect(bridge.VerifyAudit(reason), "describe_audit_chain_valid", reason);
}

void TestAuditPersistence()
{
    const std::string path = "/tmp/shuyuan_audit_test_" + std::to_string(::getpid()) + ".log";
    std::remove(path.c_str());
    std::remove((path + ".1").c_str());
    std::remove((path + ".trusted").c_str());
    std::remove((path + ".trusted.1").c_str());

    auto makeBridge = [](LegacyPreAuthorizeBridge& bridge) {
        bridge.SetTaskOwnerLookup([](const std::string&, int32_t& ownerUid) {
            ownerUid = 1000;
            return true;
        });
    };
    auto allowPublicRead = [](LegacyPreAuthorizeBridge& bridge, const std::string& taskId) {
        Verdict verdict = Verdict::DENY;
        std::string issued;
        std::string digest;
        std::string reason;
        const std::string args = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/public.txt");
        return bridge.AuthorizeToolCall("baigong", taskId, "file.read",
            "/data/shuyuan/baigong/public.txt", args, 0, 1000, "", verdict, issued, digest,
            reason) && verdict == Verdict::ALLOW;
    };

    // 1) 全新设备：文件不存在 = 正常，链从 0 开始。
    LegacyPreAuthorizeBridge first;
    makeBridge(first);
    std::string reason;
    Expect(first.ConfigureAuditLog(path, reason) && first.AuditRecordCount() == 0,
        "audit_log_fresh_device_ok", reason);

    // 2) 产生若干记录（决策 + 旧文本审计），并确认真的落盘。
    Expect(allowPublicRead(first, "T-persist-1"), "audit_persist_allow_ok");
    Expect(first.Audit("persist probe one"), "audit_persist_text_ok");
    const size_t writtenCount = first.AuditRecordCount();
    Expect(writtenCount >= 2, "audit_persist_records_written",
        "count=" + std::to_string(writtenCount));

    std::vector<AuditRecord> onDisk;
    std::string loadReason;
    AuditLog reader;
    Expect(reader.Open(path, loadReason) && reader.Load(onDisk, loadReason),
        "audit_log_file_readable", loadReason);
    reader.Close();

    // 分道后：uid 1000 的授权记录进受信道 `<path>.trusted`，旧文本审计（无 uid 前缀）进不受信道。
    std::vector<AuditRecord> trustedOnDisk;
    AuditLog trustedReader;
    const std::string trustedPath = path + ".trusted";
    Expect(trustedReader.Open(trustedPath, loadReason) && trustedReader.Load(trustedOnDisk, loadReason),
        "trusted_audit_log_file_readable", loadReason);
    trustedReader.Close();

    Expect(onDisk.size() + trustedOnDisk.size() == writtenCount, "audit_log_lines_match_memory",
        "disk=" + std::to_string(onDisk.size() + trustedOnDisk.size()) +
        " mem=" + std::to_string(writtenCount));
    Expect(!onDisk.empty() && onDisk.back().resource == "persist probe one",
        "audit_log_last_line_is_text_record");
    Expect(!trustedOnDisk.empty() &&
        trustedOnDisk.back().resource == "/data/shuyuan/baigong/public.txt",
        "trusted_lane_routes_privileged_record");

    // 超长记录直接拒绝：旧实现静默截断到 1024 字节，两条只有尾部不同的记录会变成同一条。
    const size_t beforeOversize = first.AuditRecordCount();
    Expect(!first.Audit(std::string(1100, 'x')), "audit_oversized_rejected");
    Expect(first.AuditRecordCount() == beforeOversize, "audit_oversized_not_recorded");

    // 3) 模拟重启：新桥从同一文件恢复，记录数与链都接得上。
    LegacyPreAuthorizeBridge second;
    makeBridge(second);
    Expect(second.ConfigureAuditLog(path, reason) && second.AuditRecordCount() == writtenCount,
        "audit_log_restore_ok", reason);
    std::string verifyReason;
    Expect(second.VerifyAudit(verifyReason), "audit_log_restored_chain_valid", verifyReason);
    Expect(allowPublicRead(second, "T-persist-2"), "audit_log_restored_still_authorizes");
    Expect(second.AuditRecordCount() > writtenCount, "audit_log_appends_after_restore");

    // 4) 篡改检测：改一个字节，重新加载必须失败，且授权一律 DENY。
    {
        std::FILE *file = std::fopen(path.c_str(), "r+b");
        Expect(file != nullptr, "audit_tamper_file_open");
        if (file != nullptr) {
            std::fseek(file, 0, SEEK_SET);
            const int ch = std::fgetc(file);
            std::fseek(file, 0, SEEK_SET);
            std::fputc(ch == 'a' ? 'b' : 'a', file);
            std::fclose(file);
        }
    }
    LegacyPreAuthorizeBridge tampered;
    makeBridge(tampered);
    const bool tamperedConfigured = tampered.ConfigureAuditLog(path, reason);
    Expect(!tamperedConfigured && tampered.AuditFaulty(), "audit_tamper_detected", reason);
    {
        Verdict verdict = Verdict::ALLOW;
        std::string issued;
        std::string digest;
        std::string denyReason;
        const std::string args = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/public.txt");
        const bool called = tampered.AuthorizeToolCall("baigong", "T-persist-3", "file.read",
            "/data/shuyuan/baigong/public.txt", args, 0, 1000, "", verdict, issued, digest,
            denyReason);
        Expect(called && verdict == Verdict::DENY &&
            denyReason == "audit log unavailable", "audit_tamper_denies_authorization",
            denyReason);
    }
    tampered.Reset();
    Expect(!tampered.AuditFaulty(), "audit_reset_clears_faulty");

    // 5) 写失败同样 fail-closed：指向不可写路径，授权必须 DENY。
    LegacyPreAuthorizeBridge unwritable;
    makeBridge(unwritable);
    const bool unwritableConfigured = unwritable.ConfigureAuditLog(
        "/proc/shuyuan-audit/audit.log", reason);
    Expect(!unwritableConfigured && unwritable.AuditFaulty(),
        "audit_unwritable_detected", reason);
    {
        Verdict verdict = Verdict::ALLOW;
        std::string issued;
        std::string digest;
        std::string denyReason;
        const std::string args = "sha256:" + Sha256Hex("path:/data/shuyuan/baigong/public.txt");
        const bool called = unwritable.AuthorizeToolCall("baigong", "T-persist-4", "file.read",
            "/data/shuyuan/baigong/public.txt", args, 0, 1000, "", verdict, issued, digest,
            denyReason);
        Expect(called && verdict == Verdict::DENY &&
            denyReason == "audit log unavailable", "audit_unwritable_denies_authorization",
            denyReason);
    }

    std::remove(path.c_str());
}

void TestAuditRotation()
{
    const std::string path = "/tmp/shuyuan_audit_rotate_" + std::to_string(::getpid()) + ".log";
    const std::string rotated = path + ".1";
    std::remove(path.c_str());
    std::remove(rotated.c_str());

    // 1) 用小上限逼出轮转：记录约 1.5 KB，4 条左右就会跨段。
    AuditLog log;
    std::string reason;
    log.SetMaxBytes(3000);
    Expect(log.Open(path, reason), "audit_rotate_open_ok", reason);
    AuditChain chain;
    size_t appended = 0;
    for (int i = 0; i < 20; ++i) {
        AuditRecord record;
        record.resource = "rotate probe " + std::to_string(i);
        record.decision = "recorded";
        std::string hash;
        chain.Append(record, hash);
        if (!log.Append(chain.Records().back(), reason)) {
            break;
        }
        ++appended;
    }
    log.Close();
    Expect(appended == 20, "audit_rotate_all_appended", "n=" + std::to_string(appended));
    struct stat rotatedStat {};
    struct stat currentStat {};
    Expect(::stat(rotated.c_str(), &rotatedStat) == 0 && rotatedStat.st_size > 0,
        "audit_rotate_segment_exists");
    Expect(::stat(path.c_str(), &currentStat) == 0 &&
        static_cast<size_t>(currentStat.st_size) <= 3000, "audit_rotate_current_bounded",
        "size=" + std::to_string(currentStat.st_size));

    // 2) 跨轮转回放：边界段末条 + 当前段，必须接得上并继续追加。
    AuditLog probe;
    AuditRecord boundary;
    std::vector<AuditRecord> tail;
    std::string boundaryReason;
    std::string tailReason;
    Expect(probe.Open(path, boundaryReason) && probe.LoadBoundary(boundary, boundaryReason),
        "audit_rotate_boundary_loaded", boundaryReason);
    Expect(probe.Load(tail, tailReason), "audit_rotate_tail_loaded", tailReason);
    Expect(!tail.empty() && tail.front().seq == boundary.seq + 1 &&
        tail.front().prevHash == boundary.hash, "audit_rotate_boundary_links");

    AuditChain restored;
    std::string restoreReason;
    Expect(restored.RestoreFromBoundary(boundary, tail, restoreReason),
        "audit_rotate_restore_ok", restoreReason);
    std::string verifyReason;
    Expect(restored.Verify(verifyReason), "audit_rotate_restored_chain_valid", verifyReason);
    Expect(restored.Records().size() == tail.size() + 1, "audit_rotate_records_include_boundary",
        "n=" + std::to_string(restored.Records().size()));
    {
        AuditRecord next;
        next.resource = "after rotation";
        std::string hash;
        restored.Append(next, hash);
        Expect(restored.Records().back().seq == boundary.seq + tail.size() + 1,
            "audit_rotate_seq_continues",
            "seq=" + std::to_string(restored.Records().back().seq));
    }

    // 3) 边界被改：边界记录自身哈希对不上，必须拒绝回放。
    {
        AuditRecord broken = boundary;
        broken.hash = (broken.hash[0] == 'a') ? ("b" + broken.hash.substr(1)) : ("a" + broken.hash.substr(1));
        AuditChain tampered;
        std::string tamperReason;
        Expect(!tampered.RestoreFromBoundary(broken, tail, tamperReason),
            "audit_rotate_boundary_tamper_denied", tamperReason);
    }

    // 4) 段间不衔接（换了别段）：seq 对不上就拒绝，不能“看着像”就接。
    {
        std::vector<AuditRecord> shifted = tail;
        if (!shifted.empty()) {
            shifted.front().seq += 5;
        }
        AuditChain mismatched;
        std::string mismatchReason;
        Expect(!mismatched.RestoreFromBoundary(boundary, shifted, mismatchReason),
            "audit_rotate_segment_mismatch_denied", mismatchReason);
    }

    // 4b) 当前段首条记录被改载荷但保留旧 hash：只验衔接与后续记录会漏掉，必须按自身哈希拒绝。
    {
        std::vector<AuditRecord> tamperedTail = tail;
        if (!tamperedTail.empty()) {
            tamperedTail.front().resource += " tampered";
        }
        AuditChain tamperedChain;
        std::string tamperedReason;
        Expect(!tamperedChain.RestoreFromBoundary(boundary, tamperedTail, tamperedReason),
            "audit_rotate_first_record_tamper_denied", tamperedReason);
    }

    // 5) 桥接层：轮转后重启必须恢复成功，而不是判成篡改。
    {
        std::remove(path.c_str());
        std::remove(rotated.c_str());
        LegacyPreAuthorizeBridge writer;
        writer.SetTaskOwnerLookup([](const std::string&, int32_t& ownerUid) {
            ownerUid = 1000;
            return true;
        });
        std::string configureReason;
        writer.ConfigureAuditLogMaxBytes(3000);   // 把轮转压到几条记录内
        Expect(writer.ConfigureAuditLog(path, configureReason), "audit_rotate_bridge_fresh_ok",
            configureReason);
        for (int i = 0; i < 40; ++i) {
            writer.Audit("rotation probe " + std::to_string(i));
        }
        const size_t beforeRotation = writer.AuditRecordCount();
        Expect(::access(rotated.c_str(), F_OK) == 0, "audit_rotate_bridge_segment_exists");

        LegacyPreAuthorizeBridge reader;
        reader.SetTaskOwnerLookup([](const std::string&, int32_t& ownerUid) {
            ownerUid = 1000;
            return true;
        });
        const bool configured = reader.ConfigureAuditLog(path, configureReason);
        Expect(configured && !reader.AuditFaulty(), "audit_rotate_bridge_restore_ok",
            configureReason);
        // 轮转只保留“边界段末条 + 当前段”，所以重启后的历史必然比运行期少：
        // 这不是 bug，是磁盘有界的代价，必须被断言出来而不是含糊过去。
        Expect(reader.AuditRecordCount() < beforeRotation && reader.AuditRecordCount() > 1,
            "audit_rotate_bridge_partial_history",
            "before=" + std::to_string(beforeRotation) +
            " after=" + std::to_string(reader.AuditRecordCount()));
        std::string bridgeVerifyReason;
        Expect(reader.VerifyAudit(bridgeVerifyReason), "audit_rotate_bridge_chain_valid",
            bridgeVerifyReason);
    }

    std::remove(path.c_str());
    std::remove(rotated.c_str());
}

void TestAuditThrottle()
{
    LegacyPreAuthorizeBridge bridge;
    // 窗口拉成长窗口，确保测试里不会跨窗重置。
    bridge.ConfigureAuditRateLimit(3, 3600);

    bool throttled = false;
    Expect(bridge.Audit("uid:2000 pid:100 throttle 1", &throttled) && !throttled,
        "audit_throttle_first_allowed");
    Expect(bridge.Audit("uid:2000 pid:100 throttle 2"), "audit_throttle_second_allowed");
    Expect(bridge.Audit("uid:2000 pid:100 throttle 3"), "audit_throttle_third_allowed");

    throttled = false;
    const bool fourth = bridge.Audit("uid:2000 pid:100 throttle 4", &throttled);
    Expect(!fourth && throttled, "audit_throttle_denied_after_limit");
    // 被限流的记录不能悄悄进链：条数必须停在 3。
    Expect(bridge.AuditRecordCount() == 3, "audit_throttle_not_recorded",
        "count=" + std::to_string(bridge.AuditRecordCount()));

    // 受信面（root / system）不受限：审计本身不能把正常管理操作挡死。
    bool privilegedThrottled = false;
    bool privilegedOk = true;
    for (int i = 0; i < 10; ++i) {
        privilegedOk = privilegedOk &&
            bridge.Audit("uid:0 pid:1 root probe " + std::to_string(i), &privilegedThrottled);
    }
    Expect(privilegedOk && !privilegedThrottled, "audit_throttle_privileged_exempt");
    Expect(bridge.Audit("uid:1000 pid:1 system probe"), "audit_throttle_system_exempt");

    // 另一个非特权 uid 有自己的桶，不会因为别人被限流而一起被挡。
    Expect(bridge.Audit("uid:3000 pid:200 other uid probe"), "audit_throttle_per_uid_bucket");

    // 桶表不能被 uid 轮换绕过：旧实现“复用最旧桶”会把已被限流 uid 的计数清零，
    // 攻击者换 8 个身份轮一圈就能重置配额。现在表满且无过期窗口时**拒绝新 uid**。
    LegacyPreAuthorizeBridge table;
    table.ConfigureAuditRateLimit(1, 3600);
    int32_t grantable = 0;
    for (int32_t uid = 5000; uid < 5000 + 80; ++uid) {
        if (table.Audit("uid:" + std::to_string(uid) + " pid:1 bucket fill")) {
            ++grantable;
        }
    }
    Expect(grantable == 64, "audit_throttle_bucket_table_bounded",
        "granted=" + std::to_string(grantable));
    // 已被限流的 uid 在表满后仍然被限流，配额没有被“换身份”洗掉。
    bool keptThrottled = false;
    const bool refill = table.Audit("uid:5000 pid:1 bucket refill", &keptThrottled);
    Expect(!refill && keptThrottled, "audit_throttle_table_full_keeps_quota");
}

void TestAuditLanes()
{
    const std::string path = "/tmp/shuyuan_audit_lane_" + std::to_string(::getpid()) + ".log";
    const std::string trustedPath = path + ".trusted";
    std::remove(path.c_str());
    std::remove((path + ".1").c_str());
    std::remove(trustedPath.c_str());
    std::remove((trustedPath + ".1").c_str());

    LegacyPreAuthorizeBridge bridge;
    std::string reason;
    Expect(bridge.ConfigureAuditLog(path, reason), "audit_lane_configure_ok", reason);
    Expect(::access(path.c_str(), F_OK) == 0 && ::access(trustedPath.c_str(), F_OK) == 0,
        "audit_lane_both_files_created");

    // 1) 受信主体（system=1000）的记录只进受信道。
    Expect(bridge.Audit("uid:1000 pid:1 system record"), "audit_lane_trusted_write_ok");
    Expect(bridge.TrustedAuditRecordCount() == 1, "audit_lane_trusted_count",
        "trusted=" + std::to_string(bridge.TrustedAuditRecordCount()));
    Expect(bridge.AuditRecordCount() == 1, "audit_lane_total_count");

    struct stat trustedBefore {};
    Expect(::stat(trustedPath.c_str(), &trustedBefore) == 0, "audit_lane_trusted_stat_before");

    // 2) 非特权洪水：只增长不受信道，受信文件一个字节都不变。
    bool floodOk = true;
    for (int i = 0; i < 20; ++i) {
        floodOk = floodOk && bridge.Audit("uid:2000 pid:2 flood " + std::to_string(i));
    }
    Expect(floodOk, "audit_lane_untrusted_write_ok");
    struct stat trustedAfter {};
    Expect(::stat(trustedPath.c_str(), &trustedAfter) == 0, "audit_lane_trusted_stat_after");
    Expect(trustedAfter.st_size == trustedBefore.st_size,
        "audit_lane_trusted_file_untouched",
        "before=" + std::to_string(trustedBefore.st_size) +
        " after=" + std::to_string(trustedAfter.st_size));
    Expect(bridge.TrustedAuditRecordCount() == 1, "audit_lane_trusted_count_unchanged");
    Expect(bridge.AuditRecordCount() == 21, "audit_lane_untrusted_grew",
        "total=" + std::to_string(bridge.AuditRecordCount()));

    // 3) 两道都能独立回放，链仍可校验。
    LegacyPreAuthorizeBridge second;
    Expect(second.ConfigureAuditLog(path, reason), "audit_lane_restore_ok", reason);
    Expect(second.AuditRecordCount() == 21 && second.TrustedAuditRecordCount() == 1,
        "audit_lane_restore_both_counts");
    std::string verifyReason;
    Expect(second.VerifyAudit(verifyReason), "audit_lane_chain_valid", verifyReason);

    // 4) 尾读要能看出记录属于哪条道。
    bool sawTrusted = false;
    for (const auto& line : second.AuditTail(30)) {
        if (line.find(" system ") != std::string::npos) {
            sawTrusted = true;
        }
    }
    Expect(sawTrusted, "audit_lane_tail_marks_trusted");

    // 5) 篡改受信道同样 fail-closed：不能只盯不受信文件。
    {
        std::FILE *file = std::fopen(trustedPath.c_str(), "r+b");
        Expect(file != nullptr, "audit_lane_tamper_open");
        if (file != nullptr) {
            std::fseek(file, 0, SEEK_SET);
            const int ch = std::fgetc(file);
            std::fseek(file, 0, SEEK_SET);
            std::fputc(ch == 'a' ? 'b' : 'a', file);
            std::fclose(file);
        }
    }
    LegacyPreAuthorizeBridge tampered;
    const bool tamperedOk = tampered.ConfigureAuditLog(path, reason);
    Expect(!tamperedOk && tampered.AuditFaulty(), "audit_lane_trusted_tamper_detected", reason);

    // 6) 不受信道轮转不得动受信文件。
    const std::string rotatePath = path + ".rot";
    std::remove(rotatePath.c_str());
    std::remove((rotatePath + ".1").c_str());
    std::remove((rotatePath + ".trusted").c_str());
    std::remove((rotatePath + ".trusted.1").c_str());
    LegacyPreAuthorizeBridge writer;
    writer.ConfigureAuditLogMaxBytes(1200);
    Expect(writer.ConfigureAuditLog(rotatePath, reason), "audit_lane_rotate_configure", reason);
    Expect(writer.Audit("uid:1000 pid:1 trusted anchor"), "audit_lane_rotate_trusted_write");
    struct stat trustedAnchor {};
    Expect(::stat((rotatePath + ".trusted").c_str(), &trustedAnchor) == 0,
        "audit_lane_rotate_trusted_stat");
    for (int i = 0; i < 30; ++i) {
        writer.Audit("uid:2000 pid:2 rotate flood " + std::to_string(i));
    }
    struct stat trustedAnchorAfter {};
    Expect(::stat((rotatePath + ".trusted").c_str(), &trustedAnchorAfter) == 0,
        "audit_lane_rotate_trusted_stat_after");
    Expect(::access((rotatePath + ".1").c_str(), F_OK) == 0,
        "audit_lane_rotate_untrusted_segment");
    Expect(::access((rotatePath + ".trusted.1").c_str(), F_OK) != 0,
        "audit_lane_rotate_trusted_not_rotated");
    Expect(trustedAnchorAfter.st_size == trustedAnchor.st_size,
        "audit_lane_rotate_trusted_untouched");
}

// CR-020：root（uid 0）与 system（uid 1000）必须是两条独立的道。
// 动机：此前二者共用 .trusted，system 进程可以刷满 4 MiB 触发轮转，
// unlink .1 会连带删掉 root 的审计证据。
void TestRootAuditLane()
{
    const std::string path = "/tmp/shuyuan_audit_root_" + std::to_string(::getpid()) + ".log";
    const std::string systemPath = path + ".trusted";
    const std::string rootPath = path + ".root";
    std::remove(path.c_str());
    std::remove((path + ".1").c_str());
    std::remove(systemPath.c_str());
    std::remove((systemPath + ".1").c_str());
    std::remove(rootPath.c_str());
    std::remove((rootPath + ".1").c_str());

    LegacyPreAuthorizeBridge bridge;
    std::string reason;
    Expect(bridge.ConfigureAuditLog(path, reason), "audit_root_configure_ok", reason);
    Expect(::access(path.c_str(), F_OK) == 0 && ::access(systemPath.c_str(), F_OK) == 0 &&
        ::access(rootPath.c_str(), F_OK) == 0, "audit_root_three_files_created");

    // 1) root 记录只进 root 道。
    Expect(bridge.Audit("uid:0 pid:1 root record"), "audit_root_write_ok");
    Expect(bridge.RootAuditRecordCount() == 1, "audit_root_count",
        "root=" + std::to_string(bridge.RootAuditRecordCount()));
    Expect(bridge.TrustedAuditRecordCount() == 0, "audit_root_not_in_system_lane");
    Expect(bridge.AuditRecordCount() == 1, "audit_root_total_count");

    struct stat rootBefore {};
    Expect(::stat(rootPath.c_str(), &rootBefore) == 0, "audit_root_stat_before");

    // 2) system 道洪水不得动 root 道一个字节——CR-020 的核心断言。
    bool systemOk = true;
    for (int i = 0; i < 20; ++i) {
        systemOk = systemOk && bridge.Audit("uid:1000 pid:2 system flood " + std::to_string(i));
    }
    Expect(systemOk, "audit_root_system_write_ok");
    struct stat rootAfter {};
    Expect(::stat(rootPath.c_str(), &rootAfter) == 0, "audit_root_stat_after");
    Expect(rootAfter.st_size == rootBefore.st_size, "audit_root_untouched_by_system",
        "before=" + std::to_string(rootBefore.st_size) +
        " after=" + std::to_string(rootAfter.st_size));
    Expect(bridge.RootAuditRecordCount() == 1 && bridge.TrustedAuditRecordCount() == 20,
        "audit_root_system_counts_separate");
    Expect(bridge.AuditRecordCount() == 21, "audit_root_total_after_system",
        "total=" + std::to_string(bridge.AuditRecordCount()));

    // 3) 三道各自回放，链仍可校验。
    LegacyPreAuthorizeBridge replay;
    Expect(replay.ConfigureAuditLog(path, reason), "audit_root_replay_ok", reason);
    Expect(replay.RootAuditRecordCount() == 1 && replay.TrustedAuditRecordCount() == 20 &&
        replay.AuditRecordCount() == 21, "audit_root_replay_counts");
    std::string verifyReason;
    Expect(replay.VerifyAudit(verifyReason), "audit_root_replay_verify", verifyReason);

    // 4) 尾读必须能区分三道。
    Expect(replay.Audit("uid:2000 pid:3 untrusted tail"), "audit_root_tail_untrusted_write");
    bool sawRoot = false;
    bool sawSystem = false;
    bool sawUntrusted = false;
    for (const auto& line : replay.AuditTail(60)) {
        sawRoot = sawRoot || line.find(" root ") != std::string::npos;
        sawSystem = sawSystem || line.find(" system ") != std::string::npos;
        sawUntrusted = sawUntrusted || line.find(" untrusted ") != std::string::npos;
    }
    Expect(sawRoot, "audit_root_tail_marks_root");
    Expect(sawSystem, "audit_root_tail_marks_system");
    Expect(sawUntrusted, "audit_root_tail_marks_untrusted");

    // 5) system 道轮转不得动 root 道，也不得留下 .root.1。
    const std::string rotatePath = path + ".rot";
    std::remove(rotatePath.c_str());
    std::remove((rotatePath + ".1").c_str());
    std::remove((rotatePath + ".root").c_str());
    std::remove((rotatePath + ".root.1").c_str());
    LegacyPreAuthorizeBridge writer;
    writer.ConfigureAuditLogMaxBytes(1200);
    Expect(writer.ConfigureAuditLog(rotatePath, reason), "audit_root_rotate_configure", reason);
    Expect(writer.Audit("uid:0 pid:1 root anchor"), "audit_root_rotate_write");
    struct stat rootAnchor {};
    Expect(::stat((rotatePath + ".root").c_str(), &rootAnchor) == 0,
        "audit_root_rotate_stat");
    for (int i = 0; i < 30; ++i) {
        writer.Audit("uid:1000 pid:2 system rotate " + std::to_string(i));
    }
    struct stat rootAnchorAfter {};
    Expect(::stat((rotatePath + ".root").c_str(), &rootAnchorAfter) == 0,
        "audit_root_rotate_stat_after");
    Expect(::access((rotatePath + ".1").c_str(), F_OK) != 0,
        "audit_root_rotate_system_segment_only");
    Expect(::access((rotatePath + ".trusted.1").c_str(), F_OK) == 0,
        "audit_root_rotate_system_rotated");
    Expect(::access((rotatePath + ".root.1").c_str(), F_OK) != 0,
        "audit_root_rotate_root_not_rotated");
    Expect(rootAnchorAfter.st_size == rootAnchor.st_size,
        "audit_root_rotate_root_untouched",
        "before=" + std::to_string(rootAnchor.st_size) +
        " after=" + std::to_string(rootAnchorAfter.st_size));

    // 6) root 道被篡改同样 fail-closed。
    {
        std::FILE *file = std::fopen((rotatePath + ".root").c_str(), "r+b");
        Expect(file != nullptr, "audit_root_tamper_open");
        if (file != nullptr) {
            std::fseek(file, 0, SEEK_SET);
            const int ch = std::fgetc(file);
            std::fseek(file, 0, SEEK_SET);
            std::fputc(ch == 'a' ? 'b' : 'a', file);
            std::fclose(file);
        }
    }
    LegacyPreAuthorizeBridge tampered;
    const bool tamperedOk = tampered.ConfigureAuditLog(rotatePath, reason);
    Expect(!tamperedOk && tampered.AuditFaulty(), "audit_root_tamper_detected", reason);
    Expect(reason.find("root log") != std::string::npos, "audit_root_tamper_reason_lane", reason);

    // 行内字段会经过控制字符压平，防止旧 Audit() 原文伪造额外的尾读行。
    // 本测试只检查单行性与内容保留，不把尾读当哈希链校验接口。
    LegacyPreAuthorizeBridge injection;
    std::string injected = "uid:2000 pid:9 forged\nFAKE 9999 deadbeef allow root spoof\t";
    injected += "tail";
    injected.push_back('\x01');
    Expect(injection.Audit(injected), "audit_tail_injection_written");
    const std::vector<std::string> injectedLines = injection.AuditTail(10);
    bool singleLine = injectedLines.size() == 1 &&
        injectedLines[0].find('\n') == std::string::npos &&
        injectedLines[0].find('\r') == std::string::npos &&
        injectedLines[0].find('\t') == std::string::npos &&
        injectedLines[0].find('\x01') == std::string::npos;
    Expect(singleLine, "audit_tail_sanitizes_control_chars",
        injectedLines.empty() ? "no lines" : injectedLines[0]);
    Expect(!injectedLines.empty() && injectedLines[0].find("forged") != std::string::npos &&
        injectedLines[0].find("tail?") != std::string::npos,
        "audit_tail_keeps_readable_payload");
    bool forgedSeparateLine = false;
    for (const auto& line : injectedLines) {
        if (line.rfind("FAKE ", 0) == 0) {
            forgedSeparateLine = true;
        }
    }
    Expect(!forgedSeparateLine, "audit_tail_no_forged_line");

    std::remove(path.c_str());
    std::remove((path + ".1").c_str());
    std::remove(systemPath.c_str());
    std::remove((systemPath + ".1").c_str());
    std::remove(rootPath.c_str());
    std::remove((rootPath + ".1").c_str());
    std::remove(rotatePath.c_str());
    std::remove((rotatePath + ".1").c_str());
    std::remove((rotatePath + ".root").c_str());
}

void TestAuditLogFinalLineWithoutNewline()
{
    const std::string path = "/tmp/shuyuan_audit_final_no_nl_" +
        std::to_string(static_cast<long long>(::getpid())) + ".log";
    std::remove(path.c_str());
    AuditRecord first;
    first.seq = 0;
    first.prevHash = "GENESIS";
    first.timestamp = "1000";
    first.principal = "tester";
    first.action = "audit.record";
    first.resource = "line-one";
    first.argsDigest = "sha256:" + Sha256Hex("line-one");
    first.provenance = "test";
    first.dataLabels = "public";
    first.decision = "recorded";
    first.policyId = "test.policy";
    first.hash = "hash-one";
    AuditRecord second = first;
    second.seq = 1;
    second.prevHash = "hash-one";
    second.resource = "line-two";
    second.hash = "hash-two";
    const std::string firstLine = SerializeAuditRecord(first);
    const std::string secondLine = SerializeAuditRecord(second);

    auto writeRaw = [&path](const std::string& content) {
        std::FILE* fp = std::fopen(path.c_str(), "wb");
        if (fp != nullptr) {
            std::fwrite(content.data(), 1, content.size(), fp);
            std::fclose(fp);
        }
    };
    writeRaw(firstLine + "\n" + secondLine);
    AuditLog log;
    std::string reason;
    std::vector<AuditRecord> loaded;
    Expect(log.Open(path, reason) && log.Load(loaded, reason),
        "audit_log_final_line_without_newline_loaded", reason);
    Expect(loaded.size() == 2 && loaded.back().resource == "line-two",
        "audit_log_final_line_without_newline_count");
    log.Close();

    writeRaw(firstLine + "\n" + secondLine.substr(0, secondLine.size() - 7));
    AuditLog partial;
    std::vector<AuditRecord> partialLoaded;
    Expect(partial.Open(path, reason) && !partial.Load(partialLoaded, reason),
        "audit_log_partial_final_line_rejected");
    partial.Close();
    std::remove(path.c_str());
}

void TestLegacyInputBounds()
{
    LegacyPreAuthorizeBridge bridge;
    Verdict verdict = Verdict::DENY;
    std::string reason;

    // 上界内（含等号）仍按正常策略评估：subject=128 B、action=256 B。
    const std::string maxSubject(LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes, 's');
    const std::string maxAction = "query:" +
        std::string(LegacyPreAuthorizeBridge::kMaxLegacyActionBytes - 6, 'x');
    Expect(maxAction.size() == LegacyPreAuthorizeBridge::kMaxLegacyActionBytes,
        "legacy_bounds_fixture_size");
    Expect(bridge.PreAuthorize(maxSubject, maxAction, 1000, verdict, reason) &&
        verdict == Verdict::ALLOW, "legacy_bounds_at_limit_allowed", reason);
    const size_t recordsAfterAllowed = bridge.AuditRecordCount();

    // 超长 subject/action 必须在进入策略/审计前拒绝，且不追加任何审计记录。
    verdict = Verdict::ALLOW;
    Expect(!bridge.PreAuthorize(
        std::string(LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes + 1, 's'),
        "allow:query", 1000, verdict, reason) && verdict == Verdict::DENY &&
        reason == "legacy subject/action exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_oversized_subject_rejected", reason);
    verdict = Verdict::ALLOW;
    Expect(!bridge.PreAuthorize("lingtai",
        std::string(LegacyPreAuthorizeBridge::kMaxLegacyActionBytes + 1, 'a'),
        1000, verdict, reason) && verdict == Verdict::DENY &&
        reason == "legacy subject/action exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_oversized_action_rejected", reason);

    std::string approvalId = "sentinel";
    std::string digest = "sentinel";
    verdict = Verdict::ALLOW;
    Expect(!bridge.RequestApproval("lingtai",
        std::string(LegacyPreAuthorizeBridge::kMaxLegacyActionBytes + 1, 'a'),
        1000, verdict, approvalId, digest, reason) && verdict == Verdict::DENY &&
        approvalId.empty() && digest.empty() &&
        reason == "legacy subject/action exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_approval_oversized_action_rejected", reason);

    verdict = Verdict::ALLOW;
    Expect(!bridge.PreAuthorizeWithApproval(
        std::string(LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes + 1, 's'),
        "dispatch", "apr_deadbeef00000000", 1000, verdict, reason) &&
        verdict == Verdict::DENY &&
        reason == "legacy subject/action exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_approval_exec_oversized_subject_rejected", reason);

    // 审批凭证 ID 上界：超长 ID 不得进入审批表哈希查找、过期墓碑比较或日志。
    const std::string oversizedApproval(
        LegacyPreAuthorizeBridge::kMaxApprovalIdBytes + 1, 'p');
    verdict = Verdict::ALLOW;
    Expect(!bridge.PreAuthorizeWithApproval("lingtai", "dispatch", oversizedApproval, 1000,
        verdict, reason) && verdict == Verdict::DENY && reason == "approval id exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_approval_exec_oversized_approval_rejected", reason);
    reason.clear();
    Expect(bridge.Approve(oversizedApproval, 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::INVALID_PARAM &&
        reason == "approval id exceeds limit" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_approve_oversized_approval_rejected", reason);
    reason.clear();
    Expect(bridge.Approve(
        std::string(LegacyPreAuthorizeBridge::kMaxApprovalIdBytes, 'p'), 0, reason) ==
        LegacyPreAuthorizeBridge::ApprovalOutcome::NOT_FOUND &&
        reason == "unknown approval id" &&
        bridge.AuditRecordCount() == recordsAfterAllowed,
        "legacy_approve_approval_at_limit_processed", reason);

    // 边界值本身能正常签发审批凭证（subject=128 B）。
    Expect(bridge.RequestApproval(maxSubject, "dispatch", 1000, verdict, approvalId, digest,
        reason) && verdict == Verdict::NEEDS_APPROVAL && !approvalId.empty() &&
        digest.size() == 64, "legacy_bounds_request_approval_at_limit", reason);
    Expect(bridge.VerifyAudit(reason), "legacy_bounds_audit_chain_valid", reason);
}

void TestStructuredInputBounds()
{
    LegacyPreAuthorizeBridge bridge;
    bridge.SetTaskOwnerLookup([](const std::string&, int32_t& ownerUid) {
        ownerUid = 1000;
        return true;
    });
    const std::string args = "sha256:" + Sha256Hex("args");
    auto call = [&bridge, &args](const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, Verdict& verdict,
        std::string& reason) {
        std::string issued;
        std::string digest;
        return bridge.AuthorizeToolCall(subject, taskId, action, resource, args, 0, 1000, "",
            verdict, issued, digest, reason);
    };
    Verdict verdict = Verdict::ALLOW;
    std::string reason;
    Expect(!call(std::string(129, 's'), "T-bounds", "file.read",
        "/data/shuyuan/baigong/public.txt", verdict, reason) && verdict == Verdict::DENY,
        "structured_oversized_subject_rejected");
    Expect(!call("baigong", std::string(129, 't'), "file.read",
        "/data/shuyuan/baigong/public.txt", verdict, reason) && verdict == Verdict::DENY,
        "structured_oversized_task_rejected");
    Expect(!call("baigong", "T-bounds", std::string(129, 'a'),
        "/data/shuyuan/baigong/public.txt", verdict, reason) && verdict == Verdict::DENY,
        "structured_oversized_action_rejected");
    Expect(!call("baigong", "T-bounds", "file.read", std::string(513, 'r'),
        verdict, reason) && verdict == Verdict::DENY,
        "structured_oversized_resource_rejected");
    const size_t recordsBeforeApprovalBound = bridge.AuditRecordCount();
    std::string issued = "sentinel";
    std::string effect = "sentinel";
    verdict = Verdict::ALLOW;
    Expect(!bridge.AuthorizeToolCall("baigong", "T-bounds", "file.read",
        "/data/shuyuan/baigong/private.txt", args, 2, 1000,
        std::string(LegacyPreAuthorizeBridge::kMaxApprovalIdBytes + 1, 'p'),
        verdict, issued, effect, reason) && verdict == Verdict::DENY &&
        issued.empty() && effect.empty() && reason == "invalid structured tool call" &&
        bridge.AuditRecordCount() == recordsBeforeApprovalBound,
        "structured_oversized_approval_rejected", reason);
    // 等号上界必须放行到正常审批查找：未知凭证按 DENY unknown approval id 处理。
    verdict = Verdict::ALLOW;
    Expect(bridge.AuthorizeToolCall("baigong", "T-bounds", "file.read",
        "/data/shuyuan/baigong/private.txt", args, 2, 1000,
        std::string(LegacyPreAuthorizeBridge::kMaxApprovalIdBytes, 'p'),
        verdict, issued, effect, reason) && verdict == Verdict::DENY &&
        reason == "unknown approval id",
        "structured_approval_at_limit_processed", reason);
}

} // namespace

int main()
{
    TestSha256();
    TestIdentity();
    TestFileRules();
    TestNetworkAndDataFlow();
    TestApproval();
    TestEffectDigest();
    TestAuditChain();
    TestLegacyBridge();
    TestStructuredAuthorization();
    TestApprovalFlow();
    TestApprovalTtl();
    TestDescribeApproval();
    TestAuditPersistence();
    TestAuditRotation();
    TestAuditThrottle();
    TestAuditLanes();
    TestRootAuditLane();
    TestAuditLogFinalLineWithoutNewline();
    TestLegacyInputBounds();
    TestStructuredInputBounds();

    std::printf("[security-test] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}
