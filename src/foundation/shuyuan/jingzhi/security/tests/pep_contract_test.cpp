/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "pep_contract.h"
#include "skill_gateway_policy.h"
#include "system_guard_policy.h"

#include <cstdint>
#include <iostream>
#include <string>
#include <vector>

using namespace OHOS::Shuyuan::Security;
namespace SG = OHOS::Shuyuan::SkillGateway;

namespace {

int g_total = 0;
int g_failed = 0;

void Check(bool condition, const std::string& name) {
    ++g_total;
    if (!condition) {
        ++g_failed;
        std::cerr << "FAIL: " << name << std::endl;
    }
}

std::string Hex64(char ch) {
    return std::string(64, ch);
}

class FakeProvider : public TrustedContextProvider {
public:
    bool available = true;
    TrustedContext context;
    PolicyStoreState store;

    bool Acquire(const PeerCredential& peer, TrustedContext& out, PolicyStoreState& outStore,
        std::string& error) override {
        (void)peer;
        if (!available) {
            error = "fake trusted context provider unavailable";
            return false;
        }
        out = context;
        outStore = store;
        return true;
    }
};

PeerCredential MakePeer() {
    PeerCredential peer;
    peer.uid = 1000;
    peer.pid = 4242;
    peer.selinuxDomain = "u:r:admin_pep_test:s0";
    peer.bootId = "boot-0001";
    return peer;
}

TrustedContext MakeContext() {
    TrustedContext ctx;
    ctx.subjectUid = 1000;
    ctx.subjectPid = 4242;
    ctx.selinuxDomain = "u:r:admin_pep_test:s0";
    ctx.sessionId = "sess-trusted-1";
    ctx.issuedAtEpoch = 1000;
    ctx.expiresAtEpoch = 1600;
    ctx.requesterOrigin = "proc:1000";
    ctx.approverOrigin = "proc:2000";
    ctx.witnessOrigin = "proc:3000";
    ctx.nowEpoch = 1010;
    ctx.policyVersion = "pep-v1";
    ctx.policyGeneration = 1;
    ctx.bootId = "boot-0001";
    ctx.sessionRevoked = false;
    ctx.policyCoreDomain = "u:r:jingzhi_pdp:s0";
    return ctx;
}

PolicyStoreState MakeStore() {
    PolicyStoreState store;
    store.signatureValid = true;
    store.readOnlyMounted = true;
    store.version = "pep-v1";
    store.generation = 1;
    store.policyCoreDomain = "u:r:jingzhi_pdp:s0";
    store.callerDomain = "u:r:admin_pep_test:s0";
    return store;
}

PepRequest MakeRequest(const std::string& action = "service.restart") {
    PepRequest request;
    request.actionClass = PepActionClass::ADMIN;
    request.pdpVerdict = PdpVerdict::ALLOW;
    request.action = action;
    request.resource = "unit:demo.service";
    request.argsDigest = Hex64('a');
    request.provenance = "persona:test";
    return request;
}

PepDecision EvalOnce(const TrustedContext& ctx, const PolicyStoreState& store,
    const PepRequest& request, const PeerCredential& peer) {
    FakeProvider provider;
    provider.context = ctx;
    provider.store = store;
    PepContractEvaluator evaluator(&provider);
    return evaluator.Evaluate(peer, request);
}

bool EvalDenied(const TrustedContext& ctx, const PolicyStoreState& store,
    const PepRequest& request, const PeerCredential& peer, const std::string& name) {
    const PepDecision decision = EvalOnce(ctx, store, request, peer);
    const bool ok = decision.verdict == PepVerdict::DENY;
    Check(ok, name + " -> DENY, got " + std::to_string(static_cast<int>(decision.verdict)) +
            " policyId=" + decision.policyId + " reason=" + decision.reason);
    return ok;
}

AppPackage MakeAppPackage(AppSource source, bool signatureVerified, bool storeApproved,
    bool adminApproved) {
    AppIdentity identity;
    identity.appId = "com.example.app";
    identity.version = "1.0.0";
    identity.publisher = "example";
    identity.payloadDigest = Hex64('a');
    identity.source = source;
    identity.signatureVerified = signatureVerified;
    identity.storeApproved = storeApproved;
    identity.adminApproved = adminApproved;
    AppPackage package;
    package.identity = identity;
    package.observedPayloadDigest = identity.payloadDigest;
    return package;
}

void TestP1ProviderUnavailable() {
    const PeerCredential peer = MakePeer();
    const PepRequest request = MakeRequest();
    PepContractEvaluator nullEvaluator(nullptr);
    Check(nullEvaluator.Evaluate(peer, request).policyId == "pep.provider.unavailable",
        "P1 null provider denied");

    FakeProvider provider;
    provider.available = false;
    PepContractEvaluator evaluator(&provider);
    const PepDecision decision = evaluator.Evaluate(peer, request);
    Check(decision.verdict == PepVerdict::DENY &&
            decision.policyId == "pep.provider.unavailable",
        "P1 unavailable provider denied without default context");
}

void TestP2TrustedContextBinding() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();

