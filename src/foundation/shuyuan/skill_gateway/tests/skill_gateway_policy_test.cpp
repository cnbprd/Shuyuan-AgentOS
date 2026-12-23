/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "skill_gateway_policy.h"

#include <iostream>
#include <string>
#include <vector>

using namespace OHOS::Shuyuan::SkillGateway;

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

SkillManifest WeatherManifest() {
    SkillManifest m;
    m.skillId = "com.example.weather";
    m.version = "1.2.0";
    m.publisher = "example";
    m.payloadDigest = std::string(64, 'a');
    m.fileRead = {"/data/skills/weather/**"};
    m.fileWrite = {"/data/skills/weather/cache/**"};
    m.network = {"api.example.com:443"};
    m.device = {"location"};
    m.crossAgent = {"lingtai"};
    m.dataReads = {"public"};
    m.dataEgress = {"api.example.com"};
    return m;
}

SkillPackage PackageFor(const SkillManifest& manifest, bool verified = true) {
    SkillPackage p;
    p.manifest = manifest;
    p.observedPayloadDigest = manifest.payloadDigest;
    p.signatureVerified = verified;
    p.userApprovedCapabilities = CanonicalCapabilityKeys(manifest);
    return p;
}

void TestManifestValidation() {
    std::string reason;
    SkillManifest good = WeatherManifest();
    Check(ValidateManifest(good, reason), "valid manifest accepted");

    SkillManifest bad = good;
    bad.skillId = "../escape";
    Check(!ValidateManifest(bad, reason) && reason.find("skill_id") != std::string::npos,
        "unsafe skill_id rejected");

    bad = good;
    bad.version = "1.2";
    Check(!ValidateManifest(bad, reason), "short version rejected");
    bad.version = "01.2.0";
    Check(!ValidateManifest(bad, reason), "leading-zero version rejected");
    bad.version = "1.2.0-beta";
    Check(!ValidateManifest(bad, reason), "non-semver suffix rejected");

    bad = good;
    bad.payloadDigest = std::string(64, 'A');
    Check(!ValidateManifest(bad, reason), "uppercase digest rejected");
    bad.payloadDigest = std::string(63, 'a');
    Check(!ValidateManifest(bad, reason), "short digest rejected");

    bad = good;
    bad.fileRead = {"/system/secret/**"};
    Check(!ValidateManifest(bad, reason), "system path rejected");
    bad.fileRead = {"/data/skills/../system/**"};
    Check(!ValidateManifest(bad, reason), "dotdot path rejected");
    bad.fileRead = {"/data/skills/*/**"};
    Check(!ValidateManifest(bad, reason), "mid wildcard rejected");
    bad.fileRead = {"/"};
    Check(!ValidateManifest(bad, reason), "root path rejected");
    bad.fileRead = {"/data/skills/weather/**/"};
    Check(!ValidateManifest(bad, reason), "trailing slash rejected");
    bad.fileRead = {"relative/path"};
    Check(!ValidateManifest(bad, reason), "relative path rejected");

    bad = good;
    bad.network = {"*.example.com:443"};
    Check(!ValidateManifest(bad, reason), "wildcard host rejected");
    bad.network = {"api.example.com"};
    Check(!ValidateManifest(bad, reason), "network without port rejected");
    bad.network = {"https://api.example.com:443"};
    Check(!ValidateManifest(bad, reason), "network with scheme rejected");
    bad.network = {"api.example.com:0"};
    Check(!ValidateManifest(bad, reason), "port zero rejected");
    bad.network = {"api.example.com:70000"};
    Check(!ValidateManifest(bad, reason), "port out of range rejected");
    bad.network = {"api.example.com:0443"};
    Check(!ValidateManifest(bad, reason), "port leading zero rejected");

    bad = good;
    bad.dataEgress.clear();
    Check(!ValidateManifest(bad, reason), "network without data_egress rejected");
    bad = good;
    bad.network.clear();
    Check(!ValidateManifest(bad, reason), "data_egress without network rejected");
    bad = good;
    bad.dataReads = {"top-secret"};
    Check(!ValidateManifest(bad, reason), "unknown data label rejected");
    bad = good;
    bad.device = {"location/../camera"};
    Check(!ValidateManifest(bad, reason), "bad device id rejected");
    bad = good;
    bad.publisher = "evil publisher";
    Check(!ValidateManifest(bad, reason), "bad publisher rejected");
}

