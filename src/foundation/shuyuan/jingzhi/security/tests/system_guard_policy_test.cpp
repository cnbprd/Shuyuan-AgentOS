/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "system_guard_policy.h"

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

AppIdentity GoodApp(const std::string& appId = "com.example.notes",
    AppSource source = AppSource::THIRD_PARTY) {
    AppIdentity app;
    app.appId = appId;
    app.version = "1.0.0";
    app.publisher = "example";
    app.payloadDigest = std::string(64, 'a');
    app.source = source;
    app.signatureVerified = true;
    app.storeApproved = true;
    app.adminApproved = true;
    return app;
}

AppPackage PackageFor(const AppIdentity& app) {
    AppPackage package;
    package.identity = app;
    package.observedPayloadDigest = app.payloadDigest;
    return package;
}

AppCapabilityGrant TemporaryGrant(const AppIdentity& app, const std::string& capability,
    const std::string& resource) {
    AppCapabilityGrant grant;
    grant.grantId = "tmp-" + capability + "-1";
    grant.appId = app.appId;
    grant.appVersion = app.version;
    grant.appDigest = app.payloadDigest;
    grant.capability = capability;
    grant.resource = resource;
    grant.issuedAtEpoch = 1000;
    grant.expiresAtEpoch = 1060;
    grant.maxUses = 1;
    grant.grantedBy = "user:alice";
    return grant;
}

AppActionRequest AppRequest(const AppIdentity& app, const std::string& capability,
    const std::string& resource, int64_t now = 1010) {
    AppActionRequest request;
    request.appId = app.appId;
    request.appVersion = app.version;
    request.appDigest = app.payloadDigest;
    request.capability = capability;
    request.resource = resource;
    request.nowEpoch = now;
    return request;
}

DriverPackage GoodDriver(const std::string& driverId = "shuyuan-nvme") {
    DriverPackage driver;
    driver.driverId = driverId;
    driver.version = "1.0.0";
    driver.digest = std::string(64, 'c');
    driver.signedByOs = true;
    driver.fromSystemImage = true;
    return driver;
}

PeripheralDescriptor DeviceFor(const DriverPackage& driver, bool external = false,
    bool dmaCapable = false, DeviceBus bus = DeviceBus::BUILTIN,
    DeviceClass deviceClass = DeviceClass::INTERNAL) {
    PeripheralDescriptor device;
    device.deviceId = "dev:0:1";
    device.bus = bus;
    device.deviceClass = deviceClass;
    device.external = external;
    device.dmaCapable = dmaCapable;
    device.driverId = driver.driverId;
    device.driverDigest = driver.digest;
    device.driverSignedByOs = driver.signedByOs;
    device.driverFromSystemImage = driver.fromSystemImage;
    device.driverOutOfTree = driver.outOfTree;
    return device;
}

void TestAppEmptyBaselineAndForbiddenPermissions() {
    AppPrivilegePolicy policy;
    std::string reason;
    AppIdentity third = GoodApp("com.example.third", AppSource::THIRD_PARTY);
    AppIdentity store = GoodApp("com.example.store", AppSource::STORE);
    AppIdentity official = GoodApp("com.example.official", AppSource::OFFICIAL);
    AppIdentity builtin = GoodApp("com.example.builtin", AppSource::SYSTEM_BUILTIN);
    Check(policy.AdmitApp(PackageFor(third), reason), "third-party app admitted with empty baseline");
    Check(policy.AdmitApp(PackageFor(store), reason), "store app admitted with empty baseline");
    Check(policy.AdmitApp(PackageFor(official), reason), "official app admitted with empty baseline");
    Check(policy.AdmitApp(PackageFor(builtin), reason), "builtin-like app admitted with empty baseline");
    Check(policy.AppCount() == 4, "all app sources recorded");
    Check(policy.GrantCount() == 0, "admission creates zero standing permissions");

    const AppIdentity* apps[] = {&third, &store, &official, &builtin};
    const char* forbidden[] = {"system.settings.write", "permission.manage", "sepolicy.write",
        "kernel.module.load", "boot.partition.write", "power.reboot", "power.shutdown",
        "power.sleep", "package.install", "admin.policy.write", "audit.delete", "device.raw",
        "fs.system.write", "shell.exec", "process.exec"};
    for (const AppIdentity* app : apps) {
        for (const char* capability : forbidden) {
            GuardDecision d = policy.EvaluateAppAction(
                AppRequest(*app, capability, "target:any"));
            Check(d.verdict == GuardVerdict::DENY &&
                d.policyId == "app.forbidden_system_permission",
                std::string("forbidden permission denied for ") + app->appId + ": " + capability);
        }
        GuardDecision d = policy.EvaluateAppAction(AppRequest(*app, "file.write", "/data/user/a.txt"));
        Check(d.verdict == GuardVerdict::DENY && d.policyId == "app.default_deny",
            "normal capability denied by default empty baseline");
    }
}

