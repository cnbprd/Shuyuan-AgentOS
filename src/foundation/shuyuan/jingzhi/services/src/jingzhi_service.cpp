/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "jingzhi_service.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "lingtai_service_proxy.h"
#include <sys/stat.h>
#include <algorithm>
#include <cctype>
#include <cstdint>
#include <set>
#include <string>
#include <vector>

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001801, "ShuyuanJingzhi"};

// 审计落盘位置。目录由 OnStart 创建；文件 0600，只追加。
constexpr const char *AUDIT_LOG_DIR = "/data/shuyuan/jingzhi";
constexpr const char *AUDIT_LOG_PATH = "/data/shuyuan/jingzhi/audit.log";

// 把治理状态回写到灵台。PENDING 锁依赖这一步：申请进入审批时必须落
// pending_approval，审批消费后才落 approved；和鸣在派发前会查这个状态。
bool UpdateLingtaiTaskStatus(const std::string& taskId, const std::string& status)
{
    if (taskId.empty() || status.empty()) {
        return false;
    }
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        HiLog::Warn(LABEL, "Task status update failed: samgr unavailable.");
        return false;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        HiLog::Warn(LABEL, "Task status update failed: lingtai SA not reachable.");
        return false;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        HiLog::Warn(LABEL, "Task status update failed: lingtai proxy cast failed.");
        return false;
    }
    const int32_t ret = proxy->UpdateTaskStatus(taskId, status);
    if (ret != SHUYUAN_OK) {
        HiLog::Warn(LABEL, "Task status update task=%{public}s status=%{public}s ret=%{public}d.",
            taskId.c_str(), status.c_str(), ret);
        return false;
    }
    return true;
}

std::string NormalizeAction(const std::string& action)
{
    size_t begin = 0;
    size_t end = action.size();
    while (begin < end && std::isspace(static_cast<unsigned char>(action[begin])) != 0) {
        ++begin;
    }
    while (end > begin && std::isspace(static_cast<unsigned char>(action[end - 1])) != 0) {
        --end;
    }
    std::string normalized = action.substr(begin, end - begin);
    std::transform(normalized.begin(), normalized.end(), normalized.begin(),
        [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return normalized;
}

// 服务端动作白名单：只有这些动词可能被放行。调用方写的 `allow:` 只是“请求”，
// 不是判决——动词不在表内，无论前缀写什么一律拒绝。
const std::set<std::string>& LegacyAllowedVerbs()
{
    static const std::set<std::string> kAllowedVerbs = {
        "query", "summary", "dispatch", "finish", "audit",
        // CR-010：任务写动作的其他动词。白名单只决定“能否进入策略评估”，
        // 这些动词在 PolicyEngine 里一律 NEEDS_APPROVAL，不会自动放行。
        "attach", "deadline", "transition", "resource",
    };
    return kAllowedVerbs;
}
}

REGISTER_SYSTEM_ABILITY_BY_ID(JingzhiService, JINGZHI_SA_ID, true);

JingzhiService::JingzhiService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

void JingzhiService::OnStart()
{
    HiLog::Info(LABEL, "JingzhiService::OnStart enter.");
    // 结构化授权必须校验任务属主。灵台此时可能尚未就绪，查询失败会在
    // AuthorizeToolCall 内按 fail-closed 处理，不阻塞敬止自身注册。
    securityBridge_.SetTaskOwnerLookup([this](const std::string& taskId, int32_t& ownerUid) {
        return LookupTaskOwner(taskId, ownerUid);
    });

    // 审计落盘：先建目录，再打开并回放既有链。文件存在但校验失败 = 篡改/损坏，
    // 此时 ConfigureAuditLog 把桥标记为 faulty，此后一切授权 DENY（审计不可信就不放行）。
    ::mkdir(AUDIT_LOG_DIR, 0700);
    std::string auditReason;
    if (!securityBridge_.ConfigureAuditLog(AUDIT_LOG_PATH, auditReason)) {
        HiLog::Error(LABEL, "audit log unavailable: %{public}s", auditReason.c_str());
    } else {
        HiLog::Info(LABEL, "audit log ready: %{public}s", auditReason.c_str());
    }

    bool ret = Publish(this);
    if (!ret) {
        HiLog::Error(LABEL, "JingzhiService Publish to samgr failed.");
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = true;
    }
    HiLog::Info(LABEL, "JingzhiService published as SA %{public}d.", JINGZHI_SA_ID);
}

void JingzhiService::OnStop()
{
    HiLog::Info(LABEL, "JingzhiService::OnStop enter.");
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = false;
    }
    securityBridge_.SetTaskOwnerLookup(nullptr);
    securityBridge_.Reset();
}

