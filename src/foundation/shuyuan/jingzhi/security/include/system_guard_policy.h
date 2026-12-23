/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_SYSTEM_GUARD_POLICY_H
#define SHUYUAN_SYSTEM_GUARD_POLICY_H

#include <cctype>
#include <cstddef>
#include <cstdint>
#include <string>
#include <unordered_map>
#include <unordered_set>

namespace OHOS {
namespace Shuyuan {
namespace Security {

/**
 * 系统门禁纯策略核心（P0 / P1 架构预留）。
 *
 * 覆盖三件事：
 * 1) 应用权限门禁：任何来源（第三方、应用商店、官方渠道、管理员批准）的 App 默认权限集为空；
 *    系统禁忌权限永远不可授予，普通能力也只能短期、精确、限次地临时授权；签名/渠道/管理员
 *    批准只是来源标签，不产生权限，也不构成“空白签名”。
 * 2) 电源动作门禁：关机/重启/睡眠/休眠等只能由系统内受信任的“岁除/shutdown_center”在物理
 *    确认后请求；App、Skill、外部进程、普通系统服务一律拒绝。
 * 3) 外设/驱动隔离：驱动必须由系统镜像签名并登记；外部设备默认需要用户确认，DMA 设备必须
 *    具备 IOMMU 保护；App/Skill 不得直接访问 /dev 原始设备节点。
 *
 * 边界：这是无 IO 的纯策略核，不读取磁盘/不联网/不验签/不操作硬件，也不会自行执行动作。
 * 上线必须由安装器、包管理器、屏藩 broker/LSM、USB 授权、IOMMU 与内核模块加载器在管理员
 * /App 进程之外强制执行；仅靠本头文件不能宣称已防住恶意软件、外设或驱动。
 */

enum class GuardVerdict {
    ALLOW = 0,
    DENY = 1,
    NEEDS_APPROVAL = 2,
};

inline const char* ToString(GuardVerdict verdict) {
    switch (verdict) {
        case GuardVerdict::ALLOW:
            return "allow";
        case GuardVerdict::DENY:
            return "deny";
        case GuardVerdict::NEEDS_APPROVAL:
            return "needs_approval";
    }
    return "deny";
}

struct GuardDecision {
    GuardVerdict verdict = GuardVerdict::DENY;
    std::string policyId;
    std::string reason;
};

inline GuardDecision MakeGuardDecision(GuardVerdict verdict, const std::string& policyId,
    const std::string& reason) {
    GuardDecision decision;
    decision.verdict = verdict;
    decision.policyId = policyId;
    decision.reason = reason;
    return decision;
}

inline bool IsGuardToken(const std::string& value, size_t maxBytes = 128) {
    if (value.empty() || value.size() > maxBytes || value == "." || value == "..") {
        return false;
    }
    for (unsigned char ch : value) {
        const bool ok = std::isalnum(ch) || ch == '.' || ch == '_' || ch == '-' ||
            ch == ':' || ch == '@';
        if (!ok) {
            return false;
        }
    }
    return value.find("..") == std::string::npos;
}

inline bool IsGuardHexDigest64(const std::string& value) {
    if (value.size() != 64) {
        return false;
    }
    for (char ch : value) {
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) {
            return false;
        }
    }
    return true;
}

inline bool IsSafeGuardResource(const std::string& value) {
    if (value.empty() || value.size() > 512 || value == "." || value == "..") {
        return false;
    }
    for (unsigned char ch : value) {
        if (ch < 0x20 || ch == 0x7f || ch == '*' || ch == '?' || ch == '\\') {
            return false;
        }
    }
    return value.find("..") == std::string::npos;
}

struct GuardSemVer {
    uint32_t major = 0;
    uint32_t minor = 0;
    uint32_t patch = 0;
};

inline bool ParseGuardSemVer(const std::string& value, GuardSemVer& out) {
    if (value.empty() || value.size() > 64) {
        return false;
    }
    uint32_t parts[3] = {0, 0, 0};
    size_t partIndex = 0;
    size_t start = 0;
    while (start <= value.size()) {
        const size_t dot = value.find('.', start);
        const size_t end = (dot == std::string::npos) ? value.size() : dot;
        if (end == start || end - start > 9 || partIndex >= 3) {
            return false;
        }
        if (end - start > 1 && value[start] == '0') {
            return false;
        }
        uint64_t number = 0;
        for (size_t i = start; i < end; ++i) {
            if (value[i] < '0' || value[i] > '9') {
                return false;
            }
            number = number * 10 + static_cast<uint64_t>(value[i] - '0');
            if (number > 999999999ULL) {
                return false;
            }
        }
        parts[partIndex++] = static_cast<uint32_t>(number);
        if (dot == std::string::npos) {
            break;
        }
        start = dot + 1;
    }
    if (partIndex != 3) {
        return false;
    }
    out = GuardSemVer{parts[0], parts[1], parts[2]};
    return true;
}

inline int CompareGuardSemVer(const GuardSemVer& a, const GuardSemVer& b) {
    if (a.major != b.major) {
        return a.major < b.major ? -1 : 1;
    }
    if (a.minor != b.minor) {
        return a.minor < b.minor ? -1 : 1;
    }
    if (a.patch != b.patch) {
        return a.patch < b.patch ? -1 : 1;
    }
    return 0;
}

inline bool IsValidGuardCapability(const std::string& capability) {
    if (capability.empty() || capability.size() > 64) {
        return false;
    }
    size_t segments = 0;
    size_t start = 0;
    while (start <= capability.size()) {
        const size_t dot = capability.find('.', start);
        const size_t end = (dot == std::string::npos) ? capability.size() : dot;
        if (end == start) {
            return false;
        }
        const std::string seg = capability.substr(start, end - start);
        if (!std::islower(static_cast<unsigned char>(seg[0])) ||
            !std::isalnum(static_cast<unsigned char>(seg[0]))) {
            return false;
        }
        for (unsigned char ch : seg) {
            if (!(std::islower(ch) || std::isdigit(ch) || ch == '_' || ch == '-')) {
                return false;
            }
        }
        ++segments;
        if (dot == std::string::npos) {
            break;
        }
        start = dot + 1;
    }
    return segments >= 2 && segments <= 4;
}

inline std::string FirstCapabilitySegment(const std::string& capability) {
    const size_t dot = capability.find('.');
    return dot == std::string::npos ? capability : capability.substr(0, dot);
}

inline bool IsForbiddenSystemPermission(const std::string& capability) {
    if (!IsValidGuardCapability(capability)) {
        return true;
    }
    const std::string root = FirstCapabilitySegment(capability);
    if (root == "system" || root == "permission" || root == "sepolicy" || root == "kernel" ||
        root == "boot" || root == "power" || root == "package" || root == "admin" ||
        root == "audit" || root == "account" || root == "user") {
        return true;
    }
    if (capability == "shell.exec" || capability == "process.exec" ||
        capability == "process.spawn" || capability == "device.raw" ||
        capability == "device.kernel" || capability == "device.node" ||
        capability == "fs.system.write" || capability == "fs.vendor.write" ||
        capability == "fs.boot.write") {
        return true;
    }
    return false;
}

inline bool IsTemporaryAppCapabilityAllowed(const std::string& capability) {
    if (!IsValidGuardCapability(capability) || IsForbiddenSystemPermission(capability)) {
        return false;
    }
    const std::string root = FirstCapabilitySegment(capability);
    return root == "file" || root == "network" || root == "camera" || root == "microphone" ||
        root == "location" || root == "clipboard" || root == "contacts" || root == "calendar" ||
        root == "notification" || root == "device" || root == "bluetooth" || root == "usb";
}

enum class AppSource {
    THIRD_PARTY = 0,
    STORE = 1,
    OFFICIAL = 2,
    SYSTEM_BUILTIN = 3,
};

inline const char* ToString(AppSource source) {
    switch (source) {
        case AppSource::THIRD_PARTY:
            return "third_party";
        case AppSource::STORE:
            return "store";
        case AppSource::OFFICIAL:
            return "official";
        case AppSource::SYSTEM_BUILTIN:
            return "system_builtin";
    }
    return "third_party";
}

struct AppIdentity {
    std::string appId;
    std::string version;
    std::string publisher;
    std::string payloadDigest;  // SHA-256，64 位小写十六进制
    AppSource source = AppSource::THIRD_PARTY;
    // 以下三项只是来源/审批标签，不能换算成任何常驻权限，也不是“空白签名”。
    bool signatureVerified = false;
    bool storeApproved = false;
    bool adminApproved = false;
};

struct AppPackage {
    AppIdentity identity;
    std::string observedPayloadDigest;
};

struct AppCapabilityGrant {
    std::string grantId;
    std::string appId;
    std::string appVersion;
    std::string appDigest;
    std::string capability;
    std::string resource;       // 精确资源，不接受通配符/前缀
    int64_t issuedAtEpoch = 0;
    int64_t expiresAtEpoch = 0;
    uint32_t maxUses = 1;
    std::string grantedBy;      // 用户/授权界面主体；管理员批准不是永久授权
};

struct AppActionRequest {
    std::string appId;
    std::string appVersion;
    std::string appDigest;
    std::string capability;
    std::string resource;
    int64_t nowEpoch = 0;       // 由安装器/策略强制点传入可信时间
};

inline bool ValidateAppIdentity(const AppIdentity& identity, std::string& reason) {
    if (!IsGuardToken(identity.appId)) {
        reason = "invalid app_id";
        return false;
    }
    GuardSemVer version;
    if (!ParseGuardSemVer(identity.version, version)) {
        reason = "invalid app version";
        return false;
    }
    if (!IsGuardToken(identity.publisher)) {
        reason = "invalid publisher";
        return false;
    }
    if (!IsGuardHexDigest64(identity.payloadDigest)) {
        reason = "invalid payload digest";
        return false;
    }
    return true;
}

/**
 * 应用权限门禁：
 * - 任何来源的 App 安装后权限基线都是空集；
 * - 无临时 grant 时所有动作 DENY；
 * - 禁忌系统权限永远 DENY，不受 source/signatureVerified/storeApproved/adminApproved 影响；
 * - 临时 grant 绑定 appId+version+payloadDigest+capability+resource，TTL ≤900 秒、限次、可撤销；
 * - App 升级后旧版本 grant 不再匹配，必须重新授权（升级时清理旧 grant）。
 */
class AppPrivilegePolicy {
public:
    static constexpr int64_t kMaxTemporaryGrantTtlSeconds = 900;
    static constexpr uint32_t kMaxTemporaryGrantUses = 32;