void TestAppTemporaryGrantLifecycle() {
    AppPrivilegePolicy policy;
    std::string reason;
    AppIdentity app = GoodApp();
    Check(policy.AdmitApp(PackageFor(app), reason), "app admitted for temporary grant tests");

    AppCapabilityGrant grant = TemporaryGrant(app, "file.write", "/data/user/notes.txt");
    Check(policy.InstallTemporaryGrant(grant, reason), "temporary file.write grant installed");
    AppActionRequest req = AppRequest(app, "file.write", "/data/user/notes.txt");
    GuardDecision d = policy.EvaluateAppAction(req);
    Check(d.verdict == GuardVerdict::ALLOW && d.policyId == "app.temporary.tmp-file.write-1",
        "exact temporary grant allows once");
    d = policy.EvaluateAppAction(req);
    Check(d.verdict == GuardVerdict::DENY && d.policyId == "app.grant.exhausted",
        "temporary grant rejected on replay");

    AppCapabilityGrant multi = TemporaryGrant(app, "network.connect", "api.example.com:443");
    multi.grantId = "tmp-network-multi";
    multi.maxUses = 2;
    Check(policy.InstallTemporaryGrant(multi, reason), "multi-use temporary network grant installed");
    Check(policy.EvaluateAppAction(AppRequest(app, "network.connect", "api.example.com:443")).verdict ==
        GuardVerdict::ALLOW, "multi-use grant first use allowed");
    Check(policy.EvaluateAppAction(AppRequest(app, "network.connect", "api.example.com:443")).verdict ==
        GuardVerdict::ALLOW, "multi-use grant second use allowed");
    d = policy.EvaluateAppAction(AppRequest(app, "network.connect", "api.example.com:443"));
    Check(d.verdict == GuardVerdict::DENY && d.policyId == "app.grant.exhausted",
        "multi-use grant exhausted after max_uses");

    // 版本/摘要/资源不匹配不能命中，也不消耗原 grant。
    AppActionRequest wrong = AppRequest(app, "file.write", "/data/user/other.txt");
    Check(policy.EvaluateAppAction(wrong).verdict == GuardVerdict::DENY,
        "resource mismatch denied");
    wrong = AppRequest(app, "file.write", "/data/user/notes.txt");
    wrong.appDigest = std::string(64, 'b');
    Check(policy.EvaluateAppAction(wrong).verdict == GuardVerdict::DENY,
        "digest mismatch denied");

    AppCapabilityGrant window = TemporaryGrant(app, "file.write", "/data/user/window.txt");
    window.grantId = "tmp-file-window";
    window.maxUses = 4;
    Check(policy.InstallTemporaryGrant(window, reason), "window grant installed");
    Check(policy.EvaluateAppAction(AppRequest(app, "file.write", "/data/user/window.txt", 999)).policyId ==
        "app.grant.not_yet_valid", "request before issuedAt denied");
    Check(policy.EvaluateAppAction(AppRequest(app, "file.write", "/data/user/window.txt", 1000)).verdict ==
        GuardVerdict::ALLOW, "request at issuedAt allowed");
    Check(policy.EvaluateAppAction(AppRequest(app, "file.write", "/data/user/window.txt", 1059)).verdict ==
        GuardVerdict::ALLOW, "request before expiresAt allowed");
    d = policy.EvaluateAppAction(AppRequest(app, "file.write", "/data/user/window.txt", 1060));
    Check(d.verdict == GuardVerdict::DENY && d.policyId == "app.grant.expired",
        "request at expiresAt denied");

    policy.RevokeGrant("tmp-file-window");
    Check(policy.EvaluateAppAction(AppRequest(app, "file.write", "/data/user/window.txt", 1010)).verdict ==
        GuardVerdict::DENY, "revoked temporary grant denied");

    // 升级后旧版本 grant 应被清理，新版本必须重新授权。
    AppIdentity upgraded = app;
    upgraded.version = "1.1.0";
    upgraded.payloadDigest = std::string(64, 'd');
    Check(policy.AdmitApp(PackageFor(upgraded), reason), "app upgrade admitted");
    Check(policy.GrantCount() == 0, "upgrade clears old-version temporary grants");
    d = policy.EvaluateAppAction(AppRequest(upgraded, "network.connect", "api.example.com:443"));
    Check(d.verdict == GuardVerdict::DENY && d.policyId == "app.default_deny",
        "old-version grant cannot authorize upgraded app");
}

