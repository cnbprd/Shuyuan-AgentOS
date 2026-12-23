/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_SKILL_GATEWAY_POLICY_H
#define SHUYUAN_SKILL_GATEWAY_POLICY_H

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace OHOS {
namespace Shuyuan {
namespace SkillGateway {

/**
 * 九皋 Skill 准入与调用策略核心（P0）。
 *
 * 设计边界（必须和真实实现分开说）：
 * - 这是纯策略核心，不依赖 OpenHarmony IPC，不读取磁盘、不联网、不执行 Skill。
 * - 不实现密码学签名链：`SkillPackage::signatureVerified` 只能由未来的平台验签器
 *   在 P2 填入；manifest 里的 `signature` 字段本身不产生任何信任。
 * - 不实现静态扫描、沙箱与网络隔离；它只保证“没有 manifest 授权的能力，策略层先拒绝”。
 * - 本文件把 `SKILL.md`/自然语言描述完全排除在策略之外：能力只认结构化 manifest。
 */
enum class Verdict {
    ALLOW = 0,
    DENY = 1,
    NEEDS_APPROVAL = 2,
};

inline const char* ToString(Verdict verdict) {
    switch (verdict) {
        case Verdict::ALLOW:
            return "allow";
        case Verdict::DENY:
            return "deny";
        case Verdict::NEEDS_APPROVAL:
            return "needs_approval";
    }
    return "deny";
}

struct SkillManifest {
    std::string skillId;
    std::string version;
    std::string publisher;
    std::string payloadDigest;  // SHA-256，64 位小写十六进制
    // 预留字段：P2 签名链接入前不参与判定；不要从它推断信任。
    std::string signature;
    std::vector<std::string> fileRead;
    std::vector<std::string> fileWrite;
    std::vector<std::string> network;     // host:port
    std::vector<std::string> device;
    std::vector<std::string> crossAgent;
    std::vector<std::string> dataReads;   // public / internal / private / secret
    std::vector<std::string> dataEgress;  // 域名，必须与 network 的 host 对齐
};

struct InstalledSkill {
    SkillManifest manifest;
    std::unordered_set<std::string> capabilityKeys;
};

struct SkillPackage {
    SkillManifest manifest;
    std::string observedPayloadDigest;  // 由加载器对实际包字节计算后传入
    // 未来验签器（P2）的结果；P0 生产路径必须保持 false。
    bool signatureVerified = false;
    // 仅由 OS 内置加载路径设置；第三方包永远不能自报为 true。
    bool builtinTrusted = false;
    // 安装时用户确认过的能力键（CanonicalCapabilityKeys 的输出）。
    // 升级新增能力时若这里没有新键，准入必须失败并要求重新授权。
    std::vector<std::string> userApprovedCapabilities;
};

struct SkillCall {
    std::string action;    // file.read / file.write / network / device / cross_agent
    std::string resource;  // 路径、host:port 或能力标识
};

inline bool IsLowerHex64(const std::string& value) {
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

inline bool HasControlOrBackslash(const std::string& value) {
    for (unsigned char ch : value) {
        if (ch < 0x20 || ch == 0x7f || ch == '\\') {
            return true;
        }
    }
    return false;
}

inline bool IsSafeIdentifier(const std::string& value, size_t maxBytes = 128) {
    if (value.empty() || value.size() > maxBytes || value == "." || value == "..") {
        return false;
    }
    for (unsigned char ch : value) {
        const bool ok = std::isalnum(ch) || ch == '.' || ch == '_' || ch == '-';
        if (!ok) {
            return false;
        }
    }
    return value.find("..") == std::string::npos;
}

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

struct SemVer {
    uint32_t major = 0;
    uint32_t minor = 0;
    uint32_t patch = 0;
};

inline std::optional<SemVer> ParseVersion(const std::string& version) {
    if (version.empty() || version.size() > 64) {
        return std::nullopt;
    }
    std::vector<std::string> parts;
    size_t start = 0;
    while (start <= version.size()) {
        const size_t dot = version.find('.', start);
        const size_t end = (dot == std::string::npos) ? version.size() : dot;
        if (end == start || end - start > 9) {
            return std::nullopt;
        }
        parts.push_back(version.substr(start, end - start));
        if (dot == std::string::npos) {
            break;
        }
        start = dot + 1;
    }
    if (parts.size() != 3) {
        return std::nullopt;
    }
    uint32_t nums[3] = {0, 0, 0};
    for (size_t i = 0; i < 3; ++i) {
        const std::string& part = parts[i];
        if (part.empty()) {
            return std::nullopt;
        }
        if (part.size() > 1 && part[0] == '0') {
            return std::nullopt;
        }
        uint64_t value = 0;
        for (char ch : part) {
            if (ch < '0' || ch > '9') {
                return std::nullopt;
            }
            value = value * 10 + static_cast<uint64_t>(ch - '0');
            if (value > 999999999ULL) {
                return std::nullopt;
            }
        }
        nums[i] = static_cast<uint32_t>(value);
    }
    return SemVer{nums[0], nums[1], nums[2]};
}

inline int CompareVersion(const SemVer& a, const SemVer& b) {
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

inline bool IsSafeAbsolutePath(const std::string& path, bool allowGlobTail) {
    if (path.empty() || path.size() > 512 || path[0] != '/' || path == "/") {
        return false;
    }
    if (HasControlOrBackslash(path) || path.find("//") != std::string::npos) {
        return false;
    }
    if (path.back() == '/') {
        return false;
    }
    const bool hasTailGlob = path.size() > 3 &&
        path.compare(path.size() - 3, 3, "/**") == 0;
    if (hasTailGlob && !allowGlobTail) {
        return false;
    }
    std::string body = hasTailGlob ? path.substr(0, path.size() - 3) : path;
    if (body.empty() || body[0] != '/') {
        return false;
    }
    size_t start = 1;
    while (start <= body.size()) {
        const size_t slash = body.find('/', start);
        const size_t end = (slash == std::string::npos) ? body.size() : slash;
        if (end == start) {
            return false;
        }
        const std::string seg = body.substr(start, end - start);
        if (seg == "." || seg == ".." || seg.find('*') != std::string::npos) {
            return false;
        }
        if (slash == std::string::npos) {
            break;
        }
        start = slash + 1;
    }
    // 禁止把系统/固件/内核接口声明成 Skill 常规文件能力。
    const std::string first = body.substr(1, body.find('/', 1) - 1);
    if (first == "system" || first == "vendor" || first == "proc" ||
        first == "sys" || first == "dev") {
        return false;
    }
    return true;
}

inline bool IsSafeHost(const std::string& host) {
    if (host.empty() || host.size() > 253 || host.front() == '.' || host.back() == '.') {
        return false;
    }
    if (host.find("..") != std::string::npos) {
        return false;
    }
    for (unsigned char ch : host) {
        if (std::isalnum(ch) || ch == '.' || ch == '-') {
            continue;
        }
        return false;
    }
    return true;
}

inline bool IsSafeHostPort(const std::string& endpoint, std::string* hostOut = nullptr,
    uint16_t* portOut = nullptr) {
    if (endpoint.empty() || endpoint.size() > 300) {
        return false;
    }
    const size_t colon = endpoint.find(':');
    if (colon == std::string::npos || endpoint.find(':', colon + 1) != std::string::npos) {
        return false;
    }
    const std::string host = endpoint.substr(0, colon);
    const std::string portText = endpoint.substr(colon + 1);
    if (!IsSafeHost(host) || portText.empty() || portText.size() > 5) {
        return false;
    }
    if (portText.size() > 1 && portText[0] == '0') {
        return false;
    }
    uint32_t port = 0;
    for (char ch : portText) {
        if (ch < '0' || ch > '9') {
            return false;
        }
        port = port * 10 + static_cast<uint32_t>(ch - '0');
    }
    if (port == 0 || port > 65535) {
        return false;
    }
    if (hostOut != nullptr) {
        *hostOut = host;
    }
    if (portOut != nullptr) {
        *portOut = static_cast<uint16_t>(port);
    }
    return true;
}

inline std::string LowerAscii(std::string value) {
    for (char& ch : value) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    }
    return value;
}

inline bool IsDataLabel(const std::string& label) {
    return label == "public" || label == "internal" ||
        label == "private" || label == "secret";
}

inline bool ValidateManifest(const SkillManifest& manifest, std::string& reason) {
    if (!IsSafeIdentifier(manifest.skillId)) {
        reason = "invalid skill_id";
        return false;
    }
    if (!ParseVersion(manifest.version).has_value()) {
        reason = "invalid version (expected X.Y.Z)";
        return false;
    }
    if (!IsSafeIdentifier(manifest.publisher)) {
        reason = "invalid publisher";
        return false;
    }
    if (!IsLowerHex64(manifest.payloadDigest)) {
        reason = "invalid payload_digest (expected 64 lowercase hex)";
        return false;
    }
    const size_t total = manifest.fileRead.size() + manifest.fileWrite.size() +
        manifest.network.size() + manifest.device.size() + manifest.crossAgent.size() +
        manifest.dataReads.size() + manifest.dataEgress.size();
    if (total > 256) {
        reason = "manifest capability count exceeds 256";
        return false;
    }
    for (const auto& path : manifest.fileRead) {
        if (!IsSafeAbsolutePath(path, true)) {
            reason = "invalid file_read path: " + path;
            return false;
        }
    }
    for (const auto& path : manifest.fileWrite) {
        if (!IsSafeAbsolutePath(path, true)) {
            reason = "invalid file_write path: " + path;
            return false;
        }
    }
    std::unordered_set<std::string> networkHosts;
    for (const auto& endpoint : manifest.network) {
        std::string host;
        if (!IsSafeHostPort(endpoint, &host)) {
            reason = "invalid network endpoint: " + endpoint;
            return false;
        }
        networkHosts.insert(LowerAscii(host));
    }
    for (const auto& dev : manifest.device) {
        if (!IsSafeIdentifier(dev, 64)) {
            reason = "invalid device identifier: " + dev;
            return false;
        }
    }
    for (const auto& agent : manifest.crossAgent) {
        if (!IsSafeIdentifier(agent, 64)) {
            reason = "invalid cross_agent identifier: " + agent;
            return false;
        }
    }
    for (const auto& label : manifest.dataReads) {
        if (!IsDataLabel(label)) {
            reason = "invalid data_reads label: " + label;
            return false;
        }
    }
    for (const auto& host : manifest.dataEgress) {
        if (!IsSafeHost(host)) {
            reason = "invalid data_egress host: " + host;
            return false;
        }
        if (networkHosts.find(LowerAscii(host)) == networkHosts.end()) {
            reason = "data_egress host not present in network allowlist: " + host;
            return false;
        }
    }
    // network 与 data_egress 必须一致：只开网络不允许“无出口声明”的暗通道。
    for (const auto& endpoint : manifest.network) {
        std::string host;
        IsSafeHostPort(endpoint, &host);
        const std::string lowered = LowerAscii(host);
        bool found = false;
        for (const auto& egressHost : manifest.dataEgress) {
            if (LowerAscii(egressHost) == lowered) {
                found = true;
                break;
            }
        }
        if (!found) {
            reason = "network host missing data_egress declaration: " + host;
            return false;
        }
    }
    return true;
}

inline std::vector<std::string> CanonicalCapabilityKeys(const SkillManifest& manifest) {
    std::vector<std::string> keys;
    for (const auto& path : manifest.fileRead) {
        keys.push_back("file_read:" + path);
    }
    for (const auto& path : manifest.fileWrite) {
        keys.push_back("file_write:" + path);
    }
    for (const auto& endpoint : manifest.network) {
        keys.push_back("network:" + LowerAscii(endpoint));
    }
    for (const auto& dev : manifest.device) {
        keys.push_back("device:" + dev);
    }
    for (const auto& agent : manifest.crossAgent) {
        keys.push_back("cross_agent:" + agent);
    }
    for (const auto& label : manifest.dataReads) {
        keys.push_back("data_read:" + label);
    }
    for (const auto& host : manifest.dataEgress) {
        keys.push_back("data_egress:" + LowerAscii(host));
    }
    std::sort(keys.begin(), keys.end());
    keys.erase(std::unique(keys.begin(), keys.end()), keys.end());
    return keys;
}

inline bool MatchesPathPattern(const std::string& pattern, const std::string& resource) {
    if (!IsSafeAbsolutePath(resource, false)) {
        return false;
    }
    if (pattern.size() > 3 && pattern.compare(pattern.size() - 3, 3, "/**") == 0) {
        const std::string prefix = pattern.substr(0, pattern.size() - 3);
        return resource.size() > prefix.size() + 1 &&
            resource.compare(0, prefix.size(), prefix) == 0 &&
            resource[prefix.size()] == '/';
    }
    return resource == pattern;
}

inline bool MatchesAnyPath(const std::vector<std::string>& patterns, const std::string& resource) {
    for (const auto& pattern : patterns) {
        if (MatchesPathPattern(pattern, resource)) {
            return true;
        }
    }
    return false;
}

inline bool MatchesEndpoint(const std::vector<std::string>& endpoints, const std::string& resource) {
    std::string host;
    uint16_t port = 0;
    if (!IsSafeHostPort(resource, &host, &port)) {
        return false;
    }
    const std::string lowered = LowerAscii(host) + ":" + std::to_string(port);
    for (const auto& endpoint : endpoints) {
        std::string allowedHost;
        uint16_t allowedPort = 0;
        if (!IsSafeHostPort(endpoint, &allowedHost, &allowedPort)) {
            continue;
        }
        if (LowerAscii(allowedHost) + ":" + std::to_string(allowedPort) == lowered) {
            return true;
        }
    }
    return false;
}

inline std::string MakeProvenance(const SkillManifest& manifest) {
    return "skill:" + manifest.skillId + "@" + manifest.version + "#" + manifest.payloadDigest;
}

class SkillGatewayPolicy {
public:
    Verdict AdmitSkill(const SkillPackage& package, std::string& reason) {
        const SkillManifest& manifest = package.manifest;
        if (!ValidateManifest(manifest, reason)) {
            return Verdict::DENY;
        }
        if (package.observedPayloadDigest != manifest.payloadDigest) {
            reason = "payload digest mismatch";
            return Verdict::DENY;
        }
        if (IsRevoked(manifest.skillId, manifest.version)) {
            reason = "skill version revoked";
            return Verdict::DENY;
        }
        if (!package.builtinTrusted && !package.signatureVerified) {
            reason = "publisher signature not verified (P2 hook)";
            return Verdict::DENY;
        }

        const auto newKeys = CanonicalCapabilityKeys(manifest);
        std::unordered_set<std::string> newKeySet(newKeys.begin(), newKeys.end());
        if (!package.builtinTrusted) {
            const std::unordered_set<std::string> approved(
                package.userApprovedCapabilities.begin(), package.userApprovedCapabilities.end());
            for (const auto& key : newKeys) {
                if (approved.find(key) == approved.end()) {
                    reason = "capability not granted: " + key;
                    return Verdict::DENY;
                }
            }
        }

        const auto it = installed_.find(manifest.skillId);
        if (it != installed_.end()) {
            const SkillManifest& old = it->second.manifest;
            if (old.publisher != manifest.publisher) {
                reason = "publisher switch is forbidden";
                return Verdict::DENY;
            }
            const auto newVersion = ParseVersion(manifest.version);
            const auto oldVersion = ParseVersion(old.version);
            if (!newVersion.has_value() || !oldVersion.has_value()) {
                reason = "invalid installed version state";
                return Verdict::DENY;
            }
            const int cmp = CompareVersion(*newVersion, *oldVersion);
            if (cmp < 0) {
                reason = "version downgrade is forbidden";
                return Verdict::DENY;
            }
            if (cmp == 0) {
                if (old.payloadDigest != manifest.payloadDigest) {
                    reason = "same version with different payload digest";
                    return Verdict::DENY;
                }
                reason = "already installed";
                return Verdict::ALLOW;
            }
        }

        InstalledSkill record;
        record.manifest = manifest;
        record.capabilityKeys = std::move(newKeySet);
        installed_[manifest.skillId] = std::move(record);
        reason = "admitted";
        return Verdict::ALLOW;
    }

    Verdict InvokeSkill(const std::string& skillId, const SkillCall& call,
        std::string& reason, std::string& provenance) const {
        provenance.clear();
        const auto it = installed_.find(skillId);
        if (it == installed_.end()) {
            reason = "skill not installed";
            return Verdict::DENY;
        }
        const SkillManifest& manifest = it->second.manifest;
        provenance = MakeProvenance(manifest);
        if (IsRevoked(manifest.skillId, manifest.version)) {
            reason = "skill version revoked";
            return Verdict::DENY;
        }

        if (call.action == "file.read") {
            if (!IsSafeAbsolutePath(call.resource, false)) {
                reason = "invalid file.read resource";
                return Verdict::DENY;
            }
            if (MatchesAnyPath(manifest.fileRead, call.resource)) {
                reason = "file.read allowed by manifest";
                return Verdict::ALLOW;
            }
            reason = "file.read outside manifest allowlist";
            return Verdict::DENY;
        }
        if (call.action == "file.write") {
            if (!IsSafeAbsolutePath(call.resource, false)) {
                reason = "invalid file.write resource";
                return Verdict::DENY;
            }
            if (MatchesAnyPath(manifest.fileWrite, call.resource)) {
                reason = "file.write requires approval";
                return Verdict::NEEDS_APPROVAL;
            }
            reason = "file.write outside manifest allowlist";
            return Verdict::DENY;
        }
        if (call.action == "network") {
            if (!MatchesEndpoint(manifest.network, call.resource)) {
                reason = "network destination outside manifest allowlist";
                return Verdict::DENY;
            }
            reason = "network egress requires approval";
            return Verdict::NEEDS_APPROVAL;
        }
        if (call.action == "device") {
            if (!IsSafeIdentifier(call.resource, 64)) {
                reason = "invalid device resource";
                return Verdict::DENY;
            }
            if (std::find(manifest.device.begin(), manifest.device.end(), call.resource) !=
                manifest.device.end()) {
                reason = "device access requires approval";
                return Verdict::NEEDS_APPROVAL;
            }
            reason = "device access outside manifest allowlist";
            return Verdict::DENY;
        }
        if (call.action == "cross_agent") {
            if (!IsSafeIdentifier(call.resource, 64)) {
                reason = "invalid cross_agent resource";
                return Verdict::DENY;
            }
            if (std::find(manifest.crossAgent.begin(), manifest.crossAgent.end(), call.resource) !=
                manifest.crossAgent.end()) {
                reason = "cross_agent call requires approval";
                return Verdict::NEEDS_APPROVAL;
            }
            reason = "cross_agent target outside manifest allowlist";
            return Verdict::DENY;
        }
        if (IsPowerActionName(call.action)) {
            reason = "power actions are system shutdown-center only";
            return Verdict::DENY;
        }
        // shell.exec / process.exec / 动态加载等不在允许的能力类别里，默认拒绝。
        reason = "action not in allowed capability categories";
        return Verdict::DENY;
    }

    bool Revoke(const std::string& skillId, const std::string& version) {
        if (!IsSafeIdentifier(skillId) || !ParseVersion(version).has_value()) {
            return false;
        }
        revoked_.insert(skillId + "@" + version);
        return true;
    }

    bool IsRevoked(const std::string& skillId, const std::string& version) const {
        return revoked_.find(skillId + "@" + version) != revoked_.end();
    }

    const InstalledSkill* FindInstalled(const std::string& skillId) const {
        const auto it = installed_.find(skillId);
        return it == installed_.end() ? nullptr : &it->second;
    }

    void Reset() {
        installed_.clear();
        revoked_.clear();
    }

private:
    std::unordered_map<std::string, InstalledSkill> installed_;
    std::unordered_set<std::string> revoked_;
};

}  // namespace SkillGateway
}  // namespace Shuyuan
}  // namespace OHOS

#endif  // SHUYUAN_SKILL_GATEWAY_POLICY_H