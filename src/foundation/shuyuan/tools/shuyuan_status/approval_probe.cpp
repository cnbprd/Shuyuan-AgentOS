/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 敬止审批工具的 root 专用入口（`shuyuan_status --approval-probe` / `--approve`）。
 *
 * 这是 CR-005 接线方案的第一步：先把“审批人”做成可执行、可验收的角色，
 * 再谈把拦截点接进灵台/和鸣/令终。本工具不改变任何服务的执行路径。
 *
 * `--approval-probe` 验证：
 *   1. 9905 审批 IPC 在真实设备上可往返；
 *   2. root 能确认一张由同 UID 申请的凭证；
 *   3. 未确认不放行、确认后放行、重复消费被拒。
 *
 * 边界：root 自请自批，不是“跨 UID 审批”。跨 UID 正向链路
 * （uid 2000/1000 申请、root 审批）还需要申请方与审批方的协调机制。
 */

#include "i_jingzhi_service.h"
#include "jingzhi_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
// D1070 / CR-043：日志路径在 2000 可写的 /data/local/tmp，按句柄写（O_NOFOLLOW）。
#include "shuyuan_safe_file.h"

#include <cerrno>
#include <chrono>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <unistd.h>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

constexpr const char *APPROVER_LOG = "/data/local/tmp/shuyuan_approver.log";
constexpr int kConnectTimeoutSeconds = 60;

FILE *g_approverLog = nullptr;
int g_approverFailed = 0;

void ApproverLog(const char *fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    std::vfprintf(g_approverLog != nullptr ? g_approverLog : stdout, fmt, args);
    va_end(args);
    std::fprintf(g_approverLog != nullptr ? g_approverLog : stdout, "\n");
    if (g_approverLog != nullptr) {
        std::fflush(g_approverLog);
    }
}

void ApproverCheck(const char *name, bool ok, int code)
{
    ApproverLog("[shuyuan-approver] %s=%s", name, ok ? "ok" : "FAIL");
    if (!ok) {
        ++g_approverFailed;
        if (code != 0) {
            std::exit(code);
        }
    }
}

sptr<IJingzhiService> WaitJingzhi()
{
    for (int i = 0; i < kConnectTimeoutSeconds; ++i) {
        auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
        if (samgr != nullptr) {
            auto remote = samgr->GetSystemAbility(JINGZHI_SA_ID);
            if (remote != nullptr) {
                auto proxy = iface_cast<IJingzhiService>(remote);
                if (proxy != nullptr) {
                    return proxy;
                }
            }
        }
        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
    return nullptr;
}

int RunProbe(sptr<IJingzhiService> &jingzhi)
{
    int32_t verdict = VERDICT_ALLOW;
    std::string approvalId;
    std::string digest;
    std::string reason;
    if (jingzhi->RequestApproval("approver", "dispatch", verdict, approvalId, digest, reason)
        != SHUYUAN_OK) {
        ApproverLog("[shuyuan-approver] RequestApproval ipc failed");
        return 61;
    }
    ApproverLog("[shuyuan-approver] request verdict=%d id=%s digest_len=%zu reason=%s", verdict,
        approvalId.c_str(), digest.size(), reason.c_str());
    ApproverCheck("request_pending", verdict == VERDICT_PENDING && !approvalId.empty() &&
        digest.size() == 64, 61);

    // 未确认前消费：必须仍是 PENDING。
    verdict = VERDICT_ALLOW;
    reason.clear();
    if (jingzhi->PreAuthorizeWithApproval("approver", "dispatch", approvalId, verdict, reason)
        != SHUYUAN_OK) {
        return 62;
    }
    ApproverLog("[shuyuan-approver] pre-consume verdict=%d reason=%s", verdict, reason.c_str());
    ApproverCheck("unconfirmed_still_pending", verdict == VERDICT_PENDING, 62);

    // root 确认。
    reason.clear();
    int32_t ret = jingzhi->Approve(approvalId, reason);
    ApproverLog("[shuyuan-approver] approve ret=%d reason=%s", ret, reason.c_str());
    ApproverCheck("approve_ok", ret == SHUYUAN_OK, 63);

    // 确认后消费：必须 ALLOW。
    verdict = VERDICT_DENY;
    reason.clear();
    if (jingzhi->PreAuthorizeWithApproval("approver", "dispatch", approvalId, verdict, reason)
        != SHUYUAN_OK) {
        return 64;
    }
    ApproverLog("[shuyuan-approver] consume verdict=%d reason=%s", verdict, reason.c_str());
    ApproverCheck("consume_allow", verdict == VERDICT_ALLOW, 64);

    // 重复消费：必须拒绝（一次性）。
    verdict = VERDICT_ALLOW;
    reason.clear();
    if (jingzhi->PreAuthorizeWithApproval("approver", "dispatch", approvalId, verdict, reason)
        != SHUYUAN_OK) {
        return 65;
    }
    ApproverLog("[shuyuan-approver] replay verdict=%d reason=%s", verdict, reason.c_str());
    ApproverCheck("replay_denied", verdict == VERDICT_DENY, 65);

    ApproverLog("[shuyuan-approver] result=%s", g_approverFailed == 0 ? "PASS" : "FAIL");
    return g_approverFailed == 0 ? 0 : 66;
}

} // namespace