    bool AdmitApp(const AppPackage& package, std::string& reason) {
        if (!ValidateAppIdentity(package.identity, reason)) {
            return false;
        }
        if (package.observedPayloadDigest != package.identity.payloadDigest) {
            reason = "payload digest mismatch";
            return false;
        }
        const AppIdentity& next = package.identity;
        const auto it = installed_.find(next.appId);
        if (it != installed_.end()) {
            const AppIdentity& old = it->second;
            if (old.publisher != next.publisher) {
                reason = "publisher switch is forbidden";
                return false;
            }
            GuardSemVer oldVersion;
            GuardSemVer newVersion;
            if (!ParseGuardSemVer(old.version, oldVersion) ||
                !ParseGuardSemVer(next.version, newVersion)) {
                reason = "invalid installed version state";
                return false;
            }
            const int cmp = CompareGuardSemVer(newVersion, oldVersion);
            if (cmp < 0) {
                reason = "version downgrade is forbidden";
                return false;
            }
            if (cmp == 0) {
                if (old.payloadDigest != next.payloadDigest) {
                    reason = "same version with different payload digest";
                    return false;
                }
                reason = "already installed";
                return true;
            }
            RemoveGrantsForApp(next.appId);
        }
        installed_[next.appId] = next;
        reason = "admitted with empty permission baseline";
        return true;
    }