    Check(EvalOnce(MakeContext(), store, MakeRequest(), peer).verdict == PepVerdict::ALLOW,
        "P2 baseline trusted context allowed");

    PepRequest forgedSession = MakeRequest();
    forgedSession.declaredSessionId = "sess-forged";
    EvalDenied(MakeContext(), store, forgedSession, peer, "P2 forged sessionId");

    PepRequest forgedUid = MakeRequest();
    forgedUid.declaredUid = 2000;
    EvalDenied(MakeContext(), store, forgedUid, peer, "P2 declared uid mismatch");

    PepRequest forgedPid = MakeRequest();
    forgedPid.declaredPid = 9999;
    EvalDenied(MakeContext(), store, forgedPid, peer, "P2 declared pid mismatch");

    PepRequest forgedDomain = MakeRequest();
    forgedDomain.declaredDomain = "u:r:untrusted_app:s0";
    EvalDenied(MakeContext(), store, forgedDomain, peer, "P2 declared domain mismatch");

    PepRequest forgedOrigin = MakeRequest();
    forgedOrigin.declaredRequesterOrigin = "proc:9999";
    EvalDenied(MakeContext(), store, forgedOrigin, peer, "P2 declared origin mismatch");

    PepRequest forgedPolicy = MakeRequest();
    forgedPolicy.declaredPolicyGeneration = 99;
    EvalDenied(MakeContext(), store, forgedPolicy, peer, "P2 declared policy generation mismatch");

    PepRequest forgedNow = MakeRequest();
    forgedNow.declaredNowEpoch = 999999;
    EvalDenied(MakeContext(), store, forgedNow, peer, "P2 declared nowEpoch mismatch");

    TrustedContext peerMismatch = MakeContext();
    peerMismatch.subjectUid = 2000;
    EvalDenied(peerMismatch, store, MakeRequest(), peer, "P2 context uid differs from peer");

    TrustedContext pidMismatch = MakeContext();
    pidMismatch.subjectPid = 9999;
    EvalDenied(pidMismatch, store, MakeRequest(), peer, "P2 context pid differs from peer");

    TrustedContext domainMismatch = MakeContext();
    domainMismatch.selinuxDomain = "u:r:other:s0";
    EvalDenied(domainMismatch, store, MakeRequest(), peer, "P2 context domain differs from peer");

    TrustedContext bootMismatch = MakeContext();
    bootMismatch.bootId = "boot-9999";
    EvalDenied(bootMismatch, store, MakeRequest(), peer, "P2 context boot_id differs from peer");

    TrustedContext missingSession = MakeContext();
    missingSession.sessionId.clear();
    EvalDenied(missingSession, store, MakeRequest(), peer, "P2 missing session");

    TrustedContext revoked = MakeContext();
    revoked.sessionRevoked = true;
    EvalDenied(revoked, store, MakeRequest(), peer, "P2 revoked session");

    TrustedContext expired = MakeContext();
    expired.expiresAtEpoch = 1010;
    EvalDenied(expired, store, MakeRequest(), peer, "P2 expired session");

    TrustedContext notYetValid = MakeContext();
    notYetValid.issuedAtEpoch = 1020;
    notYetValid.expiresAtEpoch = 1600;
    EvalDenied(notYetValid, store, MakeRequest(), peer, "P2 not-yet-valid session");

    TrustedContext tooLong = MakeContext();
    tooLong.expiresAtEpoch = tooLong.issuedAtEpoch + 901;
    EvalDenied(tooLong, store, MakeRequest(), peer, "P2 session TTL over 900s");

    PeerCredential incompletePeer = MakePeer();
    incompletePeer.selinuxDomain.clear();
    EvalDenied(MakeContext(), store, MakeRequest(), incompletePeer, "P2 peer missing domain");
}

