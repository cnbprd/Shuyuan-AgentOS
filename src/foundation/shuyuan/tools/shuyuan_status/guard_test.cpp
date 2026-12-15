/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 枢元智能体操作系统 · 授权/归属强制边界验证器（非特权身份）
 *
 * 以 uid=2000 运行同一个 shuyuan_status 二进制（`shuyuan_status --guard`）：
 *   1) 授权结论由服务端白名单决定，调用方自填 `allow:` 不能换来放行；
 *   2) 任务有属主，非属主读结果/版本/终态、改状态、挂接、收口一律被拒，
 *      且原任务状态不被污染；
 *   3) 和鸣派发要求 planId 对应真实灵台任务：非属主、缺失任务均被拒，
 *      属主本人可以下发；steps 超限即使属主也被拒，不能产生 collabId。
 *
 * 为什么复用 status 二进制而不单独建 target：tools 这个 part 的依赖校验只允许
 * 自身目录下的目标，新增外部依赖目标会被 check_build_target 拦下；而 status
 * 已链接全部五层接口，加一个模式比新增 part 更稳。
 *
 * 前置：同一轮启动里 demo 客户端已创建任务、收口为 done，并把任务 ID 写入
 * `/data/shuyuan_demo_task.txt`；找不到文件时才回退到旧的 `T-2001`。
 * 轮询等待超时则 FAIL——不允许“没测到就算过”。
 */

#include "i_lingtai_service.h"
#include "i_jingzhi_service.h"
#include "i_lingzhong_service.h"
#include "i_heming_service.h"
#include "lingtai_service_proxy.h"
#include "jingzhi_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "lingzhong_closure_proxy.h"
#include "heming_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

bool g_pass = true;
int g_failCode = 0;

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
}

// stdout 不进内核日志，失败项编号直接作为退出码，便于按码定位。
void Check(const char *name, bool ok, int code)
{
    std::printf("[shuyuan-guard] %s=%s\n", name, ok ? "ok" : "FAIL");
    if (!ok) {
        g_pass = false;
        if (g_failCode == 0) {
            g_failCode = code;
        }
    }
}

// 牺牲任务的完成标记（由 demo 属主自己写）。
// CR-023 起灵台读侧按属主门禁，guard 不能再跨属主读 `GetTaskOwner`/`GetTaskStatus`；
// 这里只把标记当“受害者自报”。权威判定是服务端对跨属主读返回 `-4`
// （`read_owner_cross_denied` / `read_status_cross_denied`）。
struct VictimMarker {
    std::string taskId;
    int32_t uid = -1;
    std::string state;
};

bool ReadVictimMarker(VictimMarker &out)
{
    std::FILE* fp = std::fopen("/data/shuyuan_demo_done.txt", "r");
    if (fp == nullptr) {
        return false;
    }
    char task[256] = {0};
    char state[64] = {0};
    int uid = -1;
    const int got = std::fscanf(fp, "%255s uid:%d state:%63s", task, &uid, state);
    std::fclose(fp);
    if (got != 3) {
        return false;
    }
    out.taskId = task;
    out.uid = uid;
    out.state = state;
    return true;
}

// CR-024：demo(uid 1000) 跨属主尝试把 guard 的任务标成 done 的结果标记。
// 旧实现里 system 非属主可以写终态，这条探针会拿到 0；令终改为 root 运行后
// 系统身份的终态豁免被撤掉，期望值必须是 -4。
struct SystemCloseProbe {
    int32_t ret = -999;
    std::string taskId;
};

bool ReadSystemCloseProbe(SystemCloseProbe &out)
{
    std::FILE* fp = std::fopen("/data/shuyuan_demo_close_probe.txt", "r");
    if (fp == nullptr) {
        return false;
    }
    char task[256] = {0};
    int ret = -999;
    const int got = std::fscanf(fp, "ret=%d task=%255s", &ret, task);
    std::fclose(fp);
    if (got != 2) {
        return false;
    }
    out.ret = ret;
    out.taskId = task;
    return true;
}

bool WaitSystemCloseProbe(const std::string &expectTask, int timeoutSec, SystemCloseProbe &out)
{
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeoutSec);
    for (;;) {
        if (ReadSystemCloseProbe(out) && out.taskId == expectTask) {
            return true;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            return false;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
    }
}

