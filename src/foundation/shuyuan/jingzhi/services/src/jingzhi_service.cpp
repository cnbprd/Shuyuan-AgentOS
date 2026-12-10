/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "jingzhi_service.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"
#include <algorithm>
#include <cctype>
#include <cstdint>
#include <set>

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001801, "ShuyuanJingzhi"};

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
}

REGISTER_SYSTEM_ABILITY_BY_ID(JingzhiService, JINGZHI_SA_ID, true);

JingzhiService::JingzhiService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

void JingzhiService::OnStart()
{
    HiLog::Info(LABEL, "JingzhiService::OnStart enter.");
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
    securityBridge_.Reset();
}

int32_t JingzhiService::PreAuthorize(const std::string& subject, const std::string& action,
    int32_t& verdict, std::string& reason)
{
    if (action.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }

    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t callerPid = IPCSkeleton::GetCallingPid();
    const std::string normalized = NormalizeAction(action);

    // 服务端动作白名单：只有这些动词可能被放行。调用方写的 `allow:` 只是“请求”，
    // 不是判决——动词不在表内，无论前缀写什么一律拒绝。
    static const std::set<std::string> kAllowedVerbs = {
        "query", "summary", "dispatch", "finish", "audit",
    };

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
        if (kAllowedVerbs.count(verb) == 0) {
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

int32_t JingzhiService::Audit(const std::string& record)
{
    if (record.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    if (!securityBridge_.Audit(record)) {
        HiLog::Error(LABEL, "Audit record rejected by security bridge.");
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    return SHUYUAN_OK;
}

int32_t JingzhiService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    ready = ready_;
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
