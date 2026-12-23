/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_PEP_CONTRACT_H
#define SHUYUAN_PEP_CONTRACT_H

#include <cctype>
#include <cstdint>
#include <string>
#include <unordered_set>

namespace OHOS {
namespace Shuyuan {
namespace Security {

/**
 * 策略强制点（PEP）最小契约与主机测试桩。
 *
 * 本文件对应 docs/POLICY_ENFORCEMENT_CONTRACT.md，只用于主机侧契约测试：
 * - 不访问真实内核、LSM、SELinux、broker、审批窗口或设备；
 * - 不实现密码学签名与真实安全时间源，TrustedContextProvider 由测试替身模拟；
 * - 不替代生产 PEP；真实系统必须由独立域的 broker/LSM/seccomp 提供这些字段与强制放行。
 *
 * 目的：把契约中的 P1–P16 负向语义变成可编译、可回归的测试桩，防止后续接线时把
 * sessionId/origin/nowEpoch/policyVersion/physicalConfirmed 又当调用方自报字段信任。
 */

enum class PepActionClass {
    ADMIN = 0,
    APP = 1,
    POWER = 2,
    PERIPHERAL = 3,
    SKILL = 4,
    POLICY_AUDIT = 5,
};

enum class PdpVerdict {
    ALLOW = 0,
    DENY = 1,
    NEEDS_APPROVAL = 2,
};

enum class PepVerdict {
    ALLOW = 0,
    DENY = 1,
    NEEDS_APPROVAL = 2,
};

struct PepDecision {
    PepVerdict verdict = PepVerdict::DENY;
    std::string policyId;
    std::string reason;
};

inline PepDecision MakePepDecision(PepVerdict verdict, const std::string& policyId,
    const std::string& reason) {
    PepDecision decision;
    decision.verdict = verdict;
    decision.policyId = policyId;
    decision.reason = reason;
    return decision;
}

/** 由内核/broker 侧取得，不能由请求体自报。 */
struct PeerCredential {
    int32_t uid = -1;
    int32_t pid = -1;
    std::string selinuxDomain;
    std::string bootId;
};

/** 可信上下文提供者的最小输出；测试替身与未来 broker 接口共同遵守该结构。 */
struct TrustedContext {
    int32_t subjectUid = -1;
    int32_t subjectPid = -1;
    std::string selinuxDomain;
    std::string sessionId;
    int64_t issuedAtEpoch = 0;
    int64_t expiresAtEpoch = 0;
    std::string requesterOrigin;
    std::string approverOrigin;
    std::string witnessOrigin;
    int64_t nowEpoch = 0;
    std::string policyVersion;
    uint64_t policyGeneration = 0;
    std::string bootId;
    bool sessionRevoked = false;
    std::string policyCoreDomain;
};

/** 只读策略存储与策略核域的最小状态。 */
struct PolicyStoreState {
    bool signatureValid = false;
    bool readOnlyMounted = false;
    std::string version;
    uint64_t generation = 0;
    std::string policyCoreDomain;
    std::string callerDomain;
};

/** 测试替身接口；生产实现必须由内核/broker 提供，失败时返回错误而不是默认值。 */
class TrustedContextProvider {
public:
    virtual ~TrustedContextProvider() = default;
    virtual bool Acquire(const PeerCredential& peer, TrustedContext& out,
        PolicyStoreState& store, std::string& error) = 0;
};

/** 物理确认凭据：真实形态必须由受信任窗口/ broker 签发，这里仅定义结构与校验字段。 */
struct PhysicalConfirmationCredential {
    bool present = false;
    bool trustedWindow = false;
    bool overlayCovered = false;
    bool syntheticInput = false;
    bool voiceApproval = false;
    std::string effectKey;
    std::string nonce;
    std::string windowId;
    std::string inputDeviceId;
    int64_t timestamp = 0;
};

/** 审批凭据：精确绑定 effectKey，一次性消费；过期/重放/错配全部拒绝。 */
struct ApprovalCredential {
    bool present = false;
    bool trustedIssuer = false;
    std::string approvalId;
    std::string effectKey;
    int64_t expiresAtEpoch = 0;
    uint32_t maxUses = 1;
    uint32_t usedCount = 0;
};

struct PepRequest {
    PepActionClass actionClass = PepActionClass::ADMIN;
    PdpVerdict pdpVerdict = PdpVerdict::DENY;
    std::string action;
    std::string resource;
    std::string argsDigest;
    std::string provenance;
    bool breakGlass = false;
    bool controlledAdminChannel = false;  // 仅测试桩字段；生产不得由请求方自报