    bool InstallTemporaryGrant(const AppCapabilityGrant& grant, std::string& reason) {
        if (!IsGuardToken(grant.grantId)) {
            reason = "invalid grant_id";
            return false;
        }
        const auto appIt = installed_.find(grant.appId);
        if (appIt == installed_.end() || appIt->second.version != grant.appVersion ||
            appIt->second.payloadDigest != grant.appDigest) {
            reason = "app/version/digest mismatch";
            return false;
        }
        if (!IsValidGuardCapability(grant.capability) ||
            IsForbiddenSystemPermission(grant.capability)) {
            reason = "forbidden system permission cannot be granted";
            return false;
        }
        if (!IsTemporaryAppCapabilityAllowed(grant.capability)) {
            reason = "capability is not temporary-grantable to apps";
            return false;
        }
        if (!IsSafeGuardResource(grant.resource)) {
            reason = "invalid resource (wildcards/control/dotdot rejected)";
            return false;
        }
        if (grant.issuedAtEpoch <= 0 || grant.expiresAtEpoch <= grant.issuedAtEpoch) {
            reason = "invalid grant validity window";
            return false;
        }
        if (grant.expiresAtEpoch - grant.issuedAtEpoch > kMaxTemporaryGrantTtlSeconds) {
            reason = "temporary grant ttl exceeds limit";
            return false;
        }
        if (grant.maxUses == 0 || grant.maxUses > kMaxTemporaryGrantUses) {
            reason = "invalid max_uses";
            return false;
        }
        if (!IsGuardToken(grant.grantedBy)) {
            reason = "invalid granted_by";
            return false;
        }
        if (grants_.find(grant.grantId) != grants_.end()) {
            reason = "grant_id already exists";
            return false;
        }
        for (const auto& entry : grants_) {
            if (SameGrantTarget(entry.second.grant, grant)) {
                reason = "duplicate temporary grant for the same exact target";
                return false;
            }
        }
        grants_.emplace(grant.grantId, GrantState{grant, 0});
        return true;
    }

