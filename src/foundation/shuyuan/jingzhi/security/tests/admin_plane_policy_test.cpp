/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "admin_plane_policy.h"

#include <iostream>
#include <string>

using namespace OHOS::Shuyuan::Security;

namespace {
int total = 0;
int failed = 0;

void Check(bool condition, const std::string& name) {
    ++total;
    if (!condition) {
        ++failed;
        std::cout << "FAIL: " << name << "\n";
    }
}

void InitPolicy(AdminPlanePolicy& policy, const std::string& version = "admin-policy-v1",
    uint64_t generation = 1) {
    std::string reason;
    Check(policy.SetPolicyVersion(version, generation, reason), "policy version initialized");
}

void AddSession(AdminPlanePolicy& policy, const std::string& sessionId, int32_t uid,
    int64_t issued = 900, int64_t expires = 1200) {
    std::string reason;
    AdminSession session;
    session.sessionId = sessionId;
    session.subjectUid = uid;
    session.issuedAtEpoch = issued;
    session.expiresAtEpoch = expires;
    Check(policy.InstallSession(session, reason), "session installed: " + sessionId);
}

AdminGrant SystemGrant() {
    AdminGrant g;
    g.grantId = "grant-service-restart-1";
    g.subjectUid = 1000;
    g.sessionId = "sess-admin-1";
    g.action = "service.restart";
    g.resource = "unit:lingzhong.service";
    g.argsDigest = std::string(64, 'a');
    g.policyVersion = "admin-policy-v1";
    g.issuedAtEpoch = 1000;
    g.expiresAtEpoch = 1060;
    g.maxUses = 1;
    g.requesterId = "uid:1000";
    g.approverId = "human:alice";
    g.requesterOrigin = "proc:1000";
    g.approverOrigin = "proc:2000";
    return g;
}

AdminActionRequest RequestFor(const AdminGrant& g, int64_t now = 1010) {
    AdminActionRequest r;
    r.callerUid = g.subjectUid;
    r.sessionId = g.sessionId;
    r.action = g.action;
    r.resource = g.resource;
    r.argsDigest = g.argsDigest;
    r.policyVersion = g.policyVersion;
    r.nowEpoch = now;
    return r;
}

AdminGrant RootBreakGlassGrant() {
    AdminGrant g = SystemGrant();
    g.grantId = "grant-root-breakglass-1";
    g.subjectUid = 0;
    g.action = "log.export";
    g.resource = "audit:trusted";
    g.argsDigest = std::string(64, 'b');
    g.breakGlass = true;
    g.requesterId = "uid:0";
    g.approverId = "human:alice";
    g.witnessId = "human:bob";
    g.requesterOrigin = "proc:100";
    g.approverOrigin = "proc:200";
    g.witnessOrigin = "proc:300";
    return g;
}

void TestEmptyAllowlistDefaultDeny() {
    AdminPlanePolicy policy;
    AdminPolicyDecision d = policy.Evaluate(RequestFor(SystemGrant()));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.policy.uninitialized",
        "uninitialized policy denies before version setup");
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AddSession(policy, "sess-root-1", 0);
    AddSession(policy, "sess-operator-1", 2000);
    Check(policy.GrantCount() == 0, "policy starts with empty allowlist");

    AdminGrant g = SystemGrant();
    AdminActionRequest req = RequestFor(g);
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.default_deny",
        "system denied by empty allowlist");

    req.sessionId = "sess-root-1";
    req.callerUid = 0;
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.default_deny",
        "root denied by empty allowlist");

    req.sessionId = "sess-operator-1";
    req.callerUid = 2000;
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY, "non-admin uid denied by empty allowlist");
}