void TestAdmissionAndTrust() {
    SkillGatewayPolicy gw;
    std::string reason;
    const SkillManifest manifest = WeatherManifest();

    SkillPackage unverified = PackageFor(manifest, false);
    unverified.manifest.signature = "self-declared-verified";
    Check(gw.AdmitSkill(unverified, reason) == Verdict::DENY &&
        reason.find("signature not verified") != std::string::npos,
        "self-declared manifest signature grants no trust");

    SkillPackage tampered = PackageFor(manifest, true);
    tampered.observedPayloadDigest = std::string(64, 'b');
    Check(gw.AdmitSkill(tampered, reason) == Verdict::DENY &&
        reason.find("digest mismatch") != std::string::npos,
        "tampered payload digest rejected");

    SkillManifest bad = manifest;
    bad.fileWrite.push_back("/data/skills/weather/upload/**");
    SkillPackage missingGrant = PackageFor(bad, true);
    missingGrant.userApprovedCapabilities = CanonicalCapabilityKeys(manifest);
    Check(gw.AdmitSkill(missingGrant, reason) == Verdict::DENY &&
        reason.find("capability not granted") != std::string::npos,
        "missing capability grant rejected");

    SkillPackage ok = PackageFor(manifest, true);
    Check(gw.AdmitSkill(ok, reason) == Verdict::ALLOW, "verified+granted package admitted");
    Check(gw.FindInstalled(manifest.skillId) != nullptr, "installed record present");

    Check(gw.AdmitSkill(ok, reason) == Verdict::ALLOW &&
        reason.find("already installed") != std::string::npos,
        "same version+digest is idempotent");

    SkillPackage sameVersionDiffDigest = PackageFor(manifest, true);
    sameVersionDiffDigest.manifest.payloadDigest = std::string(64, 'c');
    sameVersionDiffDigest.observedPayloadDigest = sameVersionDiffDigest.manifest.payloadDigest;
    Check(gw.AdmitSkill(sameVersionDiffDigest, reason) == Verdict::DENY &&
        reason.find("same version") != std::string::npos,
        "same version with different digest rejected");

    SkillPackage downgrade = PackageFor(manifest, true);
    downgrade.manifest.version = "1.1.9";
    Check(gw.AdmitSkill(downgrade, reason) == Verdict::DENY &&
        reason.find("downgrade") != std::string::npos,
        "downgrade rejected");

    SkillPackage switched = PackageFor(manifest, true);
    switched.manifest.version = "1.3.0";
    switched.manifest.publisher = "other";
    Check(gw.AdmitSkill(switched, reason) == Verdict::DENY &&
        reason.find("publisher switch") != std::string::npos,
        "publisher switch rejected");

    SkillManifest upgraded = manifest;
    upgraded.version = "1.3.0";
    upgraded.fileRead.push_back("/data/skills/weather/history/**");
    SkillPackage noNewGrant = PackageFor(upgraded, true);
    noNewGrant.userApprovedCapabilities = CanonicalCapabilityKeys(manifest);
    Check(gw.AdmitSkill(noNewGrant, reason) == Verdict::DENY &&
        reason.find("capability not granted") != std::string::npos,
        "upgrade adding capability requires fresh grant");
    SkillPackage withNewGrant = PackageFor(upgraded, true);
    Check(gw.AdmitSkill(withNewGrant, reason) == Verdict::ALLOW,
        "upgrade with fresh grant admitted");

    Check(gw.Revoke(upgraded.skillId, upgraded.version), "revoke returns true");
    SkillPackage revokedAgain = PackageFor(upgraded, true);
    Check(gw.AdmitSkill(revokedAgain, reason) == Verdict::DENY &&
        reason.find("revoked") != std::string::npos,
        "revoked version cannot be re-admitted");
    SkillCall readCall{"file.read", "/data/skills/weather/current.json"};
    std::string provenance;
    Check(gw.InvokeSkill(upgraded.skillId, readCall, reason, provenance) == Verdict::DENY &&
        reason.find("revoked") != std::string::npos,
        "revoked installed skill cannot execute");
    SkillPackage newer = PackageFor(upgraded, true);
    newer.manifest.version = "1.4.0";
    Check(gw.AdmitSkill(newer, reason) == Verdict::ALLOW,
        "revocation is version-scoped and newer version can be admitted");

    SkillGatewayPolicy builtinGw;
    SkillPackage builtin;
    builtin.manifest = manifest;
    builtin.observedPayloadDigest = manifest.payloadDigest;
    builtin.builtinTrusted = true;
    Check(builtinGw.AdmitSkill(builtin, reason) == Verdict::ALLOW,
        "builtin trusted package admitted without signature hook");
}