    GuardDecision EvaluateAppAction(const AppActionRequest& request) {
        if (!IsGuardToken(request.appId) || !IsGuardToken(request.appVersion) ||
            !IsGuardHexDigest64(request.appDigest) || !IsValidGuardCapability(request.capability) ||
            !IsSafeGuardResource(request.resource) || request.nowEpoch <= 0) {
            return MakeGuardDecision(GuardVerdict::DENY, "app.request.invalid",
                "invalid app action request");
        }
        if (IsForbiddenSystemPermission(request.capability)) {
            return MakeGuardDecision(GuardVerdict::DENY, "app.forbidden_system_permission",
                "forbidden system permission denied regardless of source/signature/admin approval");
        }
        if (!IsTemporaryAppCapabilityAllowed(request.capability)) {
            return MakeGuardDecision(GuardVerdict::DENY, "app.capability_not_grantable",
                "capability is not temporary-grantable to apps");
        }
        const auto appIt = installed_.find(request.appId);
        if (appIt == installed_.end() || appIt->second.version != request.appVersion ||
            appIt->second.payloadDigest != request.appDigest) {
            return MakeGuardDecision(GuardVerdict::DENY, "app.not_installed_or_version_mismatch",
                "app not installed or version/digest mismatch");
        }
        for (auto& entry : grants_) {
            GrantState& state = entry.second;
            const AppCapabilityGrant& grant = state.grant;
            if (grant.appId != request.appId || grant.appVersion != request.appVersion ||
                grant.appDigest != request.appDigest || grant.capability != request.capability ||
                grant.resource != request.resource) {
                continue;
            }
            if (request.nowEpoch < grant.issuedAtEpoch) {
                return MakeGuardDecision(GuardVerdict::DENY, "app.grant.not_yet_valid",
                    "temporary grant not yet valid");
            }
            if (request.nowEpoch >= grant.expiresAtEpoch) {
                return MakeGuardDecision(GuardVerdict::DENY, "app.grant.expired",
                    "temporary grant expired");
            }
            if (state.usedCount >= grant.maxUses) {
                return MakeGuardDecision(GuardVerdict::DENY, "app.grant.exhausted",
                    "temporary grant exhausted");
            }
            ++state.usedCount;
            return MakeGuardDecision(GuardVerdict::ALLOW, "app.temporary." + grant.grantId,
                "exact temporary grant matched");
        }
        return MakeGuardDecision(GuardVerdict::DENY, "app.default_deny",
            "empty permission baseline: no temporary grant");
    }

    void RevokeGrant(const std::string& grantId) {
        grants_.erase(grantId);
    }

    void RevokeApp(const std::string& appId) {
        installed_.erase(appId);
        RemoveGrantsForApp(appId);
    }

    void Reset() {
        installed_.clear();
        grants_.clear();
    }

    size_t AppCount() const {
        return installed_.size();
    }

    size_t GrantCount() const {
        return grants_.size();
    }

private:
    struct GrantState {
        AppCapabilityGrant grant;
        uint32_t usedCount = 0;
    };

    static bool SameGrantTarget(const AppCapabilityGrant& a, const AppCapabilityGrant& b) {
        return a.appId == b.appId && a.appVersion == b.appVersion && a.appDigest == b.appDigest &&
            a.capability == b.capability && a.resource == b.resource;
    }

    void RemoveGrantsForApp(const std::string& appId) {
        for (auto it = grants_.begin(); it != grants_.end();) {
            if (it->second.grant.appId == appId) {
                it = grants_.erase(it);
            } else {
                ++it;
            }
        }
    }