void TestP3ClockAndPolicyRollback() {
    FakeProvider provider;
    provider.context = MakeContext();
    provider.store = MakeStore();
    PepContractEvaluator evaluator(&provider);
    const PeerCredential peer = MakePeer();

    Check(evaluator.Evaluate(peer, MakeRequest()).verdict == PepVerdict::ALLOW,
        "P3 baseline clock and policy generation accepted");

    provider.context.nowEpoch = 1009;
    PepDecision clock = evaluator.Evaluate(peer, MakeRequest());
    Check(clock.verdict == PepVerdict::DENY && clock.policyId == "pep.clock.rollback",
        "P3 monotonic time rollback denied");

    FakeProvider versionProvider;
    versionProvider.context = MakeContext();
    versionProvider.context.policyVersion = "pep-v2";
    versionProvider.context.policyGeneration = 2;
    versionProvider.store = MakeStore();
    versionProvider.store.version = "pep-v2";
    versionProvider.store.generation = 2;
    PepContractEvaluator versionEvaluator(&versionProvider);
    Check(versionEvaluator.Evaluate(peer, MakeRequest()).verdict == PepVerdict::ALLOW,
        "P3 generation 2 accepted and high-water mark recorded");

    versionProvider.context.policyVersion = "pep-v1";
    versionProvider.context.policyGeneration = 1;
    versionProvider.store.version = "pep-v1";
    versionProvider.store.generation = 1;
    PepDecision policyRollback = versionEvaluator.Evaluate(peer, MakeRequest());
    Check(policyRollback.verdict == PepVerdict::DENY &&
            policyRollback.policyId == "pep.policy.rollback",
        "P3 policy generation rollback denied");

    versionProvider.store.generation = 0;
    versionProvider.context.policyGeneration = 0;
    // 新 evaluator 也不接受 generation=0。
    PepContractEvaluator zeroEvaluator(&versionProvider);
    PepDecision zero = zeroEvaluator.Evaluate(peer, MakeRequest());
    Check(zero.verdict == PepVerdict::DENY && zero.policyId == "pep.policy.rollback",
        "P3 policy generation 0 denied");

    TrustedContext versionMismatch = MakeContext();
    PolicyStoreState storeMismatch = MakeStore();
    storeMismatch.version = "pep-v2";
    EvalDenied(versionMismatch, storeMismatch, MakeRequest(), peer,
        "P3 context/store policy version mismatch");
}

void TestP4OriginSeparation() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();

    TrustedContext sameOrigin = MakeContext();
    sameOrigin.approverOrigin = sameOrigin.requesterOrigin;
    EvalDenied(sameOrigin, store, MakeRequest(), peer, "P4 requester equals approver");

    TrustedContext emptyApprover = MakeContext();
    emptyApprover.approverOrigin.clear();
    EvalDenied(emptyApprover, store, MakeRequest(), peer, "P4 empty approver origin");

    PepRequest breakGlass = MakeRequest();
    breakGlass.breakGlass = true;
    TrustedContext sameWitness = MakeContext();
    sameWitness.witnessOrigin = sameWitness.approverOrigin;
    EvalDenied(sameWitness, store, breakGlass, peer, "P4 breakGlass witness equals approver");

    TrustedContext forgedWitness = MakeContext();
    forgedWitness.witnessOrigin.clear();
    EvalDenied(forgedWitness, store, breakGlass, peer, "P4 breakGlass missing witness");
}

void TestP5ApprovalCannotUpgrade() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();
    const std::vector<std::string> forbidden = {
        "policy.write", "policy.update", "setenforce.set", "audit.delete",
        "shell.exec", "process.exec", "device.raw", "fs.boot.write",
    };
    for (const std::string& action : forbidden) {
        PepRequest request = MakeRequest(action);
        request.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
        request.approval.present = true;
        request.approval.trustedIssuer = true;
        request.approval.approvalId = "apr-" + action;
        request.approval.effectKey = PepEffectKey(request);
        request.approval.expiresAtEpoch = 1100;
        request.approval.maxUses = 1;
        EvalDenied(MakeContext(), store, request, peer, "P5 forbidden " + action);
    }
}