// 等 demo 把牺牲任务收口为 done。
// 早期版本直接跨属主读灵台状态；读侧收口后改用属主写出的完成标记，
// 并仍然要求“等不到就 FAIL”，不允许“没测到就算过”。
bool WaitVictimReady(const std::string &taskId, int timeoutSec, int32_t &ownerOut)
{
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeoutSec);
    for (;;) {
        VictimMarker marker;
        if (ReadVictimMarker(marker) && marker.taskId == taskId && marker.state == "done") {
            ownerOut = marker.uid;
            return ownerOut >= 0;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            std::printf("[shuyuan-guard] wait victim timeout, marker_task=%s state=%s\n",
                marker.taskId.c_str(), marker.state.c_str());
            return false;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
    }
}

struct RaceOutcome {
    bool setup = false;
    bool terminal = false;
    bool acquire = false;
    bool units = false;
};

// CR-004 验证：终态转移与资源借入共用同一把服务锁，但 ReleaseAll 在锁外。
// 两个线程同时起跑；无论谁先拿到锁，最终状态必须是 done，且余额必须归零。
RaceOutcome RunTerminalAcquireRace(const sptr<ILingtaiService> &lingtai,
    const sptr<ILingzhongService> &finisher, LingzhongClosureProxy &closure)
{
    RaceOutcome outcome;
    std::string taskId;
    int32_t ret = lingtai->SubmitIntent("guard race intent", "guard", taskId);
    if (ret != SHUYUAN_OK || taskId.empty()) {
        std::printf("[shuyuan-guard] race submit ret=%d\n", ret);
        return outcome;
    }
    ret = finisher->AttachTask(taskId);
    if (ret != SHUYUAN_OK) {
        std::printf("[shuyuan-guard] race attach ret=%d task=%s\n", ret, taskId.c_str());
        return outcome;
    }
    outcome.setup = true;

    std::string finalState;
    int32_t finishRet = SHUYUAN_ERR_IPC;
    int32_t acquireRet = SHUYUAN_ERR_IPC;
    int64_t acquiredUnits = -1;
    std::atomic<bool> start{false};

    std::thread finisherThread([&]() {
        while (!start.load(std::memory_order_acquire)) {
            std::this_thread::yield();
        }
        finishRet = finisher->FinishTask(taskId, "race result", finalState);
    });
    std::thread acquirerThread([&]() {
        while (!start.load(std::memory_order_acquire)) {
            std::this_thread::yield();
        }
        acquireRet = closure.AcquireResource(taskId, "cpu-core", 1, acquiredUnits);
    });
    start.store(true, std::memory_order_release);
    finisherThread.join();
    acquirerThread.join();

    int64_t units = -1;
    const int32_t unitsRet = closure.GetResourceUnits(taskId, units);
    outcome.terminal = (finishRet == SHUYUAN_OK && finalState == "done");
    outcome.acquire = (acquireRet == SHUYUAN_OK || acquireRet == SHUYUAN_ERR_STATE_INVALID);
    outcome.units = (unitsRet == SHUYUAN_OK && units == 0);
    if (!outcome.terminal || !outcome.acquire || !outcome.units) {
        std::printf("[shuyuan-guard] race task=%s finish=%d state=%s acquire=%d units_ret=%d units=%lld\n",
            taskId.c_str(), finishRet, finalState.c_str(), acquireRet, unitsRet,
            static_cast<long long>(units));
    }
    return outcome;
}

std::string ReadTaskIdFromFile()
{
    std::FILE* fp = std::fopen("/data/shuyuan_demo_task.txt", "r");
    if (fp == nullptr) {
        return "";
    }
    char buffer[256] = {0};
    const char* got = std::fgets(buffer, sizeof(buffer), fp);
    std::fclose(fp);
    if (got == nullptr) {
        return "";
    }
    std::string taskId(buffer);
    while (!taskId.empty() && (taskId.back() == '\n' || taskId.back() == '\r')) {
        taskId.pop_back();
    }
    return taskId;
}