    // 以下 *declared* 字段是调用方自报声明，PEP 只用于和 TrustedContext 比对。
    int32_t declaredUid = -1;
    int32_t declaredPid = -1;
    std::string declaredDomain;
    std::string declaredSessionId;
    std::string declaredPolicyVersion;
    uint64_t declaredPolicyGeneration = 0;
    int64_t declaredNowEpoch = 0;
    std::string declaredRequesterOrigin;
    std::string declaredApproverOrigin;
    std::string declaredWitnessOrigin;

    PhysicalConfirmationCredential physical;
    ApprovalCredential approval;
};

inline bool IsForbiddenPepAction(const std::string& action) {
    return action == "shell.exec" || action == "shell.run" || action == "process.exec" ||
        action == "process.spawn" || action == "policy.write" || action == "policy.update" ||
        action == "audit.delete" || action == "audit.truncate" || action == "setenforce.set" ||
        action == "device.raw" || action == "fs.system.write" || action == "fs.vendor.write" ||
        action == "fs.boot.write";
}

inline bool IsPolicyControlAction(const std::string& action) {
    return action == "policy.reset" || action == "policy.set_version" || action == "policy.freeze";
}

inline bool IsPepPowerAction(const std::string& action) {
    const size_t dot = action.find('.');
    const std::string root = dot == std::string::npos ? action : action.substr(0, dot);
    const std::string verb = dot == std::string::npos ? "" : action.substr(dot + 1);
    if (root != "power" && root != "system") {
        return false;
    }
    return verb == "shutdown" || verb == "reboot" || verb == "sleep" ||
        verb == "suspend" || verb == "hibernate" || verb == "poweroff";
}

/** 策略核心与审批凭据共享的精确效果键；生产实现应据此计算 SHA-256 摘要。 */
inline std::string PepEffectKey(const PepRequest& request) {
    return request.action + "|" + request.resource + "|" + request.argsDigest + "|" +
        request.provenance;
}

inline bool ValidatePhysicalConfirmation(const PhysicalConfirmationCredential& physical,
    const std::string& effectKey, int64_t nowEpoch) {
    if (!physical.present || !physical.trustedWindow || physical.overlayCovered ||
        physical.syntheticInput || physical.voiceApproval) {
        return false;
    }
    if (physical.effectKey != effectKey || physical.nonce.empty() || physical.windowId.empty() ||
        physical.inputDeviceId.empty()) {
        return false;
    }
    if (physical.timestamp <= 0 || physical.timestamp > nowEpoch ||
        nowEpoch - physical.timestamp > 30) {
        return false;
    }
    return true;
}

class PepContractEvaluator {
public:
    explicit PepContractEvaluator(TrustedContextProvider* provider) : provider_(provider) {}

    PepDecision Evaluate(const PeerCredential& peer, const PepRequest& request) {
        if (provider_ == nullptr) {
            return MakePepDecision(PepVerdict::DENY, "pep.provider.unavailable",
                "trusted context provider is unavailable");
        }
        if (peer.uid < 0 || peer.pid <= 0 || peer.selinuxDomain.empty() || peer.bootId.empty()) {
            return MakePepDecision(PepVerdict::DENY, "pep.peer.invalid",
                "peer credential is incomplete");
        }

        TrustedContext ctx;
        PolicyStoreState store;
        std::string providerError;
        if (!provider_->Acquire(peer, ctx, store, providerError)) {
            return MakePepDecision(PepVerdict::DENY, "pep.provider.unavailable",
                providerError.empty() ? "trusted context provider failed" : providerError);
        }

        const PepDecision storeDecision = ValidateStore(peer, ctx, store);
        if (storeDecision.verdict == PepVerdict::DENY) {
            return storeDecision;
        }

        if (IsForbiddenPepAction(request.action)) {
            return MakePepDecision(PepVerdict::DENY, "pep.action.forbidden",
                "forbidden action is never allowlisted or approvable");
        }
        if (IsPolicyControlAction(request.action)) {
            if (!request.controlledAdminChannel || !request.breakGlass ||
                ctx.witnessOrigin.empty()) {
                return MakePepDecision(PepVerdict::DENY, "pep.admin_channel.denied",
                    "policy control operation requires controlled admin channel and witness");
            }
        }

        const PepDecision contextDecision = ValidateContext(peer, ctx, request);
        if (contextDecision.verdict == PepVerdict::DENY) {
            return contextDecision;
        }
        if (ctx.nowEpoch < lastSeenEpoch_) {
            return MakePepDecision(PepVerdict::DENY, "pep.clock.rollback",
                "trusted monotonic time moved backwards");
        }
        if (ctx.nowEpoch > lastSeenEpoch_) {
            lastSeenEpoch_ = ctx.nowEpoch;
        }

        const PepDecision originDecision = ValidateOrigins(ctx, request.breakGlass);
        if (originDecision.verdict == PepVerdict::DENY) {
            return originDecision;
        }

        if (request.actionClass == PepActionClass::POWER) {
            if (!IsPepPowerAction(request.action)) {
                return MakePepDecision(PepVerdict::DENY, "pep.power.invalid_action",
                    "invalid power action");
            }
            if (ctx.requesterOrigin != "system:shutdown_center") {
                return MakePepDecision(PepVerdict::DENY, "pep.power.caller_untrusted",
                    "power action may only be requested by system:shutdown_center");
            }
            if (!ValidatePhysicalConfirmation(request.physical, PepEffectKey(request),
                    ctx.nowEpoch)) {
                return MakePepDecision(PepVerdict::DENY, "pep.physical.invalid",
                    "physical confirmation credential is missing, forged or not bound to effect");
            }
        }

        if (request.pdpVerdict == PdpVerdict::DENY) {
            return MakePepDecision(PepVerdict::DENY, "pep.pdp.deny",
                "policy decision point denied the action");
        }
        if (request.pdpVerdict == PdpVerdict::NEEDS_APPROVAL) {
            return ConsumeApproval(request, ctx.nowEpoch);
        }
        return MakePepDecision(PepVerdict::ALLOW, "pep.allow", "context and policy checks passed");
    }