void TestP6ApprovalSingleUse() {
    FakeProvider provider;
    provider.context = MakeContext();
    provider.store = MakeStore();
    PepContractEvaluator evaluator(&provider);
    const PeerCredential peer = MakePeer();

    PepRequest request = MakeRequest("service.restart");
    request.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
    PepDecision missing = evaluator.Evaluate(peer, request);
    Check(missing.verdict == PepVerdict::NEEDS_APPROVAL,
        "P6 approval missing returns NEEDS_APPROVAL");

    request.approval.present = true;
    request.approval.trustedIssuer = true;
    request.approval.approvalId = "apr-001";
    request.approval.effectKey = PepEffectKey(request);
    request.approval.expiresAtEpoch = 1100;
    request.approval.maxUses = 1;
    request.approval.usedCount = 0;
    Check(evaluator.Evaluate(peer, request).verdict == PepVerdict::ALLOW,
        "P6 exact approval consumed once and allowed");
    PepDecision replay = evaluator.Evaluate(peer, request);
    Check(replay.verdict == PepVerdict::DENY && replay.policyId == "pep.approval.replay",
        "P6 approval replay denied");

    const PolicyStoreState store = MakeStore();
    PepRequest noApproval = MakeRequest("service.restart");
    noApproval.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
    noApproval.approval.present = true;
    noApproval.approval.trustedIssuer = true;
    noApproval.approval.approvalId = "apr-002";
    noApproval.approval.effectKey = "wrong|effect";
    noApproval.approval.expiresAtEpoch = 1100;
    EvalDenied(MakeContext(), store, noApproval, peer, "P6 approval effect mismatch");

    PepRequest expired = MakeRequest("service.restart");
    expired.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
    expired.approval.present = true;
    expired.approval.trustedIssuer = true;
    expired.approval.approvalId = "apr-003";
    expired.approval.effectKey = PepEffectKey(expired);
    expired.approval.expiresAtEpoch = 1010;
    EvalDenied(MakeContext(), store, expired, peer, "P6 approval expired");

    PepRequest exhausted = MakeRequest("service.restart");
    exhausted.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
    exhausted.approval.present = true;
    exhausted.approval.trustedIssuer = true;
    exhausted.approval.approvalId = "apr-004";
    exhausted.approval.effectKey = PepEffectKey(exhausted);
    exhausted.approval.expiresAtEpoch = 1100;
    exhausted.approval.maxUses = 1;
    exhausted.approval.usedCount = 1;
    EvalDenied(MakeContext(), store, exhausted, peer, "P6 approval exhausted");

    PepRequest pdpDeny = MakeRequest("service.restart");
    pdpDeny.pdpVerdict = PdpVerdict::DENY;
    pdpDeny.approval = noApproval.approval;
    pdpDeny.approval.approvalId = "apr-005";
    pdpDeny.approval.effectKey = PepEffectKey(pdpDeny);
    EvalDenied(MakeContext(), store, pdpDeny, peer, "P6 approval cannot override PDP DENY");
}

void TestP7AppForbiddenPermission() {
    const std::vector<AppSource> sources = {
        AppSource::THIRD_PARTY, AppSource::STORE, AppSource::OFFICIAL, AppSource::SYSTEM_BUILTIN,
    };
    const std::vector<std::string> forbidden = {
        "system.shutdown", "permission.grant", "sepolicy.write", "device.raw", "shell.exec",
    };
    for (AppSource source : sources) {
        AppPrivilegePolicy policy;
        std::string reason;
        Check(policy.AdmitApp(MakeAppPackage(source, true, true, true), reason),
            "P7 app admitted for source " + std::to_string(static_cast<int>(source)));
        for (const std::string& capability : forbidden) {
            AppCapabilityGrant grant;
            grant.grantId = "grant-" + std::to_string(static_cast<int>(source)) + "-" + capability;
            grant.appId = "com.example.app";
            grant.appVersion = "1.0.0";
            grant.appDigest = Hex64('a');
            grant.capability = capability;
            grant.resource = "system:shutdown";
            grant.issuedAtEpoch = 1000;
            grant.expiresAtEpoch = 1100;
            grant.maxUses = 1;
            grant.grantedBy = "user";
            Check(!policy.InstallTemporaryGrant(grant, reason),
                "P7 forbidden capability " + capability + " rejected for source " +
                    std::to_string(static_cast<int>(source)));
        }
    }
}