void TestExactGrantAndSingleUse() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    std::string reason;
    Check(policy.InstallGrant(g, reason), "valid system grant installed");
    Check(policy.GrantCount() == 1, "grant count reflects install");

    AdminActionRequest req = RequestFor(g);
    AdminPolicyDecision d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::ALLOW && d.grantId == g.grantId,
        "exact matching grant allowed");
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.exhausted",
        "single-use grant rejected on replay");

    AdminGrant multi = SystemGrant();
    multi.grantId = "grant-multi";
    multi.action = "service.reload";
    multi.maxUses = 2;
    Check(policy.InstallGrant(multi, reason), "multi-use grant installed");
    d = policy.Evaluate(RequestFor(multi));
    Check(d.verdict == AdminVerdict::ALLOW, "multi-use grant first use allowed");
    d = policy.Evaluate(RequestFor(multi));
    Check(d.verdict == AdminVerdict::ALLOW, "multi-use grant second use allowed");
    d = policy.Evaluate(RequestFor(multi));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.exhausted",
        "multi-use grant exhausted after max_uses");
}

void TestMismatchDenied() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    std::string reason;
    Check(policy.InstallGrant(g, reason), "baseline grant installed for mismatch tests");
    AdminActionRequest base = RequestFor(g);

    AdminActionRequest r = base;
    r.callerUid = 0;
    Check(policy.Evaluate(r).policyId == "admin.session.subject_mismatch",
        "uid mismatch denied by session binding");
    r = base;
    r.sessionId = "sess-other";
    Check(policy.Evaluate(r).policyId == "admin.session.unknown",
        "forged session denied");
    r = base;
    r.action = "service.stop";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "action mismatch denied");
    r = base;
    r.resource = "unit:other.service";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "resource mismatch denied");
    r = base;
    r.argsDigest = std::string(64, 'c');
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "args_digest mismatch denied");
    r = base;
    r.policyVersion = "admin-policy-v2";
    Check(policy.Evaluate(r).policyId == "admin.policy.version_mismatch",
        "policy_version mismatch denied");

    // 前面所有不匹配请求不应消耗原 grant。
    Check(policy.Evaluate(base).verdict == AdminVerdict::ALLOW,
        "non-matching requests do not consume grant");
}

void TestExpiryAndNotYetValid() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    g.grantId = "grant-window";
    g.maxUses = 4;
    std::string reason;
    Check(policy.InstallGrant(g, reason), "grant with validity window installed");

    AdminActionRequest r = RequestFor(g, 999);
    AdminPolicyDecision d = policy.Evaluate(r);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.not_yet_valid",
        "request before issuedAt denied");

    r = RequestFor(g, 1000);
    Check(policy.Evaluate(r).verdict == AdminVerdict::ALLOW, "request at issuedAt allowed");

    r = RequestFor(g, 1059);
    Check(policy.Evaluate(r).verdict == AdminVerdict::ALLOW, "request before expiresAt allowed");

    r = RequestFor(g, 1060);
    d = policy.Evaluate(r);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.expired",
        "request at expiresAt denied");
}

