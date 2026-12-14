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

void TestAuditPersistence()
{
    const std::string path = "/tmp/shuyuan_audit_test_" + std::to_string(::getpid()) + ".log";
    std::remove(path.c_str());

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
    Expect(onDisk.size() == writtenCount, "audit_log_lines_match_memory",
        "disk=" + std::to_string(onDisk.size()) + " mem=" + std::to_string(writtenCount));
    Expect(!onDisk.empty() && onDisk.back().resource == "persist probe one",
        "audit_log_last_line_is_text_record");
    reader.Close();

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
    TestAuditPersistence();

    std::printf("[security-test] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}