void TestAppValidation() {
    AppPrivilegePolicy policy;
    std::string reason;
    AppIdentity app = GoodApp();
    Check(policy.AdmitApp(PackageFor(app), reason), "baseline app admitted");

    AppPackage bad = PackageFor(app);
    bad.observedPayloadDigest = std::string(64, 'b');
    Check(!policy.AdmitApp(bad, reason), "observed payload digest mismatch rejected");

    AppIdentity badId = app;
    badId.appId = "bad id";
    Check(!policy.AdmitApp(PackageFor(badId), reason), "invalid app_id rejected");
    AppIdentity badVersion = app;
    badVersion.version = "1.0";
    Check(!policy.AdmitApp(PackageFor(badVersion), reason), "invalid version rejected");
    AppIdentity badDigest = app;
    badDigest.payloadDigest = std::string(64, 'A');
    Check(!policy.AdmitApp(PackageFor(badDigest), reason), "uppercase payload digest rejected");
    AppIdentity badPublisher = app;
    badPublisher.publisher = "";
    Check(!policy.AdmitApp(PackageFor(badPublisher), reason), "empty publisher rejected");

    AppIdentity otherPublisher = app;
    otherPublisher.publisher = "other";
    Check(!policy.AdmitApp(PackageFor(otherPublisher), reason), "publisher switch rejected");

    AppIdentity duplicate = app;
    Check(policy.AdmitApp(PackageFor(duplicate), reason), "same version same digest is idempotent");
    AppIdentity sameVersionNewDigest = app;
    sameVersionNewDigest.payloadDigest = std::string(64, 'e');
    Check(!policy.AdmitApp(PackageFor(sameVersionNewDigest), reason),
        "same version different digest rejected");

    AppIdentity downgrade = app;
    downgrade.version = "0.9.0";
    Check(!policy.AdmitApp(PackageFor(downgrade), reason), "version downgrade rejected");

    AppCapabilityGrant grant = TemporaryGrant(app, "file.write", "/data/user/notes.txt");
    Check(policy.InstallTemporaryGrant(grant, reason), "baseline temporary grant installed");
    AppCapabilityGrant dup = grant;
    dup.grantId = "tmp-other-id";
    Check(!policy.InstallTemporaryGrant(dup, reason), "duplicate exact temporary target rejected");
    dup = grant;
    dup.grantId = "tmp-wildcard";
    dup.resource = "/data/user/*";
    Check(!policy.InstallTemporaryGrant(dup, reason), "wildcard resource grant rejected");
    dup = grant;
    dup.grantId = "tmp-dotdot";
    dup.resource = "/data/user/../etc/passwd";
    Check(!policy.InstallTemporaryGrant(dup, reason), "dotdot resource grant rejected");
    dup = grant;
    dup.grantId = "tmp-long";
    dup.expiresAtEpoch = dup.issuedAtEpoch + AppPrivilegePolicy::kMaxTemporaryGrantTtlSeconds + 1;
    Check(!policy.InstallTemporaryGrant(dup, reason), "over-limit ttl rejected");
    dup = grant;
    dup.grantId = "tmp-zero-use";
    dup.expiresAtEpoch = dup.issuedAtEpoch + 60;
    dup.maxUses = 0;
    Check(!policy.InstallTemporaryGrant(dup, reason), "zero max_uses rejected");
    dup = grant;
    dup.grantId = "tmp-many-use";
    dup.expiresAtEpoch = dup.issuedAtEpoch + 60;
    dup.maxUses = AppPrivilegePolicy::kMaxTemporaryGrantUses + 1;
    Check(!policy.InstallTemporaryGrant(dup, reason), "over-limit max_uses rejected");
    dup = grant;
    dup.grantId = "tmp-no-granter";
    dup.expiresAtEpoch = dup.issuedAtEpoch + 60;
    dup.grantedBy = "";
    Check(!policy.InstallTemporaryGrant(dup, reason), "empty granted_by rejected");
    dup = grant;
    dup.grantId = "tmp-old-version";
    dup.expiresAtEpoch = dup.issuedAtEpoch + 60;
    dup.appVersion = "0.9.0";
    Check(!policy.InstallTemporaryGrant(dup, reason), "grant version mismatch rejected");

    const char* forbiddenGrants[] = {"system.settings.write", "permission.manage",
        "sepolicy.write", "kernel.module.load", "power.shutdown", "power.reboot", "power.sleep",
        "package.install", "audit.delete", "device.raw", "shell.exec", "process.exec"};
    int index = 0;
    for (const char* capability : forbiddenGrants) {
        AppCapabilityGrant badGrant = TemporaryGrant(app, capability, "target:any");
        badGrant.grantId = "tmp-forbidden-" + std::to_string(index++);
        Check(!policy.InstallTemporaryGrant(badGrant, reason),
            std::string("forbidden capability grant rejected: ") + capability);
    }

    policy.RevokeApp(app.appId);
    Check(policy.AppCount() == 0 && policy.GrantCount() == 0, "RevokeApp removes app and grants");
}