void TestGrantValidation() {
    std::string reason;

    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    g.grantId = "bad id";
    Check(!policy.InstallGrant(g, reason), "bad grant id rejected");
    g = SystemGrant();
    g.sessionId = "sess/*";
    Check(!policy.InstallGrant(g, reason), "wildcard session rejected");
    g = SystemGrant();
    g.action = "service.*";
    Check(!policy.InstallGrant(g, reason), "wildcard action rejected");
    g = SystemGrant();
    g.action = "service";
    Check(!policy.InstallGrant(g, reason), "single-segment action rejected");
    g = SystemGrant();
    g.action = "shell.exec";
    Check(!policy.InstallGrant(g, reason), "shell.exec cannot be allowlisted");
    g = SystemGrant();
    g.action = "process.exec";
    Check(!policy.InstallGrant(g, reason), "process.exec cannot be allowlisted");
    g = SystemGrant();
    g.action = "policy.write";
    Check(!policy.InstallGrant(g, reason), "policy.write cannot be allowlisted");
    g = SystemGrant();
    g.action = "policy.update";
    Check(!policy.InstallGrant(g, reason), "policy.update cannot be allowlisted");
    g = SystemGrant();
    g.action = "audit.delete";
    Check(!policy.InstallGrant(g, reason), "audit.delete cannot be allowlisted");
    g = SystemGrant();
    g.action = "setenforce.set";
    Check(!policy.InstallGrant(g, reason), "setenforce.set cannot be allowlisted");
    g = SystemGrant();
    g.action = "Service.Restart";
    Check(!policy.InstallGrant(g, reason), "uppercase action rejected");

    g = SystemGrant();
    g.resource = "";
    Check(!policy.InstallGrant(g, reason), "empty resource rejected");
    g = SystemGrant();
    g.resource = "unit:*";
    Check(!policy.InstallGrant(g, reason), "wildcard resource rejected");
    g = SystemGrant();
    g.resource = "/data/../etc/shadow";
    Check(!policy.InstallGrant(g, reason), "dotdot resource rejected");
    g = SystemGrant();
    g.resource = "line\nbreak";
    Check(!policy.InstallGrant(g, reason), "control character resource rejected");
    g = SystemGrant();
    g.resource = std::string(513, 'x');
    Check(!policy.InstallGrant(g, reason), "oversized resource rejected");

    g = SystemGrant();
    g.argsDigest = std::string(64, 'A');
    Check(!policy.InstallGrant(g, reason), "uppercase args digest rejected");
    g = SystemGrant();
    g.argsDigest = std::string(63, 'a');
    Check(!policy.InstallGrant(g, reason), "short args digest rejected");
    g = SystemGrant();
    g.policyVersion = "";
    Check(!policy.InstallGrant(g, reason), "empty policy version rejected");
    g = SystemGrant();
    g.policyVersion = "admin-policy-old";
    Check(!policy.InstallGrant(g, reason), "stale policy version grant rejected");
    g = SystemGrant();
    g.subjectUid = -1;
    Check(!policy.InstallGrant(g, reason), "negative subject uid rejected");
    g = SystemGrant();
    g.expiresAtEpoch = g.issuedAtEpoch;
    Check(!policy.InstallGrant(g, reason), "zero ttl rejected");
    g = SystemGrant();
    g.expiresAtEpoch = g.issuedAtEpoch + kMaxAdminGrantTtlSeconds + 1;
    Check(!policy.InstallGrant(g, reason), "ttl over limit rejected");
    g = SystemGrant();
    g.maxUses = 0;
    Check(!policy.InstallGrant(g, reason), "zero max_uses rejected");
    g = SystemGrant();
    g.maxUses = kMaxAdminGrantUses + 1;
    Check(!policy.InstallGrant(g, reason), "over-limit max_uses rejected");

    g = SystemGrant();
    g.requesterId = "";
    Check(!policy.InstallGrant(g, reason), "empty requester rejected");
    g = SystemGrant();
    g.approverId = "";
    Check(!policy.InstallGrant(g, reason), "empty approver rejected");
    g = SystemGrant();
    g.approverId = g.requesterId;
    Check(!policy.InstallGrant(g, reason), "approver equal to requester rejected");
    g = SystemGrant();
    g.approverId = "uid:1000";
    Check(!policy.InstallGrant(g, reason), "approver equal to subject uid rejected");
    g = SystemGrant();
    g.requesterOrigin = "";
    Check(!policy.InstallGrant(g, reason), "empty requester origin rejected");
    g = SystemGrant();
    g.approverOrigin = "";
    Check(!policy.InstallGrant(g, reason), "empty approver origin rejected");
    g = SystemGrant();
    g.approverOrigin = g.requesterOrigin;
    Check(!policy.InstallGrant(g, reason), "same-origin approver rejected");
    Check(policy.GrantCount() == 0, "rejected grants never enter policy");
}