    uint64_t MinPolicyGeneration() const {
        return minPolicyGeneration_;
    }

    int64_t LastSeenEpoch() const {
        return lastSeenEpoch_;
    }

private:
    PepDecision ValidateStore(const PeerCredential& peer, const TrustedContext& ctx,
        const PolicyStoreState& store) {
        if (!store.signatureValid || !store.readOnlyMounted) {
            return MakePepDecision(PepVerdict::DENY, "pep.store.untrusted",
                "policy store must be signed and read-only mounted");
        }
        if (store.generation == 0 || store.generation < minPolicyGeneration_) {
            return MakePepDecision(PepVerdict::DENY, "pep.policy.rollback",
                "policy generation missing or lower than previous generation");
        }
        if (store.version.empty() || store.version != ctx.policyVersion ||
            store.generation != ctx.policyGeneration) {
            return MakePepDecision(PepVerdict::DENY, "pep.policy.version_mismatch",
                "trusted context and policy store version/generation disagree");
        }
        if (store.policyCoreDomain.empty() || store.callerDomain.empty() ||
            store.policyCoreDomain == store.callerDomain ||
            store.policyCoreDomain == peer.selinuxDomain) {
            return MakePepDecision(PepVerdict::DENY, "pep.policy.same_domain",
                "policy core must run outside the caller security domain");
        }
        if (store.generation > minPolicyGeneration_) {
            minPolicyGeneration_ = store.generation;
        }
        return MakePepDecision(PepVerdict::ALLOW, "pep.store.ok", "policy store accepted");
    }

    static bool DeclaredMatches(const PepRequest& request, const TrustedContext& ctx,
        std::string& reason) {
        if (request.declaredUid >= 0 && request.declaredUid != ctx.subjectUid) {
            reason = "declared uid differs from trusted context";
            return false;
        }
        if (request.declaredPid >= 0 && request.declaredPid != ctx.subjectPid) {
            reason = "declared pid differs from trusted context";
            return false;
        }
        if (!request.declaredDomain.empty() && request.declaredDomain != ctx.selinuxDomain) {
            reason = "declared selinux domain differs from trusted context";
            return false;
        }
        if (!request.declaredSessionId.empty() && request.declaredSessionId != ctx.sessionId) {
            reason = "declared session differs from trusted session";
            return false;
        }
        if (!request.declaredPolicyVersion.empty() &&
            request.declaredPolicyVersion != ctx.policyVersion) {
            reason = "declared policy version differs from trusted policy";
            return false;
        }
        if (request.declaredPolicyGeneration != 0 &&
            request.declaredPolicyGeneration != ctx.policyGeneration) {
            reason = "declared policy generation differs from trusted policy";
            return false;
        }
        if (request.declaredNowEpoch != 0 && request.declaredNowEpoch != ctx.nowEpoch) {
            reason = "declared time differs from trusted monotonic time";
            return false;
        }
        if (!request.declaredRequesterOrigin.empty() &&
            request.declaredRequesterOrigin != ctx.requesterOrigin) {
            reason = "declared requester origin differs from trusted origin";
            return false;
        }
        if (!request.declaredApproverOrigin.empty() &&
            request.declaredApproverOrigin != ctx.approverOrigin) {
            reason = "declared approver origin differs from trusted origin";
            return false;
        }
        if (!request.declaredWitnessOrigin.empty() &&
            request.declaredWitnessOrigin != ctx.witnessOrigin) {
            reason = "declared witness origin differs from trusted origin";
            return false;
        }
        return true;
    }

