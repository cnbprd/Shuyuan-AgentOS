/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_ADMIN_PLANE_POLICY_H
#define SHUYUAN_ADMIN_PLANE_POLICY_H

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
 * 管理员面默认空白名单（P0 纯策略核心）。
 *
 * 定位：
 * - 默认状态是“空集合”：没有任何管理员动作被允许，root(0) / system(1000) 也不例外。
 * - 授权按 (uid, session, action, resource, argsDigest, policyVersion) 精确匹配，
 *   每条授权短期、限次、可撤销、不可重放；不支持通配符和路径前缀。
 * - P0 增加可信上下文契约：session 必须先由受信 broker 装入并绑定 subjectUid/有效期；
 *   请求时间必须单调不回退；策略版本按 generation 只增不减，切换版本清空旧 grant；
 *   requester/approver/witness 需声明不同来源（origin），防止同一进程自批。
 * - 只是策略判定核心：不认证会话、不落盘、不执行动作，也不能替代内核/LSM/broker
 *   强制点。若被劫持的管理员进程能改写本策略、关闭 SELinux 或直接发系统调用，
 *   这个纯策略核心拦不住；上线时必须放在管理员进程之外强制执行。
 * - 时间由调用方注入：生产强制点必须使用可信单调时钟，不能采信被管理人自报时间；
 *   session/policyVersion/origin 的可信性同样由外部 broker/只读策略存储提供。
 * - 非线程安全：调用方需在单一锁内串行化 Install/Evaluate/Revoke。
 */

enum class AdminVerdict {
    ALLOW = 0,
    DENY = 1,
};

inline const char* ToString(AdminVerdict verdict) {
    return verdict == AdminVerdict::ALLOW ? "allow" : "deny";
}

inline constexpr int64_t kMaxAdminGrantTtlSeconds = 300;
inline constexpr uint32_t kMaxAdminGrantUses = 16;
inline constexpr int64_t kMaxAdminSessionTtlSeconds = 900;

struct AdminSession {
    std::string sessionId;
    int32_t subjectUid = -1;
    int64_t issuedAtEpoch = 0;
    int64_t expiresAtEpoch = 0;
};

struct AdminGrant {
    std::string grantId;
    int32_t subjectUid = -1;
    std::string sessionId;
    std::string action;
    std::string resource;
    std::string argsDigest;      // SHA-256，64 位小写十六进制
    std::string policyVersion;   // 只接受已装入的当前只读策略版本；不能由被管管理员自选
    int64_t issuedAtEpoch = 0;
    int64_t expiresAtEpoch = 0;
    uint32_t maxUses = 1;
    // root(0) 必须走 breakGlass；breakGlass 必须双人（approver + witness）且仅一次。
    bool breakGlass = false;
    std::string requesterId;     // 例如 uid:0 / operator:alice
    std::string approverId;      // 必须不同于 requester 与 subject 自身
    std::string witnessId;       // breakGlass 必填，且不同于 requester/approver
    // 来源域（由可信 broker 填入，不能由请求方自报）：防止同一进程/域自批或伪造见证。
    std::string requesterOrigin;
    std::string approverOrigin;
    std::string witnessOrigin;
};

struct AdminActionRequest {
    int32_t callerUid = -1;
    std::string sessionId;
    std::string action;
    std::string resource;
    std::string argsDigest;
    std::string policyVersion;
    int64_t nowEpoch = 0;        // 必须来自可信时钟
};

struct AdminPolicyDecision {
    AdminVerdict verdict = AdminVerdict::DENY;
    std::string policyId;
    std::string reason;
    std::string grantId;
};