void TestRootBreakGlassAndApproval() {
    std::string reason;
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 0);

    AdminGrant g = SystemGrant();
    g.subjectUid = 0;
    g.requesterId = "uid:0";
    g.action = "log.export";
    g.resource = "audit:trusted";
    Check(!policy.InstallGrant(g, reason), "root without break_glass rejected");

    g = RootBreakGlassGrant();
    g.witnessId = "";
    Check(!policy.InstallGrant(g, reason), "break_glass without witness rejected");

    g = RootBreakGlassGrant();
    g.witnessId = g.approverId;
    Check(!policy.InstallGrant(g, reason), "witness equal to approver rejected");

    g = RootBreakGlassGrant();
    g.witnessId = g.requesterId;
    Check(!policy.InstallGrant(g, reason), "witness equal to requester rejected");

    g = RootBreakGlassGrant();
    g.witnessOrigin = "";
    Check(!policy.InstallGrant(g, reason), "break_glass without witness origin rejected");

    g = RootBreakGlassGrant();
    g.witnessOrigin = g.approverOrigin;
    Check(!policy.InstallGrant(g, reason), "witness sharing approver origin rejected");

    g = RootBreakGlassGrant();
    g.witnessOrigin = g.requesterOrigin;
    Check(!policy.InstallGrant(g, reason), "witness sharing requester origin rejected");

    g = RootBreakGlassGrant();
    g.maxUses = 2;
    Check(!policy.InstallGrant(g, reason), "break_glass multi-use rejected");

    g = RootBreakGlassGrant();
    g.approverId = "uid:0";
    Check(!policy.InstallGrant(g, reason), "root self-approval rejected");

    g = RootBreakGlassGrant();
    Check(policy.InstallGrant(g, reason), "valid root break_glass installed");
    AdminActionRequest req = RequestFor(g);
    AdminPolicyDecision d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::ALLOW && d.grantId == g.grantId,
        "root break_glass grants one exact action");
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.exhausted",
        "root break_glass cannot be replayed");
}

void TestTrustedSessionBinding() {
    std::string reason;
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000, 900, 1200);
    AddSession(policy, "sess-short", 1000, 900, 1000);
    AddSession(policy, "sess-future", 1000, 1100, 1200);

    AdminGrant g = SystemGrant();
    Check(policy.InstallGrant(g, reason), "session-bound grant installed");

    AdminActionRequest forged = RequestFor(g, 950);
    forged.sessionId = "sess-forged";
    AdminPolicyDecision d = policy.Evaluate(forged);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.unknown",
        "forged/unknown session denied");

    AdminActionRequest wrongUid = RequestFor(g, 950);
    wrongUid.callerUid = 0;
    d = policy.Evaluate(wrongUid);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.subject_mismatch",
        "session uid mismatch denied");

    AdminActionRequest future = RequestFor(g, 950);
    future.sessionId = "sess-future";
    d = policy.Evaluate(future);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.not_yet_valid",
        "future session denied before issuedAt");

    AdminActionRequest expired = RequestFor(g, 1000);
    expired.sessionId = "sess-short";
    d = policy.Evaluate(expired);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.expired",
        "expired session denied");

    AddSession(policy, "sess-revoked", 1000);
    policy.RevokeSession("sess-revoked");
    AdminActionRequest revoked = RequestFor(g, 1001);
    revoked.sessionId = "sess-revoked";
    d = policy.Evaluate(revoked);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.revoked",
        "revoked session denied");
    AdminSession reinstall{"sess-revoked", 1000, 900, 1200};
    Check(!policy.InstallSession(reinstall, reason), "revoked session id cannot be reinstalled");

    d = policy.Evaluate(RequestFor(g, 1002));
    Check(d.verdict == AdminVerdict::ALLOW, "valid bound session grants exact action");
}

void TestClockRollback() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    g.grantId = "grant-clock";
    g.maxUses = 4;
    std::string reason;
    Check(policy.InstallGrant(g, reason), "clock test grant installed");

    Check(policy.Evaluate(RequestFor(g, 1010)).verdict == AdminVerdict::ALLOW,
        "clock baseline request allowed");
    AdminPolicyDecision d = policy.Evaluate(RequestFor(g, 1009));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.clock.rollback",
        "clock rollback denied");
    Check(policy.Evaluate(RequestFor(g, 1011)).verdict == AdminVerdict::ALLOW,
        "time after rollback attempt allowed");
    d = policy.Evaluate(RequestFor(g, 1010));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.clock.rollback",
        "time behind high-water mark denied");
}