    static PepDecision ValidateContext(const PeerCredential& peer, const TrustedContext& ctx,
        const PepRequest& request) {
        if (ctx.subjectUid != peer.uid || ctx.subjectPid != peer.pid ||
            ctx.selinuxDomain != peer.selinuxDomain || ctx.bootId != peer.bootId) {
            return MakePepDecision(PepVerdict::DENY, "pep.context.peer_mismatch",
                "trusted context does not bind the peer uid/pid/domain/boot_id");
        }
        if (ctx.sessionId.empty() || ctx.sessionRevoked) {
            return MakePepDecision(PepVerdict::DENY, "pep.session.revoked_or_missing",
                "session missing or revoked");
        }
        if (ctx.issuedAtEpoch <= 0 || ctx.expiresAtEpoch <= ctx.issuedAtEpoch ||
            ctx.expiresAtEpoch - ctx.issuedAtEpoch > 900) {
            return MakePepDecision(PepVerdict::DENY, "pep.session.invalid_window",
                "session validity window is invalid");
        }
        if (ctx.nowEpoch < ctx.issuedAtEpoch) {
            return MakePepDecision(PepVerdict::DENY, "pep.session.not_yet_valid",
                "session not yet valid");
        }
        if (ctx.nowEpoch >= ctx.expiresAtEpoch) {
            return MakePepDecision(PepVerdict::DENY, "pep.session.expired", "session expired");
        }
        std::string mismatch;
        if (!DeclaredMatches(request, ctx, mismatch)) {
            return MakePepDecision(PepVerdict::DENY, "pep.context.self_reported_mismatch",
                mismatch);
        }
        return MakePepDecision(PepVerdict::ALLOW, "pep.context.ok", "trusted context accepted");
    }

    static PepDecision ValidateOrigins(const TrustedContext& ctx, bool breakGlass) {
        if (ctx.requesterOrigin.empty() || ctx.approverOrigin.empty() ||
            ctx.requesterOrigin == ctx.approverOrigin) {
            return MakePepDecision(PepVerdict::DENY, "pep.origin.not_independent",
                "requester and approver origins must be non-empty and distinct");
        }
        if (breakGlass) {
            if (ctx.witnessOrigin.empty() || ctx.witnessOrigin == ctx.requesterOrigin ||
                ctx.witnessOrigin == ctx.approverOrigin) {
                return MakePepDecision(PepVerdict::DENY, "pep.origin.witness_not_independent",
                    "breakGlass witness origin must be distinct from requester and approver");
            }
        }
        return MakePepDecision(PepVerdict::ALLOW, "pep.origin.ok", "origins independent");
    }

    PepDecision ConsumeApproval(const PepRequest& request, int64_t nowEpoch) {
        const ApprovalCredential& approval = request.approval;
        if (!approval.present) {
            return MakePepDecision(PepVerdict::NEEDS_APPROVAL, "pep.approval.required",
                "policy requires approval before execution");
        }
        if (approval.approvalId.empty() || approval.effectKey != PepEffectKey(request)) {
            return MakePepDecision(PepVerdict::DENY, "pep.approval.effect_mismatch",
                "approval id missing or effect binding mismatch");
        }
        if (!approval.trustedIssuer) {
            return MakePepDecision(PepVerdict::DENY, "pep.approval.untrusted",
                "approval was not issued by the trusted approval channel");
        }
        if (approval.expiresAtEpoch <= nowEpoch || approval.usedCount >= approval.maxUses) {
            return MakePepDecision(PepVerdict::DENY, "pep.approval.expired_or_exhausted",
                "approval expired or exhausted");
        }
        if (consumedApprovals_.find(approval.approvalId) != consumedApprovals_.end()) {
            return MakePepDecision(PepVerdict::DENY, "pep.approval.replay",
                "approval already consumed");
        }
        consumedApprovals_.insert(approval.approvalId);
        return MakePepDecision(PepVerdict::ALLOW, "pep.approval.consumed",
            "approval consumed once for exact effect");
    }

    TrustedContextProvider* provider_ = nullptr;
    uint64_t minPolicyGeneration_ = 0;
    int64_t lastSeenEpoch_ = 0;
    std::unordered_set<std::string> consumedApprovals_;
};

}  // namespace Security
}  // namespace Shuyuan
}  // namespace OHOS

#endif  // SHUYUAN_PEP_CONTRACT_H