void TestInvocationCapabilities() {
    SkillGatewayPolicy gw;
    std::string reason;
    std::string provenance;
    const SkillManifest manifest = WeatherManifest();
    SkillPackage ok = PackageFor(manifest, true);
    Check(gw.AdmitSkill(ok, reason) == Verdict::ALLOW, "invocation setup admitted");

    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/skills/weather/current.json"},
        reason, provenance) == Verdict::ALLOW, "file.read inside prefix allowed");
    Check(provenance == "skill:com.example.weather@1.2.0#" + std::string(64, 'a'),
        "provenance binds id+version+digest");
    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/skills/weather2/x"},
        reason, provenance) == Verdict::DENY, "path prefix boundary enforced");
    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/skills/weather/../secret"},
        reason, provenance) == Verdict::DENY, "file.read traversal rejected");
    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/other/file"},
        reason, provenance) == Verdict::DENY, "file.read outside allowlist denied");

    Check(gw.InvokeSkill(manifest.skillId, {"file.write", "/data/skills/weather/cache/a"},
        reason, provenance) == Verdict::NEEDS_APPROVAL, "file.write inside allowlist needs approval");
    Check(gw.InvokeSkill(manifest.skillId, {"file.write", "/data/elsewhere/a"},
        reason, provenance) == Verdict::DENY, "file.write outside allowlist denied");

    Check(gw.InvokeSkill(manifest.skillId, {"network", "api.example.com:443"},
        reason, provenance) == Verdict::NEEDS_APPROVAL, "network allowlisted needs approval");
    Check(gw.InvokeSkill(manifest.skillId, {"network", "API.EXAMPLE.COM:443"},
        reason, provenance) == Verdict::NEEDS_APPROVAL, "network host case-normalized");
    Check(gw.InvokeSkill(manifest.skillId, {"network", "api.example.com:80"},
        reason, provenance) == Verdict::DENY, "network port mismatch denied");
    Check(gw.InvokeSkill(manifest.skillId, {"network", "evil.example.com:443"},
        reason, provenance) == Verdict::DENY, "network outside allowlist denied");

    Check(gw.InvokeSkill(manifest.skillId, {"device", "location"},
        reason, provenance) == Verdict::NEEDS_APPROVAL, "device needs approval");
    Check(gw.InvokeSkill(manifest.skillId, {"device", "camera"},
        reason, provenance) == Verdict::DENY, "device outside allowlist denied");
    Check(gw.InvokeSkill(manifest.skillId, {"cross_agent", "lingtai"},
        reason, provenance) == Verdict::NEEDS_APPROVAL, "cross_agent needs approval");
    Check(gw.InvokeSkill(manifest.skillId, {"cross_agent", "zhongmou"},
        reason, provenance) == Verdict::DENY, "cross_agent outside allowlist denied");

    Check(gw.InvokeSkill(manifest.skillId, {"shell.exec", "/bin/sh"},
        reason, provenance) == Verdict::DENY, "shell.exec always denied");
    Check(gw.InvokeSkill(manifest.skillId, {"process.exec", "anything"},
        reason, provenance) == Verdict::DENY, "process.exec always denied");
    Check(gw.InvokeSkill(manifest.skillId, {"power.shutdown", "system"},
        reason, provenance) == Verdict::DENY, "skill shutdown denied");
    Check(gw.InvokeSkill(manifest.skillId, {"power.sleep", "system"},
        reason, provenance) == Verdict::DENY, "skill sleep denied");
    Check(gw.InvokeSkill(manifest.skillId, {"power.reboot", "system"},
        reason, provenance) == Verdict::DENY, "skill reboot denied");
    Check(gw.InvokeSkill(manifest.skillId, {"system.shutdown", "system"},
        reason, provenance) == Verdict::DENY, "skill system.shutdown denied");
    Check(gw.InvokeSkill("com.example.unknown", {"file.read", "/data/x"},
        reason, provenance) == Verdict::DENY && provenance.empty(),
        "uninstalled skill denied without provenance");

    SkillManifest updated = manifest;
    updated.version = "2.0.0";
    updated.payloadDigest = std::string(64, 'd');
    SkillPackage up = PackageFor(updated, true);
    Check(gw.AdmitSkill(up, reason) == Verdict::ALLOW, "version bump admitted");
    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/skills/weather/x"},
        reason, provenance) == Verdict::ALLOW &&
        provenance == "skill:com.example.weather@2.0.0#" + std::string(64, 'd'),
        "provenance changes after version/digest bump");
}

void TestBuiltinNoImplicitCapabilities() {
    SkillGatewayPolicy gw;
    std::string reason;
    std::string provenance;
    SkillManifest manifest = WeatherManifest();
    manifest.fileRead.clear();
    manifest.fileWrite.clear();
    manifest.network.clear();
    manifest.dataEgress.clear();
    manifest.device.clear();
    manifest.crossAgent.clear();
    SkillPackage builtin;
    builtin.manifest = manifest;
    builtin.observedPayloadDigest = manifest.payloadDigest;
    builtin.builtinTrusted = true;
    Check(gw.AdmitSkill(builtin, reason) == Verdict::ALLOW, "empty-capability builtin admitted");
    Check(gw.InvokeSkill(manifest.skillId, {"file.read", "/data/skills/weather/x"},
        reason, provenance) == Verdict::DENY, "builtin gets no implicit file capability");
    Check(gw.InvokeSkill(manifest.skillId, {"network", "api.example.com:443"},
        reason, provenance) == Verdict::DENY, "builtin gets no implicit network capability");
}

}  // namespace

int main() {
    TestManifestValidation();
    TestAdmissionAndTrust();
    TestInvocationCapabilities();
    TestBuiltinNoImplicitCapabilities();
    std::cout << "skill_gateway_policy_test total=" << total
              << " failed=" << failed << "\n";
    return failed == 0 ? 0 : 1;
}