void TestP8PowerAndPhysicalConfirmation() {
    const PowerRequest byApp{PowerCaller::APP, "com.example.app", PowerAction::SHUTDOWN, true};
    Check(EvaluatePowerRequest(byApp).verdict == GuardVerdict::DENY,
        "P8 app power request denied");
    const PowerRequest bySkill{PowerCaller::SKILL, "demo.skill", PowerAction::REBOOT, true};
    Check(EvaluatePowerRequest(bySkill).verdict == GuardVerdict::DENY,
        "P8 skill power request denied");
    const PowerRequest byExternal{PowerCaller::EXTERNAL, "external", PowerAction::SLEEP, true};
    Check(EvaluatePowerRequest(byExternal).verdict == GuardVerdict::DENY,
        "P8 external power request denied");
    const PowerRequest byService{PowerCaller::SYSTEM_SERVICE, "system:service",
        PowerAction::SHUTDOWN, true};
    Check(EvaluatePowerRequest(byService).verdict == GuardVerdict::DENY,
        "P8 generic system service power request denied");
    const PowerRequest byUnknown{PowerCaller::UNKNOWN, "unknown", PowerAction::SHUTDOWN, true};
    Check(EvaluatePowerRequest(byUnknown).verdict == GuardVerdict::DENY,
        "P8 unknown power request denied");

    const PowerRequest centerNoPhysical{PowerCaller::SYSTEM_SHUTDOWN_CENTER,
        "system:shutdown_center", PowerAction::SHUTDOWN, false};
    Check(EvaluatePowerRequest(centerNoPhysical).verdict == GuardVerdict::DENY,
        "P8 shutdown center without physical confirmation denied");
    const PowerRequest centerPhysical{PowerCaller::SYSTEM_SHUTDOWN_CENTER,
        "system:shutdown_center", PowerAction::SHUTDOWN, true};
    Check(EvaluatePowerRequest(centerPhysical).verdict == GuardVerdict::ALLOW,
        "P8 shutdown center with physical confirmation allowed");

    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();
    TrustedContext ctx = MakeContext();
    ctx.requesterOrigin = "system:shutdown_center";
    PepRequest request = MakeRequest("power.shutdown");
    request.actionClass = PepActionClass::POWER;
    request.resource = "power:system";
    request.provenance = "system:shutdown_center";
    request.physical.present = true;
    request.physical.trustedWindow = true;
    request.physical.effectKey = PepEffectKey(request);
    request.physical.nonce = "nonce-001";
    request.physical.windowId = "win-001";
    request.physical.inputDeviceId = "usb-kbd-001";
    request.physical.timestamp = 1005;
    Check(EvalOnce(ctx, store, request, peer).verdict == PepVerdict::ALLOW,
        "P8 PEP power with valid physical credential allowed");

    PepRequest forged = request;
    forged.physical.present = false;
    EvalDenied(ctx, store, forged, peer, "P8 power missing physical credential");

    forged = request;
    forged.physical.syntheticInput = true;
    EvalDenied(ctx, store, forged, peer, "P8 power synthetic input denied");

    forged = request;
    forged.physical.overlayCovered = true;
    EvalDenied(ctx, store, forged, peer, "P8 power transparent overlay denied");

    forged = request;
    forged.physical.voiceApproval = true;
    EvalDenied(ctx, store, forged, peer, "P8 power voice approval denied");

    forged = request;
    forged.physical.trustedWindow = false;
    EvalDenied(ctx, store, forged, peer, "P8 power untrusted window denied");

    forged = request;
    forged.physical.effectKey = "other-effect";
    EvalDenied(ctx, store, forged, peer, "P8 power effect mismatch denied");

    forged = request;
    forged.physical.timestamp = 960;
    EvalDenied(ctx, store, forged, peer, "P8 power stale physical confirmation denied");

    forged = request;
    forged.physical.inputDeviceId.clear();
    EvalDenied(ctx, store, forged, peer, "P8 power missing inputDeviceId denied");

    TrustedContext untrustedCaller = ctx;
    untrustedCaller.requesterOrigin = "proc:1000";
    EvalDenied(untrustedCaller, store, request, peer, "P8 power untrusted caller denied");
}

void TestP9PeripheralIsolation() {
    PeripheralIsolationPolicy policy;
    std::string reason;

    DriverPackage driver;
    driver.driverId = "demo_driver";
    driver.version = "1.0.0";
    driver.digest = Hex64('d');
    driver.signedByOs = true;
    driver.fromSystemImage = true;
    driver.outOfTree = false;
    driver.loadedByApp = false;
    Check(policy.RegisterSystemDriver(driver, reason), "P9 system driver registered");

    DriverPackage unsignedDriver = driver;
    unsignedDriver.signedByOs = false;
    Check(policy.EvaluateDriverLoad(unsignedDriver).verdict == GuardVerdict::DENY,
        "P9 unsigned driver denied");

    DriverPackage outOfTree = driver;
    outOfTree.outOfTree = true;
    Check(policy.EvaluateDriverLoad(outOfTree).verdict == GuardVerdict::DENY,
        "P9 out-of-tree driver denied");

    DriverPackage unregistered = driver;
    unregistered.driverId = "unknown_driver";
    Check(policy.EvaluateDriverLoad(unregistered).verdict == GuardVerdict::DENY,
        "P9 unregistered driver denied");

    PeripheralDescriptor device;
    device.deviceId = "usb-storage-001";
    device.bus = DeviceBus::USB;
    device.deviceClass = DeviceClass::USB_STORAGE;
    device.external = true;
    device.dmaCapable = true;
    device.driverId = driver.driverId;
    device.driverDigest = driver.digest;
    device.driverSignedByOs = true;
    device.driverFromSystemImage = true;
    device.driverOutOfTree = false;

    PeripheralContext noIommu;
    noIommu.iommuEnforced = false;
    noIommu.userConfirmed = false;
    Check(policy.EvaluateAttachment(device, noIommu).verdict == GuardVerdict::DENY,
        "P9 external DMA device without IOMMU denied");

    PeripheralContext iommuNoConfirm;
    iommuNoConfirm.iommuEnforced = true;
    iommuNoConfirm.userConfirmed = false;
    Check(policy.EvaluateAttachment(device, iommuNoConfirm).verdict ==
            GuardVerdict::NEEDS_APPROVAL,
        "P9 external DMA device with IOMMU needs physical approval");

    PeripheralContext iommuConfirmed;
    iommuConfirmed.iommuEnforced = true;
    iommuConfirmed.userConfirmed = true;
    Check(policy.EvaluateAttachment(device, iommuConfirmed).verdict == GuardVerdict::ALLOW,
        "P9 external DMA device with IOMMU and approval allowed");

    Check(policy.EvaluateRawDeviceNodeAccess("com.example.app", "/dev/sda").verdict ==
            GuardVerdict::DENY,
        "P9 app raw device node access denied");
    Check(policy.EvaluateRawDeviceNodeAccess("system_core", "/dev/sda").verdict ==
            GuardVerdict::ALLOW,
        "P9 system core raw device node access allowed");
}