/**
 * `--approval-probe`：complete 自检。
 * `--approve <id>`：确认一张已存在的凭证。
 */
int RunShuyuanApprovalCli(int argc, char **argv)
{
    std::string logPath = APPROVER_LOG;
    std::string approveId;
    bool probe = false;
    // 注意：调用方传进来的是 argv+1，`--approval-probe` 位于 argv[0]，
    // 所以这里必须从 0 开始扫；按 guard 的从 1 开始会把模式标志漏掉。
    for (int i = 0; i < argc; ++i) {
        if (std::strcmp(argv[i], "--approval-probe") == 0) {
            probe = true;
        } else if (std::strcmp(argv[i], "--approve") == 0 && i + 1 < argc) {
            approveId = argv[++i];
        } else if (std::strcmp(argv[i], "--log") == 0 && i + 1 < argc) {
            logPath = argv[++i];
        }
    }

    // D1070 / CR-043：delay 脚本以 root 传 --log /data/local/tmp/shuyuan_approver.log，
    // 该目录属主 2000 可写；改用 O_NOFOLLOW + 属主/普通文件复核的句柄追加，
    // 别人预置的符号链接让本次打开失败（rc=67），root 不会跟着写进别处。
    g_approverLog = OpenOwnedRegularFile(logPath, false);
    if (g_approverLog == nullptr) {
        std::fprintf(stderr, "[shuyuan-approver] cannot open log %s errno=%d\n", logPath.c_str(),
            errno);
        return 67;
    }
    ApproverLog("[shuyuan-approver] uid=%d gid=%d", static_cast<int>(getuid()),
        static_cast<int>(getgid()));

    auto jingzhi = WaitJingzhi();
    if (jingzhi == nullptr) {
        ApproverLog("[shuyuan-approver] jingzhi 9905 not reachable");
        // D1070：rc 行原来由 delay 脚本 `echo ... >>` 写（root 重定向跟随符号链接），
        // 现在由工具写进同一把 O_NOFOLLOW 句柄。
        ApproverLog("[shuyuan-approver] approver_rc=%d", 60);
        std::fclose(g_approverLog);
        return 60;
    }

    int rc = 0;
    if (!approveId.empty()) {
        std::string reason;
        int32_t ret = jingzhi->Approve(approveId, reason);
        ApproverLog("[shuyuan-approver] approve id=%s ret=%d reason=%s", approveId.c_str(), ret,
            reason.c_str());
        rc = ret == SHUYUAN_OK ? 0 : 68;
    } else if (probe) {
        rc = RunProbe(jingzhi);
    } else {
        std::fprintf(stderr, "usage: shuyuan_status --approval-probe [--log path] | --approve <id>\n");
        rc = 69;
    }

    ApproverLog("[shuyuan-approver] approver_rc=%d", rc);
    std::fclose(g_approverLog);
    return rc;
}