void TestClockHighWaterNotPoisonedByDeniedRequests() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    g.grantId = "grant-watermark";
    g.maxUses = 16;
    std::string reason;
    Check(policy.InstallGrant(g, reason), "watermark test grant installed");

    // D1076 / CR-049：未安装会话 + 未来时间 → DENY，且不得推进时钟高水位。
    AdminActionRequest unknown = RequestFor(g, 4000000000LL);
    unknown.sessionId = "sess-unknown";
    AdminPolicyDecision d = policy.Evaluate(unknown);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.unknown",
        "unknown session with future time denied");
    Check(policy.Evaluate(RequestFor(g, 1010)).verdict == AdminVerdict::ALLOW,
        "valid request after unknown-session poison still allowed");

    // 已撤销会话 + 未来时间 → DENY，不推进。
    AddSession(policy, "sess-admin-revoked", 1000);
    policy.RevokeSession("sess-admin-revoked");
    AdminActionRequest revoked = RequestFor(g, 4000000000LL);
    revoked.sessionId = "sess-admin-revoked";
    d = policy.Evaluate(revoked);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.revoked",
        "revoked session with future time denied");
    Check(policy.Evaluate(RequestFor(g, 1011)).verdict == AdminVerdict::ALLOW,
        "valid request after revoked-session poison still allowed");

    // 会话主体与 callerUid 不符 + 未来时间 → DENY，不推进。
    AddSession(policy, "sess-admin-other", 1001);
    AdminActionRequest mismatch = RequestFor(g, 4000000000LL);
    mismatch.sessionId = "sess-admin-other";
    d = policy.Evaluate(mismatch);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.subject_mismatch",
        "subject mismatch with future time denied");
    Check(policy.Evaluate(RequestFor(g, 1012)).verdict == AdminVerdict::ALLOW,
        "valid request after subject-mismatch poison still allowed");

    // 已过期会话 + 未来时间 → DENY，不推进。
    AddSession(policy, "sess-admin-expired", 1000);
    AdminActionRequest expiredSession = RequestFor(g, 1300);
    expiredSession.sessionId = "sess-admin-expired";
    d = policy.Evaluate(expiredSession);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.session.expired",
        "expired session with future time denied");
    Check(policy.Evaluate(RequestFor(g, 1013)).verdict == AdminVerdict::ALLOW,
        "valid request after expired-session poison still allowed");

    // 合法会话但无匹配 grant（default deny）+ 未来时间（仍在会话有效期内）→ DENY，不推进。
    AdminActionRequest noGrant = RequestFor(g, 1150);
    noGrant.action = "service.reload";
    d = policy.Evaluate(noGrant);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.default_deny",
        "no-grant request with future time default denied");
    Check(policy.Evaluate(RequestFor(g, 1014)).verdict == AdminVerdict::ALLOW,
        "valid request after default-deny poison still allowed");

    // grant 已过期（会话仍在有效期内）+ 未来时间 → DENY，不推进高水位到过期点之后。
    d = policy.Evaluate(RequestFor(g, 1100));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.grant.expired",
        "expired grant with future time denied");
    Check(policy.Evaluate(RequestFor(g, 1015)).verdict == AdminVerdict::ALLOW,
        "valid request after expired-grant denial still allowed");

    // 只有真正放行的请求才推进水位：1015 放行后，1014 回拨仍被拒。
    d = policy.Evaluate(RequestFor(g, 1014));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.clock.rollback",
        "rollback behind last allowed request still denied");
}

void TestPolicyVersionRollback() {
    std::string reason;
    AdminPlanePolicy policy;
    Check(policy.SetPolicyVersion("admin-policy-v1", 1, reason), "policy version v1 installed");
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    g.maxUses = 2;
    Check(policy.InstallGrant(g, reason), "grant installed under policy v1");
    Check(policy.Evaluate(RequestFor(g, 1010)).verdict == AdminVerdict::ALLOW,
        "grant under v1 allowed");

    Check(!policy.SetPolicyVersion("admin-policy-v1", 1, reason),
        "same policy generation rejected");
    Check(!policy.SetPolicyVersion("admin-policy-v0", 1, reason),
        "policy generation rollback rejected");
    Check(!policy.SetPolicyVersion("admin-policy-v0", 0, reason),
        "zero policy generation rejected");
    Check(!policy.SetPolicyVersion("bad version", 2, reason),
        "invalid policy version label rejected");

    Check(policy.SetPolicyVersion("admin-policy-v2", 2, reason), "policy generation v2 accepted");
    Check(policy.GrantCount() == 0, "policy version switch clears old grants");
    Check(policy.PolicyGeneration() == 2, "policy generation reflected");
    AdminPolicyDecision d = policy.Evaluate(RequestFor(g, 1011));
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.policy.version_mismatch",
        "request with old policy version denied");
    Check(!policy.InstallGrant(g, reason), "grant bound to old policy version rejected");
    Check(!policy.SetPolicyVersion("admin-policy-v1", 1, reason),
        "rollback to v1 after v2 rejected");
}