    std::unordered_map<std::string, AppIdentity> installed_;
    std::unordered_map<std::string, GrantState> grants_;
};

enum class PowerAction {
    SHUTDOWN = 0,
    REBOOT = 1,
    SLEEP = 2,
    SUSPEND = 3,
    HIBERNATE = 4,
};

inline const char* ToString(PowerAction action) {
    switch (action) {
        case PowerAction::SHUTDOWN:
            return "shutdown";
        case PowerAction::REBOOT:
            return "reboot";
        case PowerAction::SLEEP:
            return "sleep";
        case PowerAction::SUSPEND:
            return "suspend";
        case PowerAction::HIBERNATE:
            return "hibernate";
    }
    return "invalid";
}

inline bool IsKnownPowerAction(PowerAction action) {
    return action == PowerAction::SHUTDOWN || action == PowerAction::REBOOT ||
        action == PowerAction::SLEEP || action == PowerAction::SUSPEND ||
        action == PowerAction::HIBERNATE;
}

enum class PowerCaller {
    SYSTEM_SHUTDOWN_CENTER = 0,
    SYSTEM_SERVICE = 1,
    APP = 2,
    SKILL = 3,
    EXTERNAL = 4,
    UNKNOWN = 5,
};

inline const char* ToString(PowerCaller caller) {
    switch (caller) {
        case PowerCaller::SYSTEM_SHUTDOWN_CENTER:
            return "system_shutdown_center";
        case PowerCaller::SYSTEM_SERVICE:
            return "system_service";
        case PowerCaller::APP:
            return "app";
        case PowerCaller::SKILL:
            return "skill";
        case PowerCaller::EXTERNAL:
            return "external";
        case PowerCaller::UNKNOWN:
            return "unknown";
    }
    return "unknown";
}

struct PowerRequest {
    PowerCaller caller = PowerCaller::UNKNOWN;
    std::string callerId;
    PowerAction action = PowerAction::SHUTDOWN;
    bool physicalConfirmed = false;
};

inline bool IsPowerActionName(const std::string& action) {
    const size_t dot = action.find('.');
    const std::string root = dot == std::string::npos ? action : action.substr(0, dot);
    const std::string verb = dot == std::string::npos ? "" : action.substr(dot + 1);
    if (root != "power" && root != "system") {
        return false;
    }
    return verb == "shutdown" || verb == "reboot" || verb == "sleep" ||
        verb == "suspend" || verb == "hibernate" || verb == "poweroff";
}

/**
 * 电源动作门禁：只允许系统内受信任的岁除/shutdown_center 在物理确认后请求；
 * App/Skill/外部进程/普通系统服务即使有管理员批准也不能调用关机/睡眠/重启。
 */
inline GuardDecision EvaluatePowerRequest(const PowerRequest& request) {
    if (!IsKnownPowerAction(request.action)) {
        return MakeGuardDecision(GuardVerdict::DENY, "power.invalid_action",
            "invalid power action");
    }
    if (request.caller != PowerCaller::SYSTEM_SHUTDOWN_CENTER ||
        request.callerId != "system:shutdown_center") {
        return MakeGuardDecision(GuardVerdict::DENY, "power.non_system_caller",
            "power action may only be requested by trusted system shutdown center");
    }
    if (!request.physicalConfirmed) {
        return MakeGuardDecision(GuardVerdict::DENY, "power.physical_confirmation_required",
            "shutdown/reboot/sleep requires physical confirmation");
    }
    return MakeGuardDecision(GuardVerdict::ALLOW, "power.system_shutdown_center",
        "trusted system shutdown center with physical confirmation");
}

enum class DeviceBus {
    BUILTIN = 0,
    USB = 1,
    PCIE = 2,
    BLUETOOTH = 3,
    SERIAL = 4,
    UNKNOWN = 5,
};

enum class DeviceClass {
    INTERNAL = 0,
    USB_HID = 1,
    USB_STORAGE = 2,
    USB_NETWORK = 3,
    USB_SERIAL = 4,
    CAMERA = 5,
    AUDIO_INPUT = 6,
    UNKNOWN = 7,
};

struct DriverPackage {
    std::string driverId;
    std::string version;
    std::string digest;  // SHA-256，64 位小写十六进制
    bool signedByOs = false;
    bool fromSystemImage = false;
    bool outOfTree = false;
    bool loadedByApp = false;
};

struct PeripheralDescriptor {
    std::string deviceId;
    DeviceBus bus = DeviceBus::UNKNOWN;
    DeviceClass deviceClass = DeviceClass::UNKNOWN;
    bool external = true;
    bool dmaCapable = false;
    std::string driverId;
    std::string driverDigest;
    bool driverSignedByOs = false;
    bool driverFromSystemImage = false;
    bool driverOutOfTree = false;
};

struct PeripheralContext {
    bool iommuEnforced = false;
    bool userConfirmed = false;
    // 管理员会话不绕过外设隔离；保留字段用于测试/审计标记。
    bool adminSession = false;
};

inline bool ValidateDriverPackage(const DriverPackage& driver, std::string& reason) {
    if (!IsGuardToken(driver.driverId)) {
        reason = "invalid driver_id";
        return false;
    }
    GuardSemVer version;
    if (!ParseGuardSemVer(driver.version, version)) {
        reason = "invalid driver version";
        return false;
    }
    if (!IsGuardHexDigest64(driver.digest)) {
        reason = "invalid driver digest";
        return false;
    }
    if (!driver.signedByOs || !driver.fromSystemImage) {
        reason = "driver must be signed by OS and loaded from system image";
        return false;
    }
    if (driver.outOfTree) {
        reason = "out-of-tree driver is forbidden";
        return false;
    }
    if (driver.loadedByApp) {
        reason = "driver cannot be loaded by an app or skill";
        return false;
    }
    return true;
}

class PeripheralIsolationPolicy {
public:
    bool RegisterSystemDriver(const DriverPackage& driver, std::string& reason) {
        if (!ValidateDriverPackage(driver, reason)) {
            return false;
        }
        trustedDrivers_.insert(driver.driverId + "@" + driver.digest);
        reason = "system driver registered";
        return true;
    }