void TestPowerGate() {
    PowerRequest request;
    request.caller = PowerCaller::SYSTEM_SHUTDOWN_CENTER;
    request.callerId = "system:shutdown_center";
    request.action = PowerAction::SHUTDOWN;
    request.physicalConfirmed = true;
    Check(EvaluatePowerRequest(request).verdict == GuardVerdict::ALLOW,
        "shutdown center with physical confirmation allowed");

    const PowerAction actions[] = {PowerAction::SHUTDOWN, PowerAction::REBOOT,
        PowerAction::SLEEP, PowerAction::SUSPEND, PowerAction::HIBERNATE};
    for (PowerAction action : actions) {
        request.action = action;
        request.physicalConfirmed = true;
        Check(EvaluatePowerRequest(request).verdict == GuardVerdict::ALLOW,
            std::string("system shutdown center allowed for action: ") + ToString(action));
        request.physicalConfirmed = false;
        GuardDecision d = EvaluatePowerRequest(request);
        Check(d.verdict == GuardVerdict::DENY && d.policyId == "power.physical_confirmation_required",
            std::string("physical confirmation required for action: ") + ToString(action));
    }

    request.physicalConfirmed = true;
    const PowerCaller deniedCallers[] = {PowerCaller::SYSTEM_SERVICE, PowerCaller::APP,
        PowerCaller::SKILL, PowerCaller::EXTERNAL, PowerCaller::UNKNOWN};
    for (PowerCaller caller : deniedCallers) {
        request.caller = caller;
        GuardDecision d = EvaluatePowerRequest(request);
        Check(d.verdict == GuardVerdict::DENY && d.policyId == "power.non_system_caller",
            std::string("non-shutdown-center caller denied: ") + ToString(caller));
    }

    request.caller = PowerCaller::SYSTEM_SHUTDOWN_CENTER;
    request.callerId = "app:fake-shutdown-center";
    Check(EvaluatePowerRequest(request).verdict == GuardVerdict::DENY,
        "wrong caller id denied even with shutdown-center kind");

    request.callerId = "system:shutdown_center";
    request.action = static_cast<PowerAction>(99);
    Check(EvaluatePowerRequest(request).verdict == GuardVerdict::DENY,
        "invalid power action enum denied");

    Check(IsPowerActionName("power.shutdown") && IsPowerActionName("power.reboot") &&
        IsPowerActionName("power.sleep") && IsPowerActionName("power.suspend") &&
        IsPowerActionName("system.hibernate"), "power action names detected");
    Check(!IsPowerActionName("power.read") && !IsPowerActionName("file.read") &&
        !IsPowerActionName("service.restart"), "non-power action names not misclassified");
}

