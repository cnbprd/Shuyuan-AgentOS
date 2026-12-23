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
    return g;
}

void TestEmptyAllowlistDefaultDeny() {
    AdminPlanePolicy policy;
    Check(policy.GrantCount() == 0, "policy starts with empty allowlist");

    AdminGrant g = SystemGrant();
    AdminActionRequest req = RequestFor(g);
    AdminPolicyDecision d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.default_deny",
        "system denied by empty allowlist");

    req.callerUid = 0;
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.default_deny",
        "root denied by empty allowlist");

    req.callerUid = 2000;
    d = policy.Evaluate(req);
    Check(d.verdict == AdminVerdict::DENY, "non-admin uid denied by empty allowlist");
}

void TestExactGrantAndSingleUse() {
    AdminPlanePolicy policy;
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
    AdminGrant g = SystemGrant();
    std::string reason;
    Check(policy.InstallGrant(g, reason), "baseline grant installed for mismatch tests");
    AdminActionRequest base = RequestFor(g);

    AdminActionRequest r = base;
    r.callerUid = 0;
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "uid mismatch denied");
    r = base;
    r.sessionId = "sess-other";
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "session mismatch denied");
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
    Check(policy.Evaluate(r).verdict == AdminVerdict::DENY, "policy_version mismatch denied");

    // 前面所有不匹配请求不应消耗原 grant。
    Check(policy.Evaluate(base).verdict == AdminVerdict::ALLOW,
        "non-matching requests do not consume grant");
}

void TestExpiryAndNotYetValid() {
    AdminPlanePolicy policy;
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
    Check(policy.GrantCount() == 0, "rejected grants never enter policy");
}

void TestRootBreakGlassAndApproval() {
    std::string reason;
    AdminPlanePolicy policy;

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

void TestRevokeFreezeDedup() {
    std::string reason;
    AdminPlanePolicy policy;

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
    Check(policy.GrantCount() == 0, "reset clears grants");
    Check(policy.InstallGrant(g, reason), "reset clears revoked tombstone and frozen state");
    AdminActionRequest bad = RequestFor(g);
    bad.nowEpoch = 0;
    AdminPolicyDecision d = policy.Evaluate(bad);
    Check(d.verdict == AdminVerdict::DENY && d.policyId == "admin.request.invalid",
        "zero/trusted time missing rejected");
}

void TestRequestValidation() {
    AdminPlanePolicy policy;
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
    TestRevokeFreezeDedup();
    TestRequestValidation();
    std::cout << "[admin-plane-policy-test] result=" << (failed == 0 ? "PASS" : "FAIL")
              << " total=" << total << " failed=" << failed << "\n";
    return failed == 0 ? 0 : 1;
}