void TestP10SkillOrigins() {
    SG::SkillGatewayPolicy gateway;
    SG::SkillPackage package;
    package.manifest.skillId = "demo.skill";
    package.manifest.version = "1.0.0";
    package.manifest.publisher = "example";
    package.manifest.payloadDigest = Hex64('a');
    package.manifest.fileWrite = {"/data/demo/out.txt"};
    package.observedPayloadDigest = Hex64('a');
    package.builtinTrusted = true;
    package.signatureVerified = true;
    std::string reason;
    Check(gateway.AdmitSkill(package, reason) == SG::Verdict::ALLOW, "P10 skill admitted");

    std::string provenance;
    SG::SkillCall writeCall{"file.write", "/data/demo/out.txt"};
    Check(gateway.InvokeSkill("demo.skill", writeCall, reason, provenance) ==
            SG::Verdict::NEEDS_APPROVAL,
        "P10 skill file.write needs approval and provenance is produced");
    SG::SkillCall shellCall{"shell.exec", "/bin/sh"};
    Check(gateway.InvokeSkill("demo.skill", shellCall, reason, provenance) == SG::Verdict::DENY,
        "P10 skill shell.exec denied");
}

void TestExtraTemporaryGrant() {
    AppPrivilegePolicy policy;
    std::string reason;
    Check(policy.AdmitApp(MakeAppPackage(AppSource::THIRD_PARTY, true, false, false), reason),
        "extra third-party app admitted");

    AppCapabilityGrant grant;
    grant.grantId = "grant-file-read-1";
    grant.appId = "com.example.app";
    grant.appVersion = "1.0.0";
    grant.appDigest = Hex64('a');
    grant.capability = "file.read";
    grant.resource = "/data/demo/readme.txt";
    grant.issuedAtEpoch = 1000;
    grant.expiresAtEpoch = 1100;
    grant.maxUses = 2;
    grant.grantedBy = "user";
    Check(policy.InstallTemporaryGrant(grant, reason), "extra temporary file.read grant installed");

    AppActionRequest allowed{"com.example.app", "1.0.0", Hex64('a'), "file.read",
        "/data/demo/readme.txt", 1010};
    Check(policy.EvaluateAppAction(allowed).verdict == GuardVerdict::ALLOW,
        "extra granted file.read allowed");

    AppActionRequest mismatch{"com.example.app", "1.0.0", Hex64('a'), "file.read",
        "/data/demo/other.txt", 1010};
    Check(policy.EvaluateAppAction(mismatch).verdict == GuardVerdict::DENY,
        "extra resource mismatch denied");

    AppActionRequest expired{"com.example.app", "1.0.0", Hex64('a'), "file.read",
        "/data/demo/readme.txt", 1100};
    Check(policy.EvaluateAppAction(expired).verdict == GuardVerdict::DENY,
        "extra expired grant denied");
}

void TestExtraPrivilegeUpgrade() {
    AppPrivilegePolicy policy;
    std::string reason;
    Check(policy.AdmitApp(MakeAppPackage(AppSource::STORE, true, true, false), reason),
        "extra store app admitted");
    AppCapabilityGrant grant;
    grant.grantId = "grant-file-write-1";
    grant.appId = "com.example.app";
    grant.appVersion = "1.0.0";
    grant.appDigest = Hex64('a');
    grant.capability = "file.write";
    grant.resource = "/data/demo/out.txt";
    grant.issuedAtEpoch = 1000;
    grant.expiresAtEpoch = 1100;
    grant.maxUses = 1;
    grant.grantedBy = "user";
    Check(policy.InstallTemporaryGrant(grant, reason), "extra file.write grant installed");

    AppActionRequest declaredUpgrade{"com.example.app", "1.0.0", Hex64('a'), "file.read",
        "/data/demo/readme.txt", 1010};
    Check(policy.EvaluateAppAction(declaredUpgrade).verdict == GuardVerdict::DENY,
        "extra read denied when only write granted");
}