int32_t JingzhiService::PreAuthorize(const std::string& subject, const std::string& action,
    int32_t& verdict, std::string& reason)
{
    if (action.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    // 旧接口字段上界必须在 NormalizeAction 与 HiLog 之前检查：否则超长 subject/action
    // 仍会被整段复制、写进日志，随后才在桥里被拒，形成无界内存/日志放大。
    if (subject.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes ||
        action.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacyActionBytes) {
        verdict = VERDICT_DENY;
        reason = "legacy subject/action exceeds limit";
        return SHUYUAN_ERR_INVALID_PARAM;
    }

    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    const std::string normalized = NormalizeAction(action);

    // 服务端动作白名单：只有这些动词可能被放行。调用方写的 `allow:` 只是“请求”，
    // 不是判决——动词不在表内，无论前缀写什么一律拒绝。
    if (subject.empty()) {
        verdict = VERDICT_DENY;
        reason = "empty subject";
    } else if (normalized.rfind("deny:", 0) == 0) {
        verdict = VERDICT_DENY;
        reason = "explicit deny rule";
    } else if (normalized.rfind("pending:", 0) == 0) {
        verdict = VERDICT_PENDING;
        reason = "requires approval";
    } else {
        std::string verb = normalized;
        if (verb.rfind("allow:", 0) == 0) {
            verb = verb.substr(6);
        }
        const size_t sep = verb.find(':');
        if (sep != std::string::npos) {
            verb = verb.substr(0, sep);
        }
        if (LegacyAllowedVerbs().count(verb) == 0) {
            verdict = VERDICT_DENY;
            reason = "verb not in server allowlist: " + verb;
        } else if (!IsPrivilegedUid(callerUid)) {
            // 动词合法，但调用方不是特权身份。阶段一用 UID 作粗边界，
            // 后续接入权限子系统后换成调用链 token 校验。
            verdict = VERDICT_DENY;
            reason = "untrusted caller uid=" + std::to_string(callerUid);
        } else {
            // 放行路径交给 P0 安全核心：旧动作先映射为结构化请求，
            // 由 PolicyEngine 给出裁决并写入审计哈希链。
            Security::Verdict securityVerdict = Security::Verdict::DENY;
            std::string securityReason;
            if (!securityBridge_.PreAuthorize(subject, normalized, callerUid,
                securityVerdict, securityReason)) {
                verdict = VERDICT_DENY;
                reason = securityReason;
            } else if (securityVerdict == Security::Verdict::ALLOW) {
                verdict = VERDICT_ALLOW;
                reason = securityReason;
            } else if (securityVerdict == Security::Verdict::NEEDS_APPROVAL) {
                verdict = VERDICT_PENDING;
                reason = securityReason;
            } else {
                verdict = VERDICT_DENY;
                reason = securityReason;
            }
        }
    }

    HiLog::Info(LABEL, "PreAuthorize subject=%{public}s action=%{public}s verdict=%{public}d "
        "caller uid=%{public}d pid=%{public}d.",
        subject.c_str(), normalized.c_str(), verdict, callerUid, callerPid);
    return SHUYUAN_OK;
}

bool JingzhiService::GateLegacyCaller(const std::string& normalized, int32_t callerUid,
    int32_t& verdict, std::string& reason)
{
    std::string verb = normalized;
    if (verb.rfind("allow:", 0) == 0) {
        verb = verb.substr(6);
    }
    const size_t sep = verb.find(':');
    if (sep != std::string::npos) {
        verb = verb.substr(0, sep);
    }
    if (LegacyAllowedVerbs().count(verb) == 0) {
        verdict = VERDICT_DENY;
        reason = "verb not in server allowlist: " + verb;
        return false;
    }
    if (!IsPrivilegedUid(callerUid)) {
        // 阶段一粗边界：非特权身份连审批申请都不受理，避免用申请接口探测策略。
        verdict = VERDICT_DENY;
        reason = "untrusted caller uid=" + std::to_string(callerUid);
        return false;
    }
    return true;
}

bool JingzhiService::LookupTaskOwner(const std::string& taskId, int32_t& ownerUid)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        HiLog::Warn(LABEL, "Task owner lookup failed: samgr unavailable.");
        return false;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        HiLog::Warn(LABEL, "Task owner lookup failed: lingtai SA not reachable.");
        return false;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        HiLog::Warn(LABEL, "Task owner lookup failed: lingtai proxy cast failed.");
        return false;
    }
    const int32_t ret = proxy->GetTaskOwner(taskId, ownerUid);
    if (ret != SHUYUAN_OK) {
        HiLog::Warn(LABEL, "Task owner lookup task=%{public}s ret=%{public}d.",
            taskId.c_str(), ret);
        return false;
    }
    return true;
}