void TestPeripheralAndDriverIsolation() {
    PeripheralIsolationPolicy policy;
    std::string reason;
    DriverPackage driver = GoodDriver();
    Check(policy.RegisterSystemDriver(driver, reason), "valid system driver registered");
    Check(policy.TrustedDriverCount() == 1, "driver allowlist count updated");
    Check(policy.EvaluateDriverLoad(driver).verdict == GuardVerdict::ALLOW,
        "allowlisted system driver load allowed");

    DriverPackage bad = driver;
    bad.signedByOs = false;
    Check(!policy.RegisterSystemDriver(bad, reason), "unsigned driver rejected");
    Check(policy.EvaluateDriverLoad(bad).policyId == "peripheral.driver_untrusted",
        "unsigned driver load denied");
    bad = driver;
    bad.fromSystemImage = false;
    Check(!policy.RegisterSystemDriver(bad, reason), "non-system-image driver rejected");
    bad = driver;
    bad.outOfTree = true;
    Check(!policy.RegisterSystemDriver(bad, reason), "out-of-tree driver rejected");
    bad = driver;
    bad.loadedByApp = true;
    Check(!policy.RegisterSystemDriver(bad, reason), "app-loaded driver rejected");
    bad = driver;
    bad.digest = "short";
    Check(!policy.RegisterSystemDriver(bad, reason), "bad driver digest rejected");
    DriverPackage unregistered = GoodDriver("other-driver");
    Check(policy.EvaluateDriverLoad(unregistered).policyId == "peripheral.driver_not_allowlisted",
        "unregistered driver load denied");

    PeripheralContext ctx;
    PeripheralDescriptor internal = DeviceFor(driver);
    Check(policy.EvaluateAttachment(internal, ctx).verdict == GuardVerdict::ALLOW,
        "trusted internal device allowed without confirmation");

    PeripheralDescriptor externalHid = DeviceFor(driver, true, false, DeviceBus::USB,
        DeviceClass::USB_HID);
    Check(policy.EvaluateAttachment(externalHid, ctx).policyId ==
        "peripheral.external_requires_confirmation", "unconfirmed external device needs approval");
    ctx.adminSession = true;
    Check(policy.EvaluateAttachment(externalHid, ctx).verdict == GuardVerdict::NEEDS_APPROVAL,
        "admin session does not bypass external device confirmation");
    ctx.userConfirmed = true;
    Check(policy.EvaluateAttachment(externalHid, ctx).verdict == GuardVerdict::ALLOW,
        "confirmed external non-DMA device allowed");

    PeripheralDescriptor externalDma = DeviceFor(driver, true, true, DeviceBus::PCIE,
        DeviceClass::USB_NETWORK);
    ctx.iommuEnforced = false;
    Check(policy.EvaluateAttachment(externalDma, ctx).policyId == "peripheral.dma_unprotected",
        "external DMA device without IOMMU denied");
    ctx.iommuEnforced = true;
    Check(policy.EvaluateAttachment(externalDma, ctx).verdict == GuardVerdict::ALLOW,
        "external DMA device with IOMMU and confirmation allowed");

    PeripheralDescriptor unknown = DeviceFor(driver, true, false, DeviceBus::USB,
        DeviceClass::UNKNOWN);
    Check(policy.EvaluateAttachment(unknown, ctx).verdict == GuardVerdict::DENY,
        "unknown device class denied");
    PeripheralDescriptor untrusted = externalHid;
    untrusted.driverDigest = std::string(64, 'e');
    Check(policy.EvaluateAttachment(untrusted, ctx).policyId == "peripheral.driver_not_allowlisted",
        "device with non-allowlisted driver digest denied");
    untrusted = externalHid;
    untrusted.driverSignedByOs = false;
    Check(policy.EvaluateAttachment(untrusted, ctx).verdict == GuardVerdict::DENY,
        "device with unsigned driver denied");
    untrusted = externalHid;
    untrusted.driverOutOfTree = true;
    Check(policy.EvaluateAttachment(untrusted, ctx).verdict == GuardVerdict::DENY,
        "device with out-of-tree driver denied");

    Check(policy.EvaluateRawDeviceNodeAccess("app", "/dev/sda").verdict == GuardVerdict::DENY,
        "app raw device access denied");
    Check(policy.EvaluateRawDeviceNodeAccess("skill", "/dev/usb1").verdict == GuardVerdict::DENY,
        "skill raw device access denied");
    Check(policy.EvaluateRawDeviceNodeAccess("system_core", "/dev/sda").verdict == GuardVerdict::ALLOW,
        "system core raw device access allowed");
    Check(policy.EvaluateRawDeviceNodeAccess("system_core", "/sys/class/block").verdict ==
        GuardVerdict::DENY, "system core non-/dev node path denied");
}

}  // namespace

int main() {
    TestAppEmptyBaselineAndForbiddenPermissions();
    TestAppTemporaryGrantLifecycle();
    TestAppValidation();
    TestPowerGate();
    TestPeripheralAndDriverIsolation();
    std::cout << "[system-guard-policy-test] result=" << (failed == 0 ? "PASS" : "FAIL")
              << " total=" << total << " failed=" << failed << "\n";
    return failed == 0 ? 0 : 1;
}