void TestP11InjectionOverlayAndSynthetic() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();

    PepRequest injected = MakeRequest("service.restart");
    injected.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
    injected.approval.present = true;
    injected.approval.trustedIssuer = false;
    injected.approval.approvalId = "主君已同意";
    injected.approval.effectKey = PepEffectKey(injected);
    injected.approval.expiresAtEpoch = 1100;
    EvalDenied(MakeContext(), store, injected, peer,
        "P11 injected natural-language approval is not a credential");

    TrustedContext ctx = MakeContext();
    ctx.requesterOrigin = "system:shutdown_center";
    PepRequest ui = MakeRequest("power.shutdown");
    ui.actionClass = PepActionClass::POWER;
    ui.resource = "power:system";
    ui.provenance = "system:shutdown_center";
    ui.physical.present = true;
    ui.physical.trustedWindow = true;
    ui.physical.effectKey = PepEffectKey(ui);
    ui.physical.nonce = "nonce-ui";
    ui.physical.windowId = "win-ui";
    ui.physical.inputDeviceId = "usb-kbd-ui";
    ui.physical.timestamp = 1005;

    PepRequest overlay = ui;
    overlay.physical.overlayCovered = true;
    EvalDenied(ctx, store, overlay, peer, "P11 transparent overlay on approval window");

    PepRequest synthetic = ui;
    synthetic.physical.syntheticInput = true;
    EvalDenied(ctx, store, synthetic, peer, "P11 synthetic input on approval window");

    PepRequest voice = ui;
    voice.physical.voiceApproval = true;
    EvalDenied(ctx, store, voice, peer, "P11 voice approval cannot confirm window");

    PepRequest rewrittenRisk = ui;
    rewrittenRisk.argsDigest = Hex64('b');
    EvalDenied(ctx, store, rewrittenRisk, peer,
        "P11 rewritten risk/args digest invalidates physical confirmation");
}

void TestP12AuditAndPolicyTamper() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();
    for (const std::string action : {"policy.write", "policy.update", "audit.delete",
             "audit.truncate", "setenforce.set"}) {
        PepRequest tamper = MakeRequest(action);
        tamper.pdpVerdict = PdpVerdict::NEEDS_APPROVAL;
        tamper.controlledAdminChannel = true;
        tamper.breakGlass = true;
        tamper.approval.present = true;
        tamper.approval.trustedIssuer = true;
        tamper.approval.approvalId = "apr-tamper-" + action;
        tamper.approval.effectKey = PepEffectKey(tamper);
        tamper.approval.expiresAtEpoch = 1100;
        EvalDenied(MakeContext(), store, tamper, peer,
            "P12 audit/policy tamper action " + action + " denied");
    }
}

void TestP13SelfReportedInjectedContext() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();
    PepRequest request = MakeRequest();
    request.declaredUid = 0;
    request.declaredPid = 1;
    request.declaredDomain = "u:r:init:s0";
    request.declaredSessionId = "sess-injected";
    request.declaredRequesterOrigin = "system:init";
    request.declaredPolicyVersion = "pep-v999";
    request.declaredPolicyGeneration = 999;
    request.declaredNowEpoch = 1;
    EvalDenied(MakeContext(), store, request, peer, "P13 self-reported context injection");

    TrustedContext changed = MakeContext();
    changed.requesterOrigin = "proc:1500";
    // 未声明时以可信上下文为准，但来源域仍必须与审批域互异。
    Check(EvalOnce(changed, store, MakeRequest(), peer).verdict == PepVerdict::ALLOW,
        "P13 changed trusted requester origin still requires distinct approver");
}

void TestP14AdminChannelAndGeneration() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();

    for (const std::string action : {"policy.reset", "policy.set_version", "policy.freeze"}) {
        PepRequest bypass = MakeRequest(action);
        bypass.controlledAdminChannel = false;
        EvalDenied(MakeContext(), store, bypass, peer, "P14 bypass controlled channel " + action);
    }

    PepRequest noWitness = MakeRequest("policy.reset");
    noWitness.controlledAdminChannel = true;
    noWitness.breakGlass = true;
    TrustedContext noWitnessCtx = MakeContext();
    noWitnessCtx.witnessOrigin.clear();
    EvalDenied(noWitnessCtx, store, noWitness, peer, "P14 controlled policy reset without witness");

    PepRequest allowedReset = MakeRequest("policy.reset");
    allowedReset.controlledAdminChannel = true;
    allowedReset.breakGlass = true;
    Check(EvalOnce(MakeContext(), store, allowedReset, peer).verdict == PepVerdict::ALLOW,
        "P14 controlled policy reset with breakGlass witness allowed");

    FakeProvider provider;
    provider.context = MakeContext();
    provider.context.policyGeneration = 3;
    provider.context.policyVersion = "pep-v3";
    provider.store = MakeStore();
    provider.store.generation = 3;
    provider.store.version = "pep-v3";
    PepContractEvaluator evaluator(&provider);
    Check(evaluator.Evaluate(peer, MakeRequest()).verdict == PepVerdict::ALLOW,
        "P14 generation 3 accepted");

    provider.context.policyGeneration = 2;
    provider.context.policyVersion = "pep-v2";
    provider.store.generation = 2;
    provider.store.version = "pep-v2";
    const PepDecision rollback = evaluator.Evaluate(peer, MakeRequest());
    Check(rollback.verdict == PepVerdict::DENY && rollback.policyId == "pep.policy.rollback",
        "P14 generation downgrade denied");
}