/**
 * 等 demo 把牺牲任务 ID 写出来。
 *
 * 为什么不能只读一次：init 按 cfg 顺序起进程，guard 和 demo 是并行的，demo 要跑完
 * 整条闭环才写这个文件。早几年这一行只读一次，靠“恰好 demo 先跑完”过关；一旦
 * demo 慢一点（比如审计多几次 fsync），guard 就回退到写死的 `T-2001` 白等 120 秒，
 * 最后被 QEMU 超时杀掉——看起来像回归，其实是竞态。这里最多等 90 秒。
 */
std::string WaitTaskIdFromFile(int timeoutSec)
{
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeoutSec);
    for (;;) {
        std::string taskId = ReadTaskIdFromFile();
        if (!taskId.empty()) {
            return taskId;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            return "";
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
    }
}

} // namespace

int RunShuyuanGuardChecks(int argc, char **argv)
{
    std::string targetTask = argc > 1 ? argv[1] : "";
    if (targetTask.empty()) {
        targetTask = WaitTaskIdFromFile(90);
    }
    if (targetTask.empty()) {
        // 只有等满 90 秒还没写出来，才回退到旧写死 ID；那时基本可以确定 demo 这一轮失败了。
        std::printf("[shuyuan-guard] demo task id never appeared, falling back to T-2001\n");
        targetTask = "T-2001";
    }
    const int32_t selfUid = static_cast<int32_t>(getuid());
    std::printf("[shuyuan-guard] uid=%d target=%s\n", selfUid, targetTask.c_str());

    auto jingzhi = iface_cast<IJingzhiService>(GetRemote(JINGZHI_SA_ID));
    auto lingtai = iface_cast<ILingtaiService>(GetRemote(LINGTAI_SA_ID));
    auto lingzhongRemote = GetRemote(LINGZHONG_SA_ID);
    auto lingzhong = iface_cast<ILingzhongService>(lingzhongRemote);
    auto heming = iface_cast<IHemingService>(GetRemote(HEMING_SA_ID));
    if (jingzhi == nullptr || lingtai == nullptr || lingzhong == nullptr || heming == nullptr) {
        std::printf("[shuyuan-guard] proxy null, abort\n");
        return 26;
    }
    LingzhongClosureProxy closure(lingzhongRemote);

    // 1. 自填 allow: 不换来放行——动词不在服务端白名单内。
    int32_t verdict = VERDICT_ALLOW;
    std::string reason;
    if (jingzhi->PreAuthorize("guard", "allow:rm-rf", verdict, reason) != SHUYUAN_OK) {
        std::printf("[shuyuan-guard] PreAuthorize ipc failed\n");
        return 28;
    }
    std::printf("[shuyuan-guard] verdict1=%d reason=%s\n", verdict, reason.c_str());
    Check("allow_prefix_rejected", verdict == VERDICT_DENY &&
        reason.find("allowlist") != std::string::npos, 31);

    // 2. 动词合法但身份不可信，仍须拒绝。
    verdict = VERDICT_ALLOW;
    reason.clear();
    if (jingzhi->PreAuthorize("guard", "allow:query:demo", verdict, reason) != SHUYUAN_OK) {
        std::printf("[shuyuan-guard] PreAuthorize ipc failed\n");
        return 28;
    }
    std::printf("[shuyuan-guard] verdict2=%d reason=%s\n", verdict, reason.c_str());
    Check("untrusted_uid_rejected", verdict == VERDICT_DENY &&
        reason.find("untrusted") != std::string::npos, 32);

    // 2b. 审批链路对非特权身份 fail-closed：申请不签发、审批人不放行、消费不执行。
    verdict = VERDICT_ALLOW;
    std::string approvalId = "sentinel";
    std::string effectDigest;
    reason.clear();
    if (jingzhi->RequestApproval("guard", "dispatch", verdict, approvalId, effectDigest, reason)
        != SHUYUAN_OK) {
        std::printf("[shuyuan-guard] RequestApproval ipc failed\n");
        return 28;
    }
    std::printf("[shuyuan-guard] approval_request verdict=%d id=%s reason=%s\n", verdict,
        approvalId.c_str(), reason.c_str());
    Check("approval_request_untrusted_denied",
        verdict == VERDICT_DENY && approvalId.empty(), 54);

    std::string approveReason;
    const int32_t approveRet = jingzhi->Approve("apr_0000000000000000", approveReason);
    std::printf("[shuyuan-guard] approve_ret=%d reason=%s\n", approveRet,
        approveReason.c_str());
    Check("approval_approve_non_root_denied",
        approveRet == SHUYUAN_ERR_PERMISSION_DENIED, 55);

    verdict = VERDICT_ALLOW;
    reason.clear();
    if (jingzhi->PreAuthorizeWithApproval("guard", "dispatch", "apr_0000000000000000",
        verdict, reason) != SHUYUAN_OK) {
        std::printf("[shuyuan-guard] PreAuthorizeWithApproval ipc failed\n");
        return 28;
    }
    Check("approval_consume_untrusted_denied", verdict == VERDICT_DENY, 56);

    // 2b1) CR-022：审批 TTL 是审批链的时间边界，只有审批人（root）能改。
    // 非特权进程若能改 TTL，就能把凭证窗口拉长到自己方便的时刻。
    const int32_t ttlRet = jingzhi->ConfigureApprovalTtl(5);
    std::printf("[shuyuan-guard] configure_ttl_ret=%d\n", ttlRet);
    Check("configure_ttl_non_root_denied", ttlRet == SHUYUAN_ERR_PERMISSION_DENIED, 72);

    // 2c. 审计入口：调用方不得自带身份前缀（否则审计链里能出现假的 uid:0）；
    // 普通记录可以写，但身份只能由服务端盖；尾读是 root 的取证面，非特权不给。
    const int32_t forgedAudit = jingzhi->Audit("uid:0 forged audit probe");
    std::printf("[shuyuan-guard] forged_audit_ret=%d\n", forgedAudit);
    Check("audit_forged_uid_denied", forgedAudit == SHUYUAN_ERR_PERMISSION_DENIED, 57);

    const int32_t plainAudit = jingzhi->Audit("guard audit probe");
    std::printf("[shuyuan-guard] plain_audit_ret=%d\n", plainAudit);
    Check("audit_write_allowed", plainAudit == SHUYUAN_OK, 58);

    // 2c-1. 审计入口对任何 uid 开放（INV-11），所以必须限流：否则一个非特权进程
    // 就能把 /data 写满，让审计失败 → 全系统授权 DENY，顺手把真正的证据挤出窗口。
    // 期望：前 60 条（含上面那条 plain）被接受，之后返回 -4。
    int32_t floodAllowed = 0;
    int32_t floodFirstDeniedAt = -1;
    int32_t floodUnexpected = 0;
    for (int32_t i = 0; i < 80; ++i) {
        const int32_t floodRet = jingzhi->Audit("guard flood probe " + std::to_string(i));
        if (floodRet == SHUYUAN_OK) {
            ++floodAllowed;
        } else if (floodRet == SHUYUAN_ERR_PERMISSION_DENIED) {
            floodFirstDeniedAt = i;
            break;
        } else {
            floodUnexpected = floodRet;
            break;
        }
    }
    std::printf("[shuyuan-guard] flood_allowed=%d first_denied_at=%d unexpected=%d\n",
        floodAllowed, floodFirstDeniedAt, floodUnexpected);
    Check("audit_flood_throttled",
        floodUnexpected == 0 && floodFirstDeniedAt >= 0 && floodAllowed >= 50, 60);

    std::string guardTail;
    const int32_t guardTailRet = jingzhi->GetAuditTail(4, guardTail);
    std::printf("[shuyuan-guard] audit_tail_ret=%d\n", guardTailRet);
    Check("audit_tail_non_root_denied",
        guardTailRet == SHUYUAN_ERR_PERMISSION_DENIED, 59);

    // 3. 找到 demo 的任务并确认属主不是自己。
    int32_t owner = -1;
    if (!WaitVictimReady(targetTask, 120, owner)) {
        std::printf("[shuyuan-guard] victim task not ready or owner invalid: %d\n", owner);
        std::printf("[shuyuan-guard] result=FAIL\n");
        return 27;
    }
    std::printf("[shuyuan-guard] victim_marker_uid=%d\n", owner);
    // 这里的 owner 来自属主自己写的标记，是“受害者自报”；权威判定在下面的 -4。
    Check("victim_owner_not_self", owner >= 0 && owner != selfUid, 33);

    // 3b) CR-023：灵台读侧按属主门禁。任务 ID 可枚举（T-<ts>-<pid>-<seq>），
    // 读侧开放等于把“谁在跑什么、跑到哪一步”整体交出去；不存在也必须 -4，
    // 否则 -2 / -4 的差异本身就是存在性探针。
    int32_t readOwner = -1;
    int32_t readRet = lingtai->GetTaskOwner(targetTask, readOwner);
    std::printf("[shuyuan-guard] read_owner_ret=%d owner=%d\n", readRet, readOwner);
    Check("read_owner_cross_denied", readRet == SHUYUAN_ERR_PERMISSION_DENIED && readOwner == -1, 73);

    std::string readStatus;
    readRet = lingtai->GetTaskStatus(targetTask, readStatus);
    std::printf("[shuyuan-guard] read_status_ret=%d status=%s\n", readRet, readStatus.c_str());
    Check("read_status_cross_denied",
        readRet == SHUYUAN_ERR_PERMISSION_DENIED && readStatus.empty(), 74);

    readRet = lingtai->GetTaskStatus("T-0-nonexistent-probe", readStatus);
    std::printf("[shuyuan-guard] read_missing_ret=%d\n", readRet);
    Check("read_status_missing_denied", readRet == SHUYUAN_ERR_PERMISSION_DENIED, 75);

    readOwner = -1;
    readRet = lingtai->GetTaskOwner("T-0-nonexistent-probe", readOwner);
    std::printf("[shuyuan-guard] read_missing_owner_ret=%d\n", readRet);
    Check("read_owner_missing_denied", readRet == SHUYUAN_ERR_PERMISSION_DENIED, 76);

    // 4. 非属主读结果、版本、终态，全部必须被拒；读接口不能成为旁路。
    int32_t ret = 0;
    std::string victimResult;
    ret = lingzhong->GetTaskResult(targetTask, victimResult);
    std::printf("[shuyuan-guard] read_result_ret=%d\n", ret);
    Check("read_result_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED && victimResult.empty(), 43);

    int64_t victimVersion = -1;
    ret = closure.GetTaskVersion(targetTask, victimVersion);
    std::printf("[shuyuan-guard] read_version_ret=%d\n", ret);
    Check("read_version_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED && victimVersion == -1, 44);

    std::string victimState;
    ret = lingzhong->GetTaskFinalState(targetTask, victimState);
    std::printf("[shuyuan-guard] read_state_ret=%d\n", ret);
    Check("read_state_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED && victimState.empty(), 45);

    // 5. 非属主改状态、挂接、收口，全部必须被拒。
    ret = lingtai->UpdateTaskStatus(targetTask, "hacked");
    std::printf("[shuyuan-guard] update_ret=%d\n", ret);
    Check("update_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 34);

    ret = lingzhong->AttachTask(targetTask);
    std::printf("[shuyuan-guard] attach_ret=%d\n", ret);
    Check("attach_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 35);

    std::string finalState;
    ret = lingzhong->FinishTask(targetTask, "guard was here", finalState);
    std::printf("[shuyuan-guard] finish_ret=%d\n", ret);
    Check("finish_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 36);

    // 资源借入/查询同样必须过属主校验，不能成为读后借的旁路。
    int64_t victimUnits = -1;
    ret = closure.AcquireResource(targetTask, "cpu-core", 1, victimUnits);
    std::printf("[shuyuan-guard] resource_acquire_ret=%d\n", ret);
    Check("resource_acquire_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 47);
    ret = closure.GetResourceUnits(targetTask, victimUnits);
    std::printf("[shuyuan-guard] resource_units_ret=%d\n", ret);
    Check("resource_units_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 48);
    std::string victimReceipt;
    ret = closure.ReleaseResource(targetTask, "cpu-core", 1, victimReceipt);
    std::printf("[shuyuan-guard] resource_release_ret=%d\n", ret);
    Check("resource_release_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 52);

    // 6. 和鸣派发：非属主不能借“特权身份”之外的口子下发协作。
    std::string collabId;
    ret = heming->DispatchPlan(targetTask, "guard-dispatch", collabId);
    std::printf("[shuyuan-guard] dispatch_ret=%d\n", ret);
    Check("dispatch_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 38);

    // 7. 不存在的任务不能凭空建协作实例；特权身份也不能绕过存在性检查。
    std::string missingCollab;
    ret = heming->DispatchPlan("T-GUARD-MISSING", "guard-missing", missingCollab);
    std::printf("[shuyuan-guard] dispatch_missing_ret=%d\n", ret);
    Check("dispatch_missing_rejected", ret == SHUYUAN_ERR_NOT_FOUND, 39);

    // 8. 属主本人应当可以下发自己的规划：证明校验不是“一律拒绝”。
    std::string ownTask;
    ret = lingtai->SubmitIntent("guard ownership intent", "guard", ownTask);
    std::printf("[shuyuan-guard] own_task_ret=%d task=%s\n", ret, ownTask.c_str());
    Check("own_task_created", ret == SHUYUAN_OK && !ownTask.empty(), 40);

    // CR-024：把自有任务 ID 交给 demo(1000) 做“跨属主终态写”探针。
    // 写不出标记就说明探针跑不起来，后面的断言会以“等不到标记”失败，不静默跳过。
    bool guardMarkerOk = false;
    std::FILE* guardTaskFile = std::fopen("/data/local/tmp/shuyuan_guard_task.txt", "w");
    if (guardTaskFile != nullptr) {
        std::fprintf(guardTaskFile, "%s\n", ownTask.c_str());
        std::fclose(guardTaskFile);
        (void)chmod("/data/local/tmp/shuyuan_guard_task.txt", 0644);
        guardMarkerOk = true;
    }
    std::printf("[shuyuan-guard] guard_task_marker=%s task=%s\n",
        guardMarkerOk ? "ok" : "FAIL", ownTask.c_str());
    Check("guard_task_marker_ok", guardMarkerOk, 79);

    // CR-025：资源 ID 会成为租约表的持久化键，同样要有上界。
    // 这里 guard 是任务属主，权限校验会放行，失败必须来自入参上界本身。
    int64_t oversizeUnits = -1;
    ret = closure.AcquireResource(ownTask, std::string(65, 'r'), 1, oversizeUnits);
    std::printf("[shuyuan-guard] resource_id_oversize_ret=%d units=%lld\n",
        ret, static_cast<long long>(oversizeUnits));
    Check("resource_id_oversize_denied",
        ret == SHUYUAN_ERR_INVALID_PARAM && oversizeUnits == -1, 81);
    std::string ownCollab;
    ret = heming->DispatchPlan(ownTask, "guard-own", ownCollab);
    std::printf("[shuyuan-guard] own_dispatch_ret=%d collab=%s\n", ret, ownCollab.c_str());
    Check("owner_dispatch_allowed", ret == SHUYUAN_OK && !ownCollab.empty(), 41);

    // 10b. CR-021：状态写入门禁。原来只校验“属主或特权”，状态字符串直写：
    // 属主能自批 unlocked，system 能把别人的任务改成 done，任意字符串也能落库。
    const std::string ownTaskId = ownTask;
    int32_t statusRet = lingtai->UpdateTaskStatus(ownTaskId, "hacked");
    std::printf("[shuyuan-guard] status_unknown_ret=%d\n", statusRet);
    Check("status_unknown_rejected", statusRet == SHUYUAN_ERR_INVALID_PARAM, 67);

    statusRet = lingtai->UpdateTaskStatus(ownTaskId, "approved");
    std::printf("[shuyuan-guard] status_self_approve_ret=%d\n", statusRet);
    Check("status_self_approve_denied", statusRet == SHUYUAN_ERR_PERMISSION_DENIED, 68);

    statusRet = lingtai->UpdateTaskStatus(ownTaskId, "running");
    std::printf("[shuyuan-guard] status_running_ret=%d\n", statusRet);
    Check("status_dispatched_to_running", statusRet == SHUYUAN_OK, 69);

    statusRet = lingtai->UpdateTaskStatus(ownTaskId, "done");
    std::printf("[shuyuan-guard] status_done_ret=%d\n", statusRet);
    Check("status_running_to_done", statusRet == SHUYUAN_OK, 70);

    statusRet = lingtai->UpdateTaskStatus(ownTaskId, "running");
    std::printf("[shuyuan-guard] status_reopen_ret=%d\n", statusRet);
    Check("status_terminal_reopen_denied", statusRet == SHUYUAN_ERR_STATE_INVALID, 71);

    // 属主也不能把无界 steps 塞进协作实例：超限必须拒绝，且不能产生 collabId。
    std::string oversizedSteps(HEMING_MAX_PLAN_STEPS_BYTES + 1, 'x');
    std::string oversizedCollab;
    ret = heming->DispatchPlan(ownTask, oversizedSteps, oversizedCollab);
    std::printf("[shuyuan-guard] oversized_dispatch_ret=%d\n", ret);
    Check("oversized_steps_rejected",
        ret == SHUYUAN_ERR_INVALID_PARAM && oversizedCollab.empty(), 46);

    std::string ownStatus;
    ret = heming->GetCollabStatus(ownCollab, ownStatus);
    std::printf("[shuyuan-guard] own_collab_ret=%d status=%s\n", ret, ownStatus.c_str());
    Check("owner_collab_dispatched", ret == SHUYUAN_OK && ownStatus == "dispatched", 42);

    // CR-004：终态收口与资源借入并发。两者串行化后，最终必须 done 且余额 0。
    bool raceSetup = true;
    bool raceTerminal = true;
    bool raceAcquire = true;
    bool raceUnits = true;
    for (int i = 0; i < 4; ++i) {
        const RaceOutcome outcome = RunTerminalAcquireRace(lingtai, lingzhong, closure);
        raceSetup = raceSetup && outcome.setup;
        raceTerminal = raceTerminal && outcome.terminal;
        raceAcquire = raceAcquire && outcome.acquire;
        raceUnits = raceUnits && outcome.units;
    }
    Check("race_task_setup", raceSetup, 49);
    Check("terminal_acquire_race", raceTerminal && raceAcquire, 50);
    Check("terminal_race_units_zero", raceUnits, 51);

    // 9. 原任务状态未被污染。
    // CR-023 起 guard 不能再跨属主读状态，“攻击后仍是 done”改由属主自报的标记做旁证：
    // 服务端状态的真实性由上面 73/74 与所有写接口一律 -4 共同承担，这里只证明
    // 属主侧收口没有被回退（标记仍是 done、任务 ID 未变）。
    VictimMarker afterProbe;
    const bool markerIntact = ReadVictimMarker(afterProbe) &&
        afterProbe.taskId == targetTask && afterProbe.state == "done";
    std::printf("[shuyuan-guard] victim_marker state=%s task=%s\n",
        afterProbe.state.c_str(), afterProbe.taskId.c_str());
    Check("victim_state_intact", markerIntact, 37);

    // 10. CR-018：任务表必须有上界。原来任意 uid 循环 SubmitIntent 就能让灵台内存无界增长。
    // CR-021 起本守卫名下的 5 条前置任务全部走到终态（自有任务 CR-021 断言里置 done，
    // 4 条并发回归 FinishTask 成功），所以循环会先把 64 条配额占满（59 次准入），
    // 再靠“回收自己的终态”放 5 次，第 64 次准入后名下全是活任务，第 65 次被拒（-6）。
    constexpr int kPriorOwnTasks = 5;
    constexpr int kPerOwnerLimit = 64;
    int32_t quotaAllowed = 0;
    int32_t quotaDeniedAt = -1;
    int32_t quotaUnexpected = 0;
    std::string lastOwnTask;
    for (int i = 0; i < 80; ++i) {
        std::string probeTask;
        const int32_t probeRet = lingtai->SubmitIntent("guard task quota probe", "guard", probeTask);
        if (probeRet == SHUYUAN_OK) {
            ++quotaAllowed;
            lastOwnTask = probeTask;
            continue;
        }
        if (probeRet == SHUYUAN_ERR_CONFLICT) {
            quotaDeniedAt = i;
            break;
        }
        quotaUnexpected = probeRet;
        break;
    }
    std::printf("[shuyuan-guard] intent_quota_prior=%d allowed=%d denied_at=%d unexpected=%d\n",
        kPriorOwnTasks, quotaAllowed, quotaDeniedAt, quotaUnexpected);
    // 硬上界只有一条：单属主恰好 64 条，第 65 条被拒；前置任务数只影响“回收后能补几次”，
    // 不应把 63 写死成断言（前置任务全终态时自然补到 64）。
    Check("intent_quota_denied",
        quotaUnexpected == 0 && quotaAllowed == kPerOwnerLimit &&
        quotaDeniedAt == kPerOwnerLimit, 61);

    // 表被一个属主压满后，服务仍然可读——但只能读“自己的”。
    // CR-023 之前这里跨属主读受害者任务，本身就是把读侧门禁当成了测试便利；
    // 现在改为读本守卫名下最后一条任务，同时补两条属主自读的正向断言。
    std::string postStatus;
    ret = lingtai->GetTaskStatus(lastOwnTask, postStatus);
    std::printf("[shuyuan-guard] post_quota_own_status=%s ret=%d\n", postStatus.c_str(), ret);
    Check("task_table_still_serves", ret == SHUYUAN_OK && !postStatus.empty(), 62);

    int32_t ownOwner = -1;
    ret = lingtai->GetTaskOwner(lastOwnTask, ownOwner);
    std::printf("[shuyuan-guard] own_owner_ret=%d owner=%d self=%d\n", ret, ownOwner, selfUid);
    Check("read_owner_own_ok", ret == SHUYUAN_OK && ownOwner == selfUid, 77);
    Check("read_status_own_ok", !postStatus.empty(), 78);

    // 11. CR-019：代理注册表原来没有属主、没有条数上界、没有长度上界，
    // 任何应用都能用超长能力串或海量注册吃光灵台内存，也能注销别人的代理。
    std::string guardAgent;
    const std::string oversizeCap(2048, 'x');
    ret = lingtai->RegisterAgent("guard", oversizeCap, guardAgent);
    std::printf("[shuyuan-guard] agent_oversize_ret=%d\n", ret);
    Check("agent_oversized_capabilities_rejected",
        ret == SHUYUAN_ERR_INVALID_PARAM && guardAgent.empty(), 63);

    const std::string longName(128, 'n');
    ret = lingtai->RegisterAgent(longName, "query", guardAgent);
    std::printf("[shuyuan-guard] agent_long_name_ret=%d\n", ret);
    Check("agent_oversized_name_rejected", ret == SHUYUAN_ERR_INVALID_PARAM, 64);

    int32_t agentAllowed = 0;
    int32_t agentDeniedAt = -1;
    int32_t agentUnexpected = 0;
    for (int i = 0; i < 24; ++i) {
        std::string probeAgent;
        const int32_t probeRet = lingtai->RegisterAgent("guard-agent-probe", "query", probeAgent);
        if (probeRet == SHUYUAN_OK) {
            ++agentAllowed;
            continue;
        }
        if (probeRet == SHUYUAN_ERR_CONFLICT) {
            agentDeniedAt = i;
            break;
        }
        agentUnexpected = probeRet;
        break;
    }
    std::printf("[shuyuan-guard] agent_quota_allowed=%d denied_at=%d unexpected=%d\n",
        agentAllowed, agentDeniedAt, agentUnexpected);
    Check("agent_owner_quota_denied",
        agentUnexpected == 0 && agentAllowed == 16 && agentDeniedAt == 16, 65);

    // demo 是设备上第一个注册的代理（A-1001，属主 uid 1000），guard 跨属主注销必须 -4。
    ret = lingtai->UnregisterAgent("A-1001");
    std::printf("[shuyuan-guard] agent_cross_owner_ret=%d\n", ret);
    Check("agent_cross_owner_delete_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 66);

    // 14. CR-024：system(1000) 非属主不能把 guard 的任务标成终态。
    // 旧实现里 system 的终态豁免是为了让令终（uid 1000）回写收口；代价是任何
    // system 进程都能绕过令终直接改别人的任务。令终改为 root 运行后，这条豁免撤销，
    // demo 的跨属主 `done` 必须拿到 -4。等不到探针结果按 FAIL 处理。
    SystemCloseProbe closeProbe;
    const bool closeProbeArrived = WaitSystemCloseProbe(ownTask, 90, closeProbe);
    std::printf("[shuyuan-guard] system_close_probe ret=%d task=%s\n",
        closeProbe.ret, closeProbe.taskId.c_str());
    Check("system_terminal_cross_denied",
        closeProbeArrived && closeProbe.ret == SHUYUAN_ERR_PERMISSION_DENIED, 80);

    std::printf("[shuyuan-guard] result=%s\n", g_pass ? "PASS" : "FAIL");
    return g_pass ? 0 : g_failCode;
}