inline bool IsSafeAdminToken(const std::string& value, size_t maxBytes = 128) {
    if (value.empty() || value.size() > maxBytes) {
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

inline bool IsAdminHexDigest64(const std::string& value) {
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

inline bool IsSafeAdminResource(const std::string& value) {
    if (value.empty() || value.size() > 512) {
        return false;
    }
    if (value == "." || value == "..") {
        return false;
    }
    for (unsigned char ch : value) {
        if (ch < 0x20 || ch == 0x7f || ch == '*' || ch == '?' || ch == '\\') {
            return false;
        }
    }
    return value.find("..") == std::string::npos;
}

inline bool IsTypedAdminAction(const std::string& action) {
    if (action.empty() || action.size() > 64) {
        return false;
    }
    // 管理员动作必须是命名空间化的结构动词，例如 service.restart / pkg.update / log.export。
    size_t segments = 0;
    size_t start = 0;
    while (start <= action.size()) {
        const size_t dot = action.find('.', start);
        const size_t end = (dot == std::string::npos) ? action.size() : dot;
        if (end == start) {
            return false;
        }
        const std::string seg = action.substr(start, end - start);
        if (seg.empty() || !std::islower(static_cast<unsigned char>(seg[0])) ||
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
    if (segments < 2 || segments > 4) {
        return false;
    }
    // 原始执行/策略改写/审计删除不允许被白名单“授权”绕回。
    if (action == "shell.exec" || action == "shell.run" || action == "process.exec" ||
        action == "process.spawn" || action == "policy.write" || action == "policy.update" ||
        action == "audit.delete" || action == "audit.truncate" || action == "setenforce.set") {
        return false;
    }
    return true;
}

inline std::string AdminSelfPrincipal(int32_t uid) {
    return "uid:" + std::to_string(uid);
}

inline bool ValidateAdminSession(const AdminSession& session, std::string& reason) {
    if (!IsSafeAdminToken(session.sessionId)) {
        reason = "invalid session_id";
        return false;
    }
    if (session.subjectUid < 0) {
        reason = "invalid session subject_uid";
        return false;
    }
    if (session.issuedAtEpoch <= 0 || session.expiresAtEpoch <= session.issuedAtEpoch) {
        reason = "invalid session validity window";
        return false;
    }
    if (session.expiresAtEpoch - session.issuedAtEpoch > kMaxAdminSessionTtlSeconds) {
        reason = "session ttl exceeds limit";
        return false;
    }
    return true;
}

inline bool ValidateAdminGrant(const AdminGrant& grant, std::string& reason) {
    if (!IsSafeAdminToken(grant.grantId)) {
        reason = "invalid grant_id";
        return false;
    }
    if (grant.subjectUid < 0) {
        reason = "invalid subject_uid";
        return false;
    }
    if (!IsSafeAdminToken(grant.sessionId)) {
        reason = "invalid session_id";
        return false;
    }
    if (!IsTypedAdminAction(grant.action)) {
        reason = "invalid or forbidden admin action";
        return false;
    }
    if (!IsSafeAdminResource(grant.resource)) {
        reason = "invalid resource (wildcards/control/dotdot rejected)";
        return false;
    }
    if (!IsAdminHexDigest64(grant.argsDigest)) {
        reason = "invalid args_digest (expected 64 lowercase hex)";
        return false;
    }
    if (!IsSafeAdminToken(grant.policyVersion, 64)) {
        reason = "invalid policy_version";
        return false;
    }
    if (grant.issuedAtEpoch <= 0 || grant.expiresAtEpoch <= grant.issuedAtEpoch) {
        reason = "invalid grant validity window";
        return false;
    }
    if (grant.expiresAtEpoch - grant.issuedAtEpoch > kMaxAdminGrantTtlSeconds) {
        reason = "grant ttl exceeds limit";
        return false;
    }
    if (grant.maxUses == 0 || grant.maxUses > kMaxAdminGrantUses) {
        reason = "invalid max_uses";
        return false;
    }
    if (!IsSafeAdminToken(grant.requesterId)) {
        reason = "invalid requester_id";
        return false;
    }
    if (!IsSafeAdminToken(grant.approverId)) {
        reason = "invalid approver_id";
        return false;
    }
    if (!IsSafeAdminToken(grant.requesterOrigin)) {
        reason = "invalid requester_origin";
        return false;
    }
    if (!IsSafeAdminToken(grant.approverOrigin)) {
        reason = "invalid approver_origin";
        return false;
    }
    if (grant.approverOrigin == grant.requesterOrigin) {
        reason = "approver shares requester origin";
        return false;
    }
    const std::string self = AdminSelfPrincipal(grant.subjectUid);
    if (grant.approverId == grant.requesterId || grant.approverId == self) {
        reason = "approver must be independent from requester and subject";
        return false;
    }
    if (grant.subjectUid == 0 && !grant.breakGlass) {
        reason = "root grants require break_glass";
        return false;
    }
    if (grant.breakGlass) {
        if (!IsSafeAdminToken(grant.witnessId)) {
            reason = "break_glass requires witness_id";
            return false;
        }
        if (!IsSafeAdminToken(grant.witnessOrigin)) {
            reason = "break_glass requires witness_origin";
            return false;
        }
        if (grant.witnessId == grant.requesterId || grant.witnessId == grant.approverId ||
            grant.witnessId == self) {
            reason = "witness must be independent";
            return false;
        }
        if (grant.witnessOrigin == grant.requesterOrigin ||
            grant.witnessOrigin == grant.approverOrigin) {
            reason = "witness shares requester/approver origin";
            return false;
        }
        if (grant.maxUses != 1) {
            reason = "break_glass grant must be single-use";
            return false;
        }
    }
    return true;
}

inline bool ValidateAdminRequest(const AdminActionRequest& request, std::string& reason) {
    if (request.callerUid < 0) {
        reason = "invalid caller_uid";
        return false;
    }
    if (!IsSafeAdminToken(request.sessionId)) {
        reason = "invalid session_id";
        return false;
    }
    if (!IsTypedAdminAction(request.action)) {
        reason = "invalid or forbidden admin action";
        return false;
    }
    if (!IsSafeAdminResource(request.resource)) {
        reason = "invalid resource";
        return false;
    }
    if (!IsAdminHexDigest64(request.argsDigest)) {
        reason = "invalid args_digest";
        return false;
    }
    if (!IsSafeAdminToken(request.policyVersion, 64)) {
        reason = "invalid policy_version";
        return false;
    }
    if (request.nowEpoch <= 0) {
        reason = "invalid trusted time";
        return false;
    }
    return true;
}

class AdminPlanePolicy {
public:
    AdminPlanePolicy() = default;

    /** 受信 broker 装入的会话；未登记/已撤销/过期会话不能发起管理动作。 */
    bool InstallSession(const AdminSession& session, std::string& reason) {
        if (!ValidateAdminSession(session, reason)) {
            return false;
        }
        if (sessions_.find(session.sessionId) != sessions_.end() ||
            revokedSessionIds_.find(session.sessionId) != revokedSessionIds_.end()) {
            reason = "session_id already exists or was revoked";
            return false;
        }
        sessions_.emplace(session.sessionId, session);
        return true;
    }

    /** 只读策略版本必须单调前进；切换版本清空旧 grant，拒绝版本回退。 */
    bool SetPolicyVersion(const std::string& policyVersion, uint64_t generation,
        std::string& reason) {
        if (!IsSafeAdminToken(policyVersion, 64)) {
            reason = "invalid policy_version";
            return false;
        }
        if (generation == 0) {
            reason = "invalid policy generation";
            return false;
        }
        if (currentPolicyGeneration_ != 0 && generation <= currentPolicyGeneration_) {
            reason = "policy generation rollback is forbidden";
            return false;
        }
        currentPolicyVersion_ = policyVersion;
        currentPolicyGeneration_ = generation;
        grants_.clear();
        return true;
    }

    /** 空初始状态：没有任何 grant，所有管理员动作默认拒绝。 */
    bool InstallGrant(const AdminGrant& grant, std::string& reason) {
        if (currentPolicyGeneration_ == 0) {
            reason = "policy version not initialized";
            return false;
        }
        if (grant.policyVersion != currentPolicyVersion_) {
            reason = "grant policy_version is not the current policy version";
            return false;
        }
        if (!ValidateAdminGrant(grant, reason)) {
            return false;
        }
        const auto sessionIt = sessions_.find(grant.sessionId);
        if (sessionIt == sessions_.end()) {
            reason = "grant session is not installed";
            return false;
        }
        if (sessionIt->second.subjectUid != grant.subjectUid) {
            reason = "grant session subject mismatch";
            return false;
        }
        if (grants_.find(grant.grantId) != grants_.end() ||
            revokedGrantIds_.find(grant.grantId) != revokedGrantIds_.end()) {
            reason = "grant_id already exists or was revoked";
            return false;
        }
        for (const auto& entry : grants_) {
            if (SameTarget(entry.second, grant)) {
                reason = "duplicate grant for the same exact action";
                return false;
            }
        }
        grants_.emplace(grant.grantId, GrantState{grant, 0});
        return true;
    }

    AdminPolicyDecision Evaluate(const AdminActionRequest& request) {
        if (frozen_) {
            return MakeDeny("admin.frozen", "admin plane policy is frozen", "");
        }
        std::string reason;
        if (!ValidateAdminRequest(request, reason)) {
            return MakeDeny("admin.request.invalid", reason, "");
        }
        if (currentPolicyGeneration_ == 0) {
            return MakeDeny("admin.policy.uninitialized", "policy version not initialized", "");
        }
        if (request.policyVersion != currentPolicyVersion_) {
            return MakeDeny("admin.policy.version_mismatch",
                "request policy_version is not the current policy version", "");
        }
        // D1076 / CR-049：这里只做只读的回拨校验；高水位的唯一推进点在下方「真正放行（消耗 grant）」的分支。
        // 旧实现对任何通过 ValidateAdminRequest 的请求都在此推进 lastSeenEpoch_，早于会话存在 / 主体匹配 /
        // 撤销 / 过期 / grant 匹配：一条 sessionId 未知、callerUid 不符、会话已撤销/已过期或无 grant 匹配的
        // 请求（本应只返回 DENY、不消耗任何 grant）就能把 lastSeenEpoch_ 推到请求自带的 nowEpoch（如 INT64_MAX）。
        // 此后所有按真实时钟发来的合法请求都被 admin.clock.rollback 拒绝，且策略没有降回水位的公开接口
        // （只有 Reset 清空整份策略）→ 单条未认证请求即可让管理员面永久 fail-closed。未放行的请求不得改变策略状态。
        if (request.nowEpoch < lastSeenEpoch_) {
            return MakeDeny("admin.clock.rollback", "trusted clock rollback detected", "");
        }
        if (revokedSessionIds_.find(request.sessionId) != revokedSessionIds_.end()) {
            return MakeDeny("admin.session.revoked", "session revoked", "");
        }
        const auto sessionIt = sessions_.find(request.sessionId);
        if (sessionIt == sessions_.end()) {
            return MakeDeny("admin.session.unknown", "session not installed", "");
        }
        const AdminSession& session = sessionIt->second;
        if (session.subjectUid != request.callerUid) {
            return MakeDeny("admin.session.subject_mismatch",
                "session subject does not match caller uid", "");
        }
        if (request.nowEpoch < session.issuedAtEpoch) {
            return MakeDeny("admin.session.not_yet_valid", "session not yet valid", "");
        }
        if (request.nowEpoch >= session.expiresAtEpoch) {
            return MakeDeny("admin.session.expired", "session expired", "");
        }
        for (auto& entry : grants_) {
            GrantState& state = entry.second;
            AdminGrant& grant = state.grant;
            if (!Matches(state, request)) {
                continue;
            }
            if (request.nowEpoch < grant.issuedAtEpoch) {
                return MakeDeny("admin.grant.not_yet_valid", "grant not yet valid", grant.grantId);
            }
            if (request.nowEpoch >= grant.expiresAtEpoch) {
                return MakeDeny("admin.grant.expired", "grant expired", grant.grantId);
            }
            if (state.usedCount >= grant.maxUses) {
                return MakeDeny("admin.grant.exhausted", "grant exhausted", grant.grantId);
            }
            // D1076 / CR-049：只有走到这里（会话已安装、主体匹配、会话在有效期内、grant 全部字段匹配且配额未用尽）
            // 的请求才是真正放行的请求——高水位只在这里推进；上面任何一条 DENY 返回都不改 lastSeenEpoch_。
            if (request.nowEpoch > lastSeenEpoch_) {
                lastSeenEpoch_ = request.nowEpoch;
            }
            ++state.usedCount;
            AdminPolicyDecision decision;
            decision.verdict = AdminVerdict::ALLOW;
            decision.policyId = "admin.allowlist." + grant.grantId;
            decision.reason = "exact allowlist grant matched";
            decision.grantId = grant.grantId;
            return decision;
        }
        return MakeDeny("admin.default_deny",
            "default deny: no matching grant (empty allowlist)", "");
    }

    void RevokeGrant(const std::string& grantId) {
        if (!IsSafeAdminToken(grantId)) {
            return;
        }
        grants_.erase(grantId);
        revokedGrantIds_.insert(grantId);
    }

    void RevokeSession(const std::string& sessionId) {
        if (!IsSafeAdminToken(sessionId)) {
            return;
        }
        sessions_.erase(sessionId);
        revokedSessionIds_.insert(sessionId);
        for (auto it = grants_.begin(); it != grants_.end();) {
            if (it->second.grant.sessionId == sessionId) {
                revokedGrantIds_.insert(it->first);
                it = grants_.erase(it);
            } else {
                ++it;
            }
        }
    }

    void Freeze() {
        frozen_ = true;
    }

    void Reset() {
        grants_.clear();
        revokedGrantIds_.clear();
        sessions_.clear();
        revokedSessionIds_.clear();
        currentPolicyVersion_.clear();
        currentPolicyGeneration_ = 0;
        lastSeenEpoch_ = 0;
        frozen_ = false;
    }

    size_t GrantCount() const {
        return grants_.size();
    }

    size_t SessionCount() const {
        return sessions_.size();
    }

    uint64_t PolicyGeneration() const {
        return currentPolicyGeneration_;
    }

private:
    struct GrantState {
        AdminGrant grant;
        uint32_t usedCount = 0;
    };

    static bool SameTarget(const GrantState& state, const AdminGrant& grant) {
        const AdminGrant& g = state.grant;
        return g.subjectUid == grant.subjectUid && g.sessionId == grant.sessionId &&
            g.action == grant.action && g.resource == grant.resource &&
            g.argsDigest == grant.argsDigest && g.policyVersion == grant.policyVersion;
    }

    static bool Matches(const GrantState& state, const AdminActionRequest& request) {
        const AdminGrant& g = state.grant;
        return g.subjectUid == request.callerUid && g.sessionId == request.sessionId &&
            g.action == request.action && g.resource == request.resource &&
            g.argsDigest == request.argsDigest && g.policyVersion == request.policyVersion;
    }

    static AdminPolicyDecision MakeDeny(const std::string& policyId, const std::string& reason,
        const std::string& grantId) {
        AdminPolicyDecision decision;
        decision.verdict = AdminVerdict::DENY;
        decision.policyId = policyId;
        decision.reason = reason;
        decision.grantId = grantId;
        return decision;
    }

    std::unordered_map<std::string, GrantState> grants_;
    std::unordered_set<std::string> revokedGrantIds_;
    std::unordered_map<std::string, AdminSession> sessions_;
    std::unordered_set<std::string> revokedSessionIds_;
    std::string currentPolicyVersion_;
    uint64_t currentPolicyGeneration_ = 0;
    int64_t lastSeenEpoch_ = 0;
    bool frozen_ = false;
};

}  // namespace Security
}  // namespace Shuyuan
}  // namespace OHOS

#endif  // SHUYUAN_ADMIN_PLANE_POLICY_H