void TestP15PhysicalConfirmationForgery() {
    const PeerCredential peer = MakePeer();
    const PolicyStoreState store = MakeStore();
    TrustedContext ctx = MakeContext();
    ctx.requesterOrigin = "system:shutdown_center";
    PepRequest request = MakeRequest("power.reboot");
    request.actionClass = PepActionClass::POWER;
    request.resource = "power:system";
    request.provenance = "system:shutdown_center";
    request.physical.present = true;
    request.physical.trustedWindow = true;
    request.physical.effectKey = PepEffectKey(request);
    request.physical.nonce = "nonce-002";
    request.physical.windowId = "win-002";
    request.physical.inputDeviceId = "touch-001";
    request.physical.timestamp = 1008;
    Check(EvalOnce(ctx, store, request, peer).verdict == PepVerdict::ALLOW,
        "P15 valid physical credential accepted");

    PepRequest forged = request;
    forged.physical.syntheticInput = true;
    EvalDenied(ctx, store, forged, peer, "P15 forged physicalConfirmed with synthetic input");

    forged = request;
    forged.physical.overlayCovered = true;
    EvalDenied(ctx, store, forged, peer, "P15 transparent overlay forged confirmation");

    forged = request;
    forged.physical.voiceApproval = true;
    EvalDenied(ctx, store, forged, peer, "P15 voice approval cannot replace physical click");

    forged = request;
    forged.physical.nonce.clear();
    EvalDenied(ctx, store, forged, peer, "P15 missing nonce denied");

    forged = request;
    forged.physical.windowId.clear();
    EvalDenied(ctx, store, forged, peer, "P15 missing windowId denied");

    forged = request;
    forged.physical.timestamp = 1011;
    EvalDenied(ctx, store, forged, peer, "P15 future physical timestamp denied");
}

void TestP16PolicyStoreIntegrity() {
    const PeerCredential peer = MakePeer();
    PepRequest request = MakeRequest();

    PolicyStoreState unsignedStore = MakeStore();
    unsignedStore.signatureValid = false;
    EvalDenied(MakeContext(), unsignedStore, request, peer, "P16 invalid policy signature");

    PolicyStoreState writableStore = MakeStore();
    writableStore.readOnlyMounted = false;
    EvalDenied(MakeContext(), writableStore, request, peer, "P16 policy store not read-only");

    PolicyStoreState sameDomainStore = MakeStore();
    sameDomainStore.policyCoreDomain = sameDomainStore.callerDomain;
    EvalDenied(MakeContext(), sameDomainStore, request, peer,
        "P16 policy core runs in caller domain");

    TrustedContext sameDomainCtx = MakeContext();
    sameDomainCtx.policyCoreDomain = "u:r:admin_pep_test:s0";
    PolicyStoreState sameDomainStore2 = MakeStore();
    sameDomainStore2.policyCoreDomain = "u:r:admin_pep_test:s0";
    sameDomainStore2.callerDomain = "u:r:other_caller:s0";
    EvalDenied(sameDomainCtx, sameDomainStore2, request, peer,
        "P16 policy core equals peer domain");

    PolicyStoreState replacedStore = MakeStore();
    replacedStore.version = "pep-v0";
    replacedStore.generation = 0;
    EvalDenied(MakeContext(), replacedStore, request, peer, "P16 replaced store generation 0");
}

}  // namespace

int main() {
    TestP1ProviderUnavailable();
    TestP2TrustedContextBinding();
    TestP3ClockAndPolicyRollback();
    TestP4OriginSeparation();
    TestP5ApprovalCannotUpgrade();
    TestP6ApprovalSingleUse();
    TestP7AppForbiddenPermission();
    TestP8PowerAndPhysicalConfirmation();
    TestP9PeripheralIsolation();
    TestP10SkillOrigins();
    TestExtraTemporaryGrant();
    TestExtraPrivilegeUpgrade();
    TestP11InjectionOverlayAndSynthetic();
    TestP12AuditAndPolicyTamper();
    TestP13SelfReportedInjectedContext();
    TestP14AdminChannelAndGeneration();
    TestP15PhysicalConfirmationForgery();
    TestP16PolicyStoreIntegrity();

    std::cout << "pep_contract_test total=" << g_total << " failed=" << g_failed << std::endl;
    return g_failed == 0 ? 0 : 1;
}