void TestRevokeFreezeDedup() {
    std::string reason;
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AddSession(policy, "sess-admin-2", 1000);

    AdminGrant g = SystemGrant();
    g.grantId = "grant-a";
    Check(policy.InstallGrant(g, reason), "grant-a installed");
    AdminGrant dup = g;
    dup.grantId = "grant-b";
    Check(!policy.InstallGrant(dup, reason), "duplicate exact action grant rejected");
    dup = g;
    dup.action = "service.reload";
    Check(!policy.InstallGrant(dup, reason), "duplicate grant id rejected");
    Check(policy.GrantCount() == 1, "failed duplicate installs do not change grant count");

    dup = g;
    dup.grantId = "grant-b";
    dup.action = "service.reload";
    Check(policy.InstallGrant(dup, reason), "different id + different action accepted");
    Check(policy.GrantCount() == 2, "two distinct grants installed");

    policy.RevokeGrant("grant-a");
    Check(policy.Evaluate(RequestFor(g)).verdict == AdminVerdict::DENY, "revoked grant denied");
    Check(!policy.InstallGrant(g, reason), "revoked grant id cannot be reinstalled");

    AdminGrant otherSession = SystemGrant();
    otherSession.grantId = "grant-session-2";
    otherSession.sessionId = "sess-admin-2";
    otherSession.action = "pkg.update";
    otherSession.resource = "pkg:shuyuan-core";
    otherSession.argsDigest = std::string(64, 'd');
    Check(policy.InstallGrant(otherSession, reason), "second session grant installed");
    policy.RevokeSession("sess-admin-2");
    Check(policy.Evaluate(RequestFor(otherSession)).verdict == AdminVerdict::DENY,
        "session revocation denies session grant");

    policy.Freeze();
    Check(policy.Evaluate(RequestFor(dup)).verdict == AdminVerdict::DENY, "frozen policy denies");
    policy.Reset();
    Check(policy.GrantCount() == 0 && policy.SessionCount() == 0,
        "reset clears grants and sessions");
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    Check(policy.InstallGrant(g, reason), "reset clears revoked tombstone and frozen state");
    AdminActionRequest bad = RequestFor(g);
    bad.nowEpoch = 0;
    AdminPolicyDecision d = policy.Evaluate(bad);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.request.invalid",
        "zero/trusted time missing rejected");
}

void TestRequestValidation() {
    AdminPlanePolicy policy;
    InitPolicy(policy);
    AddSession(policy, "sess-admin-1", 1000);
    AdminGrant g = SystemGrant();
    std::string reason;
    Check(policy.InstallGrant(g, reason), "baseline grant installed");

    AdminActionRequest base = RequestFor(g);
    AdminActionRequest r = base;
    r.callerUid = -1;
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "negative caller uid rejected");
    r = base;
    r.sessionId = "";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "empty session rejected");
    r = base;
    r.action = "shell.exec";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "shell action rejected at request");
    r = base;
    r.resource = "unit:*";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "wildcard resource rejected at request");
    r = base;
    r.argsDigest = "short";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "bad digest rejected at request");
    r = base;
    r.policyVersion = "";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "empty policy version rejected at request");
}

}  // namespace

int main() {
    TestEmptyAllowlistDefaultDeny();
    TestExactGrantAndSingleUse();
    TestMismatchDenied();
    TestExpiryAndNotYetValid();
    TestGrantValidation();
    TestRootBreakGlassAndApproval();
    TestTrustedSessionBinding();
    TestClockRollback();
    TestClockHighWaterNotPoisonedByDeniedRequests();
    TestPolicyVersionRollback();
    TestRevokeFreezeDedup();
    TestRequestValidation();
    std::cout << "[admin-plane-policy-test] result=" << (failed == 0 ? "PASS" : "FAIL")
              << " total=" << total << " failed=" << failed << "\n";
    return failed == 0 ? 0 : 1;
}