    GuardDecision EvaluateDriverLoad(const DriverPackage& driver) const {
        std::string reason;
        if (!ValidateDriverPackage(driver, reason)) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.driver_untrusted", reason);
        }
        if (trustedDrivers_.find(driver.driverId + "@" + driver.digest) == trustedDrivers_.end()) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.driver_not_allowlisted",
                "driver digest is not in system driver allowlist");
        }
        return MakeGuardDecision(GuardVerdict::ALLOW, "peripheral.driver_allowlisted",
            "driver signed by OS and allowlisted");
    }

    GuardDecision EvaluateAttachment(const PeripheralDescriptor& device,
        const PeripheralContext& context) const {
        if (!IsGuardToken(device.deviceId) || !IsGuardToken(device.driverId) ||
            !IsGuardHexDigest64(device.driverDigest)) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.request.invalid",
                "invalid device or driver identifier");
        }
        if (device.bus == DeviceBus::UNKNOWN || device.deviceClass == DeviceClass::UNKNOWN) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.unknown_device",
                "unknown device bus or class is denied");
        }
        if (!device.driverSignedByOs || !device.driverFromSystemImage || device.driverOutOfTree) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.driver_untrusted",
                "driver must be OS-signed, from system image and in-tree");
        }
        if (trustedDrivers_.find(device.driverId + "@" + device.driverDigest) ==
            trustedDrivers_.end()) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.driver_not_allowlisted",
                "driver digest is not in system driver allowlist");
        }
        if (device.external && device.dmaCapable && !context.iommuEnforced) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.dma_unprotected",
                "external DMA-capable device requires IOMMU enforcement");
        }
        if (device.external && !context.userConfirmed) {
            return MakeGuardDecision(GuardVerdict::NEEDS_APPROVAL,
                "peripheral.external_requires_confirmation",
                "external device requires explicit user confirmation (admin session is not enough)");
        }
        return MakeGuardDecision(GuardVerdict::ALLOW, "peripheral.isolated",
            "trusted in-system driver and isolation conditions satisfied");
    }

    GuardDecision EvaluateRawDeviceNodeAccess(const std::string& callerKind,
        const std::string& resource) const {
        if (callerKind != "system_core") {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.raw_device_denied",
                "only system core may access raw device nodes");
        }
        if (!IsSafeGuardResource(resource) || resource.rfind("/dev/", 0) != 0) {
            return MakeGuardDecision(GuardVerdict::DENY, "peripheral.raw_device_invalid",
                "invalid raw device node");
        }
        return MakeGuardDecision(GuardVerdict::ALLOW, "peripheral.raw_device_system_core",
            "system core raw device access");
    }

    void Reset() {
        trustedDrivers_.clear();
    }

    size_t TrustedDriverCount() const {
        return trustedDrivers_.size();
    }

private:
    std::unordered_set<std::string> trustedDrivers_;
};

}  // namespace Security
}  // namespace Shuyuan
}  // namespace OHOS

#endif  // SHUYUAN_SYSTEM_GUARD_POLICY_H