int32_t JingzhiService::RequestApproval(const std::string& subject, const std::string& action,
    int32_t& verdict, std::string& approvalId, std::string& effectDigest, std::string& reason)
{
    approvalId.clear();
    effectDigest.clear();
    verdict = VERDICT_DENY;
    if (action.empty()) {
        reason = "empty action";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (subject.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes ||
        action.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacyActionBytes) {
        reason = "legacy subject/action exceeds limit";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (subject.empty()) {
        reason = "empty subject";
        return SHUYUAN_OK;
    }

    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    const std::string normalized = NormalizeAction(action);
    if (!GateLegacyCaller(normalized, callerUid, verdict, reason)) {
        HiLog::Warn(LABEL, "RequestApproval denied action=%{public}s caller uid=%{public}d "
            "pid=%{public}d reason=%{public}s.", normalized.c_str(), callerUid, callerPid,
            reason.c_str());
        return SHUYUAN_OK;
    }

    Security::Verdict securityVerdict = Security::Verdict::DENY;
    std::string securityReason;
    if (!securityBridge_.RequestApproval(subject, normalized, callerUid, securityVerdict,
        approvalId, effectDigest, securityReason)) {
        verdict = VERDICT_DENY;
        reason = securityReason;
    } else if (securityVerdict == Security::Verdict::ALLOW) {
        verdict = VERDICT_ALLOW;
        reason = securityReason;
    } else if (securityVerdict == Security::Verdict::NEEDS_APPROVAL) {
        verdict = VERDICT_PENDING;
        reason = securityReason;
    } else {
        verdict = VERDICT_DENY;
        reason = securityReason;
    }

    HiLog::Info(LABEL, "RequestApproval subject=%{public}s action=%{public}s verdict=%{public}d "
        "approvalId=%{public}s caller uid=%{public}d pid=%{public}d.",
        subject.c_str(), normalized.c_str(), verdict, approvalId.c_str(), callerUid, callerPid);
    return SHUYUAN_OK;
}

int32_t JingzhiService::Approve(const std::string& approvalId, std::string& reason)
{
    if (approvalId.empty()) {
        reason = "empty approval id";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (approvalId.size() > Security::LegacyPreAuthorizeBridge::kMaxApprovalIdBytes) {
        reason = "approval id exceeds limit";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    // 审批人边界：只接受 root（uid 0）。system（1000）可以请求审批，
    // 但不能自我审批，否则审批就退化成“自己批自己”。
    if (callerUid != SHUYUAN_UID_ROOT) {
        reason = "approver uid not allowed: " + std::to_string(callerUid);
        HiLog::Warn(LABEL, "Approve rejected approvalId=%{public}s caller uid=%{public}d "
            "pid=%{public}d.", approvalId.c_str(), callerUid, callerPid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }

    std::string bridgeReason;
    const auto outcome = securityBridge_.Approve(approvalId, callerUid, bridgeReason);
    reason = bridgeReason;
    int32_t ret = SHUYUAN_OK;
    switch (outcome) {
        case Security::LegacyPreAuthorizeBridge::ApprovalOutcome::OK:
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalOutcome::INVALID_PARAM:
            ret = SHUYUAN_ERR_INVALID_PARAM;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalOutcome::NOT_FOUND:
            ret = SHUYUAN_ERR_NOT_FOUND;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalOutcome::EXPIRED:
            ret = SHUYUAN_ERR_TIMEOUT;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalOutcome::ALREADY_APPROVED:
            ret = SHUYUAN_ERR_STATE_INVALID;
            break;
        default:
            ret = SHUYUAN_ERR_STATE_INVALID;
            break;
    }
    HiLog::Info(LABEL, "Approve approvalId=%{public}s outcome=%{public}d caller uid=%{public}d "
        "pid=%{public}d.", approvalId.c_str(), static_cast<int32_t>(outcome), callerUid, callerPid);
    return ret;
}

int32_t JingzhiService::PreAuthorizeWithApproval(const std::string& subject,
    const std::string& action, const std::string& approvalId, int32_t& verdict,
    std::string& reason)
{
    verdict = VERDICT_DENY;
    if (action.empty()) {
        reason = "empty action";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (subject.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacySubjectBytes ||
        action.size() > Security::LegacyPreAuthorizeBridge::kMaxLegacyActionBytes) {
        reason = "legacy subject/action exceeds limit";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (approvalId.size() > Security::LegacyPreAuthorizeBridge::kMaxApprovalIdBytes) {
        reason = "approval id exceeds limit";
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (subject.empty()) {
        reason = "empty subject";
        return SHUYUAN_OK;
    }

    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    const std::string normalized = NormalizeAction(action);
    if (!GateLegacyCaller(normalized, callerUid, verdict, reason)) {
        HiLog::Warn(LABEL, "PreAuthorizeWithApproval denied action=%{public}s "
            "caller uid=%{public}d pid=%{public}d reason=%{public}s.", normalized.c_str(),
            callerUid, callerPid, reason.c_str());
        return SHUYUAN_OK;
    }

    Security::Verdict securityVerdict = Security::Verdict::DENY;
    std::string securityReason;
    if (!securityBridge_.PreAuthorizeWithApproval(subject, normalized, approvalId, callerUid,
        securityVerdict, securityReason)) {
        verdict = VERDICT_DENY;
        reason = securityReason;
    } else if (securityVerdict == Security::Verdict::ALLOW) {
        verdict = VERDICT_ALLOW;
        reason = securityReason;
    } else if (securityVerdict == Security::Verdict::NEEDS_APPROVAL) {
        verdict = VERDICT_PENDING;
        reason = securityReason;
    } else {
        verdict = VERDICT_DENY;
        reason = securityReason;
    }

    HiLog::Info(LABEL, "PreAuthorizeWithApproval subject=%{public}s action=%{public}s "
        "verdict=%{public}d approvalId=%{public}s caller uid=%{public}d pid=%{public}d.",
        subject.c_str(), normalized.c_str(), verdict, approvalId.c_str(), callerUid, callerPid);
    return SHUYUAN_OK;
}

int32_t JingzhiService::AuthorizeToolCall(const std::string& subject, const std::string& taskId,
    const std::string& action, const std::string& resource, const std::string& argsDigest,
    int32_t dataLabel, const std::string& approvalId, int32_t& verdict,
    std::string& issuedApprovalId, std::string& effectDigest, std::string& reason)
{
    verdict = VERDICT_DENY;
    issuedApprovalId.clear();
    effectDigest.clear();

    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    if (!IsPrivilegedUid(callerUid)) {
        reason = "untrusted caller uid=" + std::to_string(callerUid);
        // 不把调用方可控的 subject 写进 HiLog：非特权进程可用超长字符串制造日志放大。
        HiLog::Warn(LABEL, "AuthorizeToolCall rejected caller uid=%{public}d pid=%{public}d.",
            callerUid, callerPid);
        return SHUYUAN_OK;
    }

    Security::Verdict securityVerdict = Security::Verdict::DENY;
    std::string securityReason;
    if (!securityBridge_.AuthorizeToolCall(subject, taskId, action, resource, argsDigest,
        dataLabel, callerUid, approvalId, securityVerdict, issuedApprovalId, effectDigest,
        securityReason)) {
        reason = securityReason.empty() ? "invalid structured tool call" : securityReason;
        return SHUYUAN_ERR_INVALID_PARAM;
    }

    if (securityVerdict == Security::Verdict::ALLOW) {
        verdict = VERDICT_ALLOW;
    } else if (securityVerdict == Security::Verdict::NEEDS_APPROVAL) {
        verdict = VERDICT_PENDING;
    } else {
        verdict = VERDICT_DENY;
    }
    reason = securityReason;

    // PENDING 锁：PENDING 落 pending_approval；只有“持凭证消费后的 ALLOW”落 approved。
    // 公开 file.read 的 ALLOW 不携带凭证，不得清掉别的待批申请留下的锁。
    // 状态回写失败时 fail-closed，不返回可执行的 ALLOW/PENDING。
    const bool needsLock = verdict == VERDICT_PENDING ||
        (verdict == VERDICT_ALLOW && !approvalId.empty());
    if (needsLock) {
        const std::string taskStatus = verdict == VERDICT_PENDING ? "pending_approval" : "approved";
        if (!UpdateLingtaiTaskStatus(taskId, taskStatus)) {
            verdict = VERDICT_DENY;
            issuedApprovalId.clear();
            effectDigest.clear();
            reason = "task status lock update failed";
            HiLog::Error(LABEL, "AuthorizeToolCall failed to lock task=%{public}s status=%{public}s.",
                taskId.c_str(), taskStatus.c_str());
            return SHUYUAN_ERR_IPC;
        }
    }

    HiLog::Info(LABEL, "AuthorizeToolCall subject=%{public}s task=%{public}s action=%{public}s "
        "label=%{public}d verdict=%{public}d approvalId=%{public}s caller uid=%{public}d "
        "pid=%{public}d.", subject.c_str(), taskId.c_str(), action.c_str(), dataLabel, verdict,
        approvalId.c_str(), callerUid, callerPid);
    return SHUYUAN_OK;
}

int32_t JingzhiService::Audit(const std::string& record)
{
    if (record.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    // 审计入口允许任何 uid 调用（未来 app 级 Agent 要自己留痕），但身份必须由
    // 服务端按内核 UID 盖章，不能由调用方自报。否则任意进程都能往哈希链里写
    // "uid:0 ..." 冒充 root，审计就退化成“谁都能写的记事本”。
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    if (record.rfind("uid:", 0) == 0) {
        HiLog::Warn(LABEL, "Audit rejected: caller-supplied identity prefix uid=%{public}d "
            "pid=%{public}d.", callerUid, callerPid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    const std::string stamped = "uid:" + std::to_string(callerUid) + " pid:" +
        std::to_string(callerPid) + " " + record;
    // 超长记录以前是静默截断：两条只有截断点之后不同的记录会变成同一条，
    // 攻击者可以把真正的载荷藏在 1024 字节之后（CR-017）。现在直接拒绝。
    constexpr size_t kMaxAuditRecordSize = 1024;
    if (stamped.size() > kMaxAuditRecordSize) {
        HiLog::Warn(LABEL, "Audit rejected oversized record: uid=%{public}d pid=%{public}d "
            "size=%{public}zu.", callerUid, callerPid, stamped.size());
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    bool throttled = false;
    if (!securityBridge_.Audit(stamped, &throttled)) {
        if (throttled) {
            // 审计入口对任何 uid 开放，所以必须限流；被限流按“拒绝”返回，不按“参数错误”，
            // 否则调用方会以为是自己参数写错而重试，反而放大洪水。
            HiLog::Warn(LABEL, "Audit throttled: uid=%{public}d pid=%{public}d exceeds rate limit.",
                callerUid, callerPid);
            return SHUYUAN_ERR_PERMISSION_DENIED;
        }
        HiLog::Error(LABEL, "Audit record rejected by security bridge.");
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    return SHUYUAN_OK;
}

int32_t JingzhiService::GetAuditTail(int32_t limit, std::string& lines)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (callerUid != SHUYUAN_UID_ROOT) {
        // 取证面只给 root：system 能写审计，但不该能整段读走别人的行为记录。
        HiLog::Warn(LABEL, "GetAuditTail denied caller uid=%{public}d.", callerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    if (limit <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    constexpr size_t kMaxTail = 64;
    const size_t capped = static_cast<size_t>(limit) > kMaxTail ? kMaxTail :
        static_cast<size_t>(limit);
    const std::vector<std::string> tail = securityBridge_.AuditTail(capped);
    lines.clear();
    for (size_t i = 0; i < tail.size(); ++i) {
        if (i != 0) {
            lines += "\n";
        }
        lines += tail[i];
    }
    return SHUYUAN_OK;
}

int32_t JingzhiService::ConfigureApprovalTtl(int32_t seconds)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (callerUid != SHUYUAN_UID_ROOT) {
        // TTL 是审批链的时间边界，只能由审批人（root）设置。
        // system 能申请审批，若能改 TTL 就能把凭证窗口拉长到自己方便的时刻。
        HiLog::Warn(LABEL, "ConfigureApprovalTtl denied caller uid=%{public}d.", callerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    if (seconds < 1 || seconds > 86400) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    securityBridge_.ConfigureApprovalTtl(seconds);
    HiLog::Info(LABEL, "ConfigureApprovalTtl seconds=%{public}d caller=root.", seconds);
    return SHUYUAN_OK;
}

int32_t JingzhiService::GetApprovalInfo(const std::string& approvalId, int32_t& state,
    int32_t& requesterUid, int32_t& dataLabel, std::string& subject, std::string& action,
    std::string& taskId, std::string& resource, std::string& argsDigest, std::string& reason)
{
    // 审批快照只给审批人（root）：申请方（system）若能读，就能拿它当“审批人看过什么”
    // 的探测口；其他 UID 更不该看到别人的申请事实（CR-043）。
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    if (callerUid != SHUYUAN_UID_ROOT) {
        reason = "approver uid not allowed: " + std::to_string(callerUid);
        HiLog::Warn(LABEL, "GetApprovalInfo rejected caller uid=%{public}d pid=%{public}d.",
            callerUid, callerPid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    Security::LegacyPreAuthorizeBridge::ApprovalSnapshot snapshot;
    std::string bridgeReason;
    if (!securityBridge_.DescribeApproval(approvalId, snapshot, bridgeReason)) {
        reason = bridgeReason;
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    switch (snapshot.state) {
        case Security::LegacyPreAuthorizeBridge::ApprovalState::PENDING:
            state = APPROVAL_INFO_PENDING;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalState::CONFIRMED:
            state = APPROVAL_INFO_CONFIRMED;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalState::EXPIRED:
            state = APPROVAL_INFO_EXPIRED;
            break;
        case Security::LegacyPreAuthorizeBridge::ApprovalState::NOT_FOUND:
        default:
            state = APPROVAL_INFO_NOT_FOUND;
            break;
    }
    requesterUid = snapshot.requesterUid;
    dataLabel = snapshot.dataLabel;
    subject = snapshot.subject;
    action = snapshot.action;
    taskId = snapshot.taskId;
    resource = snapshot.resource;
    argsDigest = snapshot.argsDigest;
    reason = bridgeReason;
    HiLog::Info(LABEL, "GetApprovalInfo approvalId=%{public}s state=%{public}d caller=root "
        "pid=%{public}d.", approvalId.c_str(), state, callerPid);
    return SHUYUAN_OK;
}

int32_t JingzhiService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    // 审计落盘失败时 PreAuthorize 全量 fail-closed，服务不能再说自己 ready；
    // 否则 shuyuan_status 会给出虚假的 5/5。
    ready = ready_ && !securityBridge_.AuditFaulty();
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
