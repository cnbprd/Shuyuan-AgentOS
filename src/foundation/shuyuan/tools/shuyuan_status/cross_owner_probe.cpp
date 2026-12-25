/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 跨 UID 探针集合（`shuyuan_status` 的 `--create-root-task` / `--cross-owner-probe`
 * / V2 审批三段式 / `--structured-approver-request|approve|consume`）。
 *
 * 背景：`IsPrivilegedUid` 让 root/system 直接跳过属主校验，等于“特权身份可代任何人
 * 派发/收口且不留审批”。2026-12-13 在和鸣 `DispatchPlan` 与令终 `FinishTask` 上
 * 先 fail-closed：特权身份跨属主一律返回 `SHUYUAN_ERR_PERMISSION_DENIED`；
 * CR-005 V2 / CR-010 再补“持凭证才可跨属主”的放行通道。
 *
 * 验证方式（不同 UID 分别跑）：
 *   1. root 跑 `--create-root-task`：建任务 T1/T3/T4，留给 system 越权与持凭证；
 *   2. system 跑 `--cross-owner-probe`：对 root 任务派发/收口/结构化授权均须 `-4`；
 *   3. V2 三段式：system 申请 → root 审批 → system 持凭证消费；
 *   4. structured approver：system 建自己的任务、申请私有 file.read → root 独立批准
 *      → root 不能替 system 消费 → system 消费并读取，重放必须 DENY。
 *
 * 边界：这些探针证明执行层与单级审批人分离；审批人仍只有 root 一个 UID，
 * 多级审批、双人规则、审批 UI/持久化未实现。
 */

#include "i_lingtai_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
#include "i_jingzhi_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里。
#include "lingtai_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "lingzhong_closure_proxy.h"
#include "jingzhi_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "shuyuan_common.h"
#include "shuyuan_security.h"
// D1070 / CR-043：root 审批前核对申请事实的纯函数 + 按句柄（O_NOFOLLOW）读写。
#include "approver_gate.h"
#include "shuyuan_safe_file.h"

#include <fcntl.h>
#include <sys/stat.h>

#include <cerrno>
#include <chrono>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

constexpr const char *CROSS_OWNER_LOG = "/data/local/tmp/shuyuan_cross_owner.log";
constexpr const char *ROOT_TASK_FILE = "/data/local/tmp/shuyuan_root_task.txt";
// /data 根属主是 system(1000)：申请单由 system 写、root 读；放行标记反过来。
constexpr const char *APPROVAL_IDS_FILE = "/data/shuyuan_approval_ids.txt";
constexpr const char *APPROVAL_OK_FILE = "/data/shuyuan_approval_ok.txt";
// system 申请 / root 审批 / system 消费的跨 UID 结构化授权申请单。
// 放在 /data 根：system 可写，root 可读，不使用 system 无权写的 /data/local/tmp。
constexpr const char *STRUCTURED_APPROVAL_FILE = "/data/shuyuan_structured_approval.txt";
constexpr const char *STRUCTURED_APPROVAL_OK_FILE = "/data/shuyuan_structured_approval_ok.txt";
constexpr const char *STRUCTURED_PRIVATE_PATH = "/data/shuyuan/baigong/private.txt";
constexpr size_t kStructuredMaxReadBytes = 64 * 1024;
constexpr int kProbeConnectSeconds = 60;

FILE *g_crossLog = nullptr;
int g_crossFailed = 0;

void CrossLog(const char *fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    std::vfprintf(g_crossLog != nullptr ? g_crossLog : stdout, fmt, args);
    va_end(args);
    std::fprintf(g_crossLog != nullptr ? g_crossLog : stdout, "\n");
    if (g_crossLog != nullptr) {
        std::fflush(g_crossLog);
    }
}

void CrossCheck(const char *name, bool ok, int code)
{
    CrossLog("[shuyuan-cross-owner] %s=%s", name, ok ? "ok" : "FAIL");
    if (!ok) {
        ++g_crossFailed;
        if (code != 0) {
            std::exit(code);
        }
    }
}

template<typename T>
sptr<T> WaitSa(int32_t saId, const char *label)
{
    for (int i = 0; i < kProbeConnectSeconds; ++i) {
        auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
        if (samgr != nullptr) {
            auto remote = samgr->GetSystemAbility(saId);
            if (remote != nullptr) {
                auto proxy = iface_cast<T>(remote);
                if (proxy != nullptr) {
                    return proxy;
                }
            }
        }
        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
    CrossLog("[shuyuan-cross-owner] %s %d not reachable", label, saId);
    return nullptr;
}

/** root：建两个任务，自己收口 T2，把 T1 留给 system 做越权尝试。 */
int RunCreateRootTask()
{    auto lingtai = WaitSa<ILingtaiService>(LINGTAI_SA_ID, "lingtai");
    auto lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    if (lingtai == nullptr || lingzhong == nullptr) {
        return 70;
    }

    std::string crossTask;
    if (lingtai->SubmitIntent("cr005 cross-owner probe", "cr005", crossTask) != SHUYUAN_OK ||
        crossTask.empty()) {
        CrossLog("[shuyuan-cross-owner] create cross task failed");
        return 71;
    }
    // 先挂进令终账本，否则 system 侧收口会先撞 NOT_FOUND，测不到属主分支。
    if (lingzhong->AttachTask(crossTask) != SHUYUAN_OK) {
        CrossLog("[shuyuan-cross-owner] attach cross task failed");
        return 72;
    }
    CrossLog("[shuyuan-cross-owner] cross task=%s", crossTask.c_str());

    // 属主本人路径必须保持可用：root 收口自己创建的任务（令终要求先挂接）。
    std::string ownTask;
    if (lingtai->SubmitIntent("cr005 owner path", "cr005", ownTask) != SHUYUAN_OK ||
        ownTask.empty()) {
        CrossLog("[shuyuan-cross-owner] create own task failed");
        return 73;
    }
    if (lingzhong->AttachTask(ownTask) != SHUYUAN_OK) {
        CrossLog("[shuyuan-cross-owner] attach own task failed");
        return 73;
    }
    std::string finalState;
    const int32_t ownRet = lingzhong->FinishTask(ownTask, "owner-path", finalState);
    CrossLog("[shuyuan-cross-owner] owner finish task=%s ret=%d state=%s", ownTask.c_str(),
        ownRet, finalState.c_str());
    CrossCheck("owner_finish_ok", ownRet == SHUYUAN_OK, 74);

    // 第三个任务：只签发不挂接，留给 system 用 attach 凭证挂接（CR-010 正向）。
    std::string attachTask;
    if (lingtai->SubmitIntent("cr010 attach target", "cr010", attachTask) != SHUYUAN_OK ||
        attachTask.empty()) {
        CrossLog("[shuyuan-cross-owner] create attach target failed");
        return 74;
    }
    CrossLog("[shuyuan-cross-owner] attach target=%s", attachTask.c_str());

    // 第四个任务：root 挂接后留给 system 申请 deadline 凭证，用于 TTL 过期负向。
    std::string ttlTask;
    if (lingtai->SubmitIntent("cr010 ttl target", "cr010", ttlTask) != SHUYUAN_OK ||
        ttlTask.empty()) {
        CrossLog("[shuyuan-cross-owner] create ttl target failed");
        return 74;
    }
    if (lingzhong->AttachTask(ttlTask) != SHUYUAN_OK) {
        CrossLog("[shuyuan-cross-owner] attach ttl target failed");
        return 74;
    }
    CrossLog("[shuyuan-cross-owner] ttl target=%s", ttlTask.c_str());

    // 四行：T1（越权/审批放行）、T2（已收口，用于 digest 不匹配）、T3（未挂接，用于 attach/transition）、
    // T4（已挂接，用于 TTL 过期）。
    // D1070：/data/local/tmp 属主 2000 可写，不能按路径 fopen("w") 跟着符号链接走。
    std::FILE *file = OpenOwnedRegularFile(ROOT_TASK_FILE, true);
    if (file == nullptr) {
        CrossLog("[shuyuan-cross-owner] cannot write %s errno=%d", ROOT_TASK_FILE, errno);
        return 74;
    }
    std::fprintf(file, "%s\n%s\n%s\n%s\n", crossTask.c_str(), ownTask.c_str(),
        attachTask.c_str(), ttlTask.c_str());
    std::fclose(file);
    CrossLog("[shuyuan-cross-owner] wrote root tasks T1=%s T2=%s T3=%s T4=%s",
        crossTask.c_str(), ownTask.c_str(), attachTask.c_str(), ttlTask.c_str());
    // D1071 / CR-044：把 4 个任务 id 打到 stdout，由 root 的 shuyuan_approver_delay.sh
    // 用 `root_tasks=$(...)` 收进 shell 变量、再经 --expect-tasks 传回
    // --approve-cross-owner。审批时的期望清单只认 root 自己带过来的值，不再读
    // /data/local/tmp/shuyuan_root_task.txt（属主 2000 可写，换表即换期望清单）。
    std::printf("%s%s,%s,%s,%s\n", ROOT_TASKS_MARKER, crossTask.c_str(), ownTask.c_str(),
        attachTask.c_str(), ttlTask.c_str());
    std::fflush(stdout);

    CrossLog("[shuyuan-cross-owner] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 75;
}

/** system：对 root 的任务做跨属主派发/收口，二者都必须被拒。 */
int RunCrossOwnerProbe()
{
    // D1070：任务表在 2000 可写的 /data/local/tmp，读侧改走有界 O_NOFOLLOW 读
    // （ReadOwnedLines），不再按路径 fopen 跟着符号链接/设备文件走。
    std::vector<std::string> taskLines;
    for (int i = 0; i < 30 && taskLines.empty(); ++i) {
        taskLines = ReadLines(ROOT_TASK_FILE);
        if (taskLines.empty()) {
            std::this_thread::sleep_for(std::chrono::seconds(1));
        }
    }
    if (taskLines.empty()) {
        CrossLog("[shuyuan-cross-owner] cannot read %s", ROOT_TASK_FILE);
        return 76;
    }
    const std::string taskId = taskLines[0];
    if (taskId.empty()) {
        CrossLog("[shuyuan-cross-owner] empty %s", ROOT_TASK_FILE);
        return 77;
    }

    auto heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    auto lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (heming == nullptr || lingzhong == nullptr || jingzhi == nullptr) {
        return 78;
    }

    std::string collabId;
    const int32_t dispatchRet = heming->DispatchPlan(taskId, "cr005-cross-owner", collabId);
    CrossLog("[shuyuan-cross-owner] cross dispatch task=%s ret=%d collab=%s", taskId.c_str(),
        dispatchRet, collabId.c_str());
    CrossCheck("cross_owner_dispatch_denied", dispatchRet == SHUYUAN_ERR_PERMISSION_DENIED, 79);

    std::string finalState;
    const int32_t finishRet = lingzhong->FinishTask(taskId, "cr005-cross-owner", finalState);
    CrossLog("[shuyuan-cross-owner] cross finish task=%s ret=%d state=%s", taskId.c_str(),
        finishRet, finalState.c_str());
    CrossCheck("cross_owner_finish_denied", finishRet == SHUYUAN_ERR_PERMISSION_DENIED, 80);

    // 结构化能力授权也必须有属主边界：system 持 root 的 T1 申请 file.read，
    // 即使动作策略本身是公开读，也必须因 task owner mismatch 被拒。
    const std::string argsDigest = "sha256:" + std::string(64, '0');
    int32_t structuredVerdict = VERDICT_DENY;
    std::string issuedApproval;
    std::string effectDigest;
    std::string structuredReason;
    const int32_t structuredRet = jingzhi->AuthorizeToolCall(
        "uid:" + std::to_string(static_cast<int>(getuid())), taskId, "file.read",
        "/data/shuyuan/baigong/public.txt", argsDigest, 0, "", structuredVerdict,
        issuedApproval, effectDigest, structuredReason);
    CrossLog("[shuyuan-cross-owner] structured owner task=%s ret=%d verdict=%d reason=%s",
        taskId.c_str(), structuredRet, structuredVerdict, structuredReason.c_str());
    CrossCheck("structured_cross_owner_denied",
        structuredRet == SHUYUAN_OK && structuredVerdict == VERDICT_DENY &&
        issuedApproval.empty(), 82);

    CrossLog("[shuyuan-cross-owner] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 81;
}

/**
 * 读文件成行（去 CR/LF）；文件不存在返回空。
 * D1070 / CR-043：路径由 system/2000 可写目录承载，改走 ReadOwnedLines（O_NOFOLLOW、
 * 只认普通文件、≤64 KiB、最多 64 行），不会被符号链接或设备文件挂住。
 */
std::vector<std::string> ReadLines(const char *path)
{
    return ReadOwnedLines(path);
}

/** 轮询等文件出现且至少 haveLines 行；跨进程协作用文件 + sleep，不引入信号。 */
bool WaitLines(const char *path, size_t haveLines, int seconds, std::vector<std::string>& out)
{
    for (int i = 0; i < seconds; ++i) {
        out = ReadLines(path);
        if (out.size() >= haveLines) {
            return true;
        }
        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
    out = ReadLines(path);
    return out.size() >= haveLines;
}

// StructuredArgsDigest 已上移到 approver_gate.h（root 审批门共用同一份规范摘要）。

bool ReadStructuredFile(const std::string& path, std::string& content, std::string& digest)
{
    content.clear();
    digest.clear();
    if (path.rfind("/data/shuyuan/baigong/", 0) != 0 || path.find("..") != std::string::npos) {
        return false;
    }
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        return false;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
        static_cast<size_t>(st.st_size) > kStructuredMaxReadBytes) {
        close(fd);
        return false;
    }
    content.resize(static_cast<size_t>(st.st_size));
    size_t done = 0;
    while (done < content.size()) {
        ssize_t n = read(fd, content.data() + done, content.size() - done);
        if (n <= 0) {
            close(fd);
            return false;
        }
        done += static_cast<size_t>(n);
    }
    close(fd);
    digest = "sha256:" + Security::Sha256Hex(content);
    return true;
}

/**
 * system：读 root 留下的 T1/T2/T3/T4，按 subject=`uid:<自己>` 申请凭证
 * （`dispatch:T1`、`finish:T1`、`attach:T3`、`deadline:T1`、`transition:T3`、
 * `deadline:T4`），把申请单写到 /data 根等 root 审批。
 */
int RunRequestApprovals()
{
    std::vector<std::string> tasks;
    if (!WaitLines(ROOT_TASK_FILE, 4, 30, tasks)) {
        CrossLog("[shuyuan-v2] no root tasks in %s", ROOT_TASK_FILE);
        return 84;
    }
    const std::string t1 = tasks[0];
    const std::string t2 = tasks[1];
    const std::string t3 = tasks[2];
    const std::string t4 = tasks[3];
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (jingzhi == nullptr) {
        return 85;
    }
    const std::string subject = "uid:" + std::to_string(static_cast<int>(getuid()));
    // dispatch/finish 是 CR-005；attach/deadline/transition 是 CR-010 的统一网关入口；
    // 最后一个 deadline:T4 留给 TTL 过期用例（批准后等 320 秒再消费）。
    const std::vector<std::string> actions = { "dispatch:" + t1, "finish:" + t1,
        "attach:" + t3, "deadline:" + t1, "transition:" + t3, "deadline:" + t4 };
    std::vector<std::string> ids;
    for (const auto& action : actions) {
        int32_t verdict = VERDICT_DENY;
        std::string approvalId;
        std::string digest;
        std::string reason;
        const int32_t ret = jingzhi->RequestApproval(subject, action, verdict, approvalId,
            digest, reason);
        CrossLog("[shuyuan-v2] request action=%s ret=%d verdict=%d id=%s", action.c_str(), ret,
            verdict, approvalId.c_str());
        if (ret != SHUYUAN_OK || verdict != VERDICT_PENDING || approvalId.empty()) {
            return 85;
        }
        ids.push_back(approvalId);
    }
    // D1070：/data 根属主 system，同 uid 可写；按句柄写（O_NOFOLLOW、属主复核）。
    std::FILE *file = OpenOwnedRegularFile(APPROVAL_IDS_FILE, true);
    if (file == nullptr) {
        CrossLog("[shuyuan-v2] cannot write %s errno=%d", APPROVAL_IDS_FILE, errno);
        return 85;
    }
    std::fprintf(file, "%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n", t1.c_str(), t2.c_str(),
        t3.c_str(), t4.c_str(), subject.c_str(), ids[0].c_str(), ids[1].c_str(), ids[2].c_str(),
        ids[3].c_str(), ids[4].c_str(), ids[5].c_str());
    std::fclose(file);
    CrossLog("[shuyuan-v2] T1=%s T2=%s T3=%s T4=%s ids=%s,%s,%s,%s,%s,%s", t1.c_str(),
        t2.c_str(), t3.c_str(), t4.c_str(), ids[0].c_str(), ids[1].c_str(), ids[2].c_str(),
        ids[3].c_str(), ids[4].c_str(), ids[5].c_str());
    return 0;
}

/**
 * root：读申请单，逐张向敬止核对凭证绑定的申请事实后再批，最后写放行标记。
 *
 * D1070 / CR-043：申请单在 /data 根（属主 system，uid 1000 可写），旧实现见
 * `apr_` 前缀就 Approve —— 任何 system 进程都能让 root 给自己发起的任意申请盖章。
 * 现在：每张凭证先经 GetApprovalInfo 读回 requesterUid/subject/action/taskId/
 * resource/argsDigest，只有精确命中 6 张预期申请清单的才 Approve；多出来的 apr_ 行
 * 只记拒批日志；6 张预期申请没有全部批到就不写 OK 标记（fail-closed）。
 *
 * D1071 / CR-044：预期清单的 4 个任务 id 不再在审批时读
 * /data/local/tmp/shuyuan_root_task.txt（属主 2000 可写：换表 = 换整张期望清单）。
 * 改由 root 的 delay 脚本在 `--create-root-task` 的 stdout 里 `$()` 捕获
 * `shuyuan_root_tasks=<T1>,<T2>,<T3>,<T4>`，再经 `--expect-tasks` 传进来；
 * 没有 / 解析不过一律不批（rc 86），不退回读文件。
 */
int RunApproveApprovals(const std::string& expectTasks)
{
    std::vector<std::string> rootTasks;
    if (!ParseRootTaskList(expectTasks, rootTasks)) {
        CrossLog("[shuyuan-v2] refuse approve: missing or invalid --expect-tasks "
            "(root-captured task list required; %s is not a trust anchor)", ROOT_TASK_FILE);
        return 86;
    }
    std::vector<std::string> lines;
    if (!WaitLines(APPROVAL_IDS_FILE, 11, 40, lines)) {
        CrossLog("[shuyuan-v2] approval request file %s not ready", APPROVAL_IDS_FILE);
        return 86;
    }
    const std::vector<ExpectedLegacyApproval> expected = ExpectedCrossOwnerApprovals(rootTasks);
    if (expected.size() < 6) {
        CrossLog("[shuyuan-v2] expected approval set is empty");
        return 86;
    }
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (jingzhi == nullptr) {
        return 87;
    }
    std::vector<bool> granted(expected.size(), false);
    for (size_t i = 0; i < lines.size(); ++i) {
        // 申请单前 5 行是任务/主体，凭证以 apr_ 开头；前缀只用来筛行，批准依据是
        // GetApprovalInfo 读回的申请事实（申请方 UID 由服务端按 IPCSkeleton 填写）。
        if (lines[i].rfind("apr_", 0) != 0) {
            continue;
        }
        int32_t state = APPROVAL_STATE_NOT_FOUND;
        int32_t requesterUid = -1;
        int32_t dataLabel = -1;
        std::string subject;
        std::string action;
        std::string taskId;
        std::string resource;
        std::string argsDigest;
        std::string infoReason;
        const int32_t infoRet = jingzhi->GetApprovalInfo(lines[i], state, requesterUid, dataLabel,
            subject, action, taskId, resource, argsDigest, infoReason);
        ApprovalFacts facts;
        facts.approvalId = lines[i];
        facts.state = state;
        facts.requesterUid = requesterUid;
        facts.dataLabel = dataLabel;
        facts.subject = subject;
        facts.action = action;
        facts.taskId = taskId;
        facts.resource = resource;
        facts.argsDigest = argsDigest;
        const std::string gateReason = infoRet == SHUYUAN_OK ?
            CheckCrossOwnerApproval(facts, expected) : "approval info unavailable";
        if (!gateReason.empty()) {
            CrossLog("[shuyuan-v2] refuse approve id=%s ret=%d reason=%s", lines[i].c_str(),
                infoRet, gateReason.c_str());
            continue;
        }
        bool matched = false;
        for (size_t k = 0; k < expected.size(); ++k) {
            if (expected[k].mappedAction == facts.action &&
                expected[k].argsDigest == facts.argsDigest) {
                granted[k] = true;
                matched = true;
                break;
            }
        }
        if (!matched) {
            continue; // CheckCrossOwnerApproval 已保证命中，这里只是防御。
        }
        std::string reason;
        const int32_t ret = jingzhi->Approve(lines[i], reason);
        CrossLog("[shuyuan-v2] approve id=%s ret=%d reason=%s", lines[i].c_str(), ret,
            reason.c_str());
        CrossCheck("approve_request", ret == SHUYUAN_OK, 87);
    }
    size_t grantedCount = 0;
    for (bool ok : granted) {
        if (ok) {
            ++grantedCount;
        }
    }
    CrossCheck("approve_expected_complete", grantedCount == expected.size(), 87);
    std::FILE *file = OpenOwnedRegularFile(APPROVAL_OK_FILE, true);
    if (file == nullptr) {
        CrossLog("[shuyuan-v2] cannot write %s errno=%d", APPROVAL_OK_FILE, errno);
        return 88;
    }
    std::fprintf(file, "ok\n");
    std::fclose(file);
    return 0;
}

/**
 * system：持凭证跑 V2 正向与负向。
 *   1. 拿 T1 的 dispatch 凭证去打 T2 → digest 不匹配，`-4`；
 *   2. 打 T1 → `0`（真实放行）；
 *   3. 同一凭证重放 → `-4`（singleUse）；
 *   4. T1 的 finish 凭证收口 → `0`、state=done；
 *   5. finish 凭证重放 → `-4`。
 */
int RunConsumeApprovals()
{
    std::vector<std::string> lines;
    if (!WaitLines(APPROVAL_IDS_FILE, 11, 60, lines)) {
        CrossLog("[shuyuan-v2] approval ids missing");
        return 89;
    }
    std::vector<std::string> okLines;
    if (!WaitLines(APPROVAL_OK_FILE, 1, 60, okLines)) {
        CrossLog("[shuyuan-v2] approval ok marker missing");
        return 89;
    }
    const std::string t1 = lines[0];
    const std::string t2 = lines[1];
    const std::string t3 = lines[2];
    const std::string idDispatch = lines[5];
    const std::string idFinish = lines[6];
    const std::string idAttach = lines[7];
    const std::string idDeadline = lines[8];
    const std::string idTransition = lines[9];

    auto heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    auto lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    if (heming == nullptr || lingzhong == nullptr) {
        return 90;
    }
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return 90;
    }
    sptr<IRemoteObject> lingzhongRemote = samgr->GetSystemAbility(LINGZHONG_SA_ID);
    LingzhongClosureProxy closure(lingzhongRemote);
    if (!closure.IsValid()) {
        CrossLog("[shuyuan-v2] lingzhong closure proxy invalid");
        return 90;
    }

    // CR-010：先验“无凭证特权跨属主仍被旧接口拒绝”，再验带凭证放行。
    const int32_t attachNoToken = lingzhong->AttachTask(t3);
    CrossLog("[shuyuan-v2] cr010 attach no-token ret=%d", attachNoToken);
    CrossCheck("cr010_attach_no_token_denied", attachNoToken == SHUYUAN_ERR_PERMISSION_DENIED, 97);

    const int64_t deadlineEpoch = static_cast<int64_t>(std::time(nullptr)) + 600;
    const int32_t deadlineMismatch = lingzhong->SetTaskDeadlineWithApproval(t2, deadlineEpoch,
        idAttach);
    CrossLog("[shuyuan-v2] cr010 attach-token on T2 deadline ret=%d", deadlineMismatch);
    CrossCheck("cr010_action_mismatch_denied", deadlineMismatch == SHUYUAN_ERR_PERMISSION_DENIED,
        98);

    const int32_t attachRet = lingzhong->AttachTaskWithApproval(t3, idAttach);
    CrossLog("[shuyuan-v2] cr010 approved attach T3=%s ret=%d", t3.c_str(), attachRet);
    CrossCheck("cr010_attach_ok", attachRet == SHUYUAN_OK, 99);

    const int32_t attachReplay = lingzhong->AttachTaskWithApproval(t3, idAttach);
    CrossLog("[shuyuan-v2] cr010 replay attach ret=%d", attachReplay);
    CrossCheck("cr010_attach_replay_denied", attachReplay == SHUYUAN_ERR_PERMISSION_DENIED, 100);

    const int32_t deadlineRet = lingzhong->SetTaskDeadlineWithApproval(t1, deadlineEpoch,
        idDeadline);
    CrossLog("[shuyuan-v2] cr010 approved deadline T1 ret=%d", deadlineRet);
    CrossCheck("cr010_deadline_ok", deadlineRet == SHUYUAN_OK, 100);

    const int32_t deadlineReplay = lingzhong->SetTaskDeadlineWithApproval(t1, deadlineEpoch,
        idDeadline);
    CrossLog("[shuyuan-v2] cr010 replay deadline ret=%d", deadlineReplay);
    CrossCheck("cr010_deadline_replay_denied",
        deadlineReplay == SHUYUAN_ERR_PERMISSION_DENIED, 101);

    // T3 已被 attach 到 ADMITTED（version=2）；下一跳 ADMITTED→PLANNING(2) 走 transition 网关。
    std::string transitionState;
    const int32_t transitionNoToken = closure.TransitionTask(t3, 2, 2,
        "", "", "", 0, 0, transitionState);
    CrossLog("[shuyuan-v2] cr010 transition no-token ret=%d", transitionNoToken);
    CrossCheck("cr010_transition_no_token_denied",
        transitionNoToken == SHUYUAN_ERR_PERMISSION_DENIED, 97);

    transitionState.clear();
    const int32_t transitionMismatch = lingzhong->TransitionTaskWithApproval(t1, 2, 2,
        "", "", "", 0, 0, idTransition, transitionState);
    CrossLog("[shuyuan-v2] cr010 transition-token on T1 ret=%d", transitionMismatch);
    CrossCheck("cr010_transition_mismatch_denied",
        transitionMismatch == SHUYUAN_ERR_PERMISSION_DENIED, 98);

    transitionState.clear();
    const int32_t transitionRet = lingzhong->TransitionTaskWithApproval(t3, 2, 2,
        "", "", "", 0, 0, idTransition, transitionState);
    CrossLog("[shuyuan-v2] cr010 approved transition T3=%s ret=%d state=%s", t3.c_str(),
        transitionRet, transitionState.c_str());
    CrossCheck("cr010_transition_ok",
        transitionRet == SHUYUAN_OK && transitionState == "PLANNING", 99);

    transitionState.clear();
    const int32_t transitionReplay = lingzhong->TransitionTaskWithApproval(t3, 2, 2,
        "", "", "", 0, 0, idTransition, transitionState);
    CrossLog("[shuyuan-v2] cr010 replay transition ret=%d", transitionReplay);
    CrossCheck("cr010_transition_replay_denied",
        transitionReplay == SHUYUAN_ERR_PERMISSION_DENIED, 100);

    std::string collabId;
    const int32_t mismatchRet = heming->DispatchPlanWithApproval(t2, "cr005-v2", idDispatch,
        collabId);
    CrossLog("[shuyuan-v2] mismatch dispatch T2=%s ret=%d", t2.c_str(), mismatchRet);
    CrossCheck("v2_digest_mismatch_denied", mismatchRet == SHUYUAN_ERR_PERMISSION_DENIED, 91);

    collabId.clear();
    const int32_t dispatchRet = heming->DispatchPlanWithApproval(t1, "cr005-v2", idDispatch,
        collabId);
    CrossLog("[shuyuan-v2] approved dispatch T1=%s ret=%d collab=%s", t1.c_str(), dispatchRet,
        collabId.c_str());
    CrossCheck("v2_dispatch_ok", dispatchRet == SHUYUAN_OK, 92);

    collabId.clear();
    const int32_t replayDispatchRet = heming->DispatchPlanWithApproval(t1, "cr005-v2", idDispatch,
        collabId);
    CrossLog("[shuyuan-v2] replay dispatch ret=%d", replayDispatchRet);
    CrossCheck("v2_dispatch_replay_denied", replayDispatchRet == SHUYUAN_ERR_PERMISSION_DENIED, 93);

    std::string finalState;
    const int32_t finishRet = lingzhong->FinishTaskWithApproval(t1, "cr005-v2", idFinish,
        finalState);
    CrossLog("[shuyuan-v2] approved finish T1=%s ret=%d state=%s", t1.c_str(), finishRet,
        finalState.c_str());
    CrossCheck("v2_finish_ok", finishRet == SHUYUAN_OK && finalState == "done", 94);

    std::string replayState;
    const int32_t replayFinishRet = lingzhong->FinishTaskWithApproval(t1, "cr005-v2", idFinish,
        replayState);
    CrossLog("[shuyuan-v2] replay finish ret=%d", replayFinishRet);
    CrossCheck("v2_finish_replay_denied", replayFinishRet == SHUYUAN_ERR_PERMISSION_DENIED, 95);

    CrossLog("[shuyuan-v2] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 96;
}

/**
 * system：TTL 过期负向。root 已批准 `deadline:T4`，这里等 320 秒（> 300 秒 TTL）
 * 再持凭证改截止时间，必须被敬止判为过期并返回 `-4`。
 */
int RunTtlExpiryProbe()
{
    std::vector<std::string> lines;
    if (!WaitLines(APPROVAL_IDS_FILE, 11, 60, lines)) {
        CrossLog("[shuyuan-ttl] approval ids missing");
        return 102;
    }
    const std::string t4 = lines[3];
    const std::string idDeadlineTtl = lines[10];
    auto lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    if (lingzhong == nullptr) {
        return 102;
    }
    CrossLog("[shuyuan-ttl] target=%s sleeping 320s before consuming", t4.c_str());
    std::this_thread::sleep_for(std::chrono::seconds(320));
    const int64_t deadlineEpoch = static_cast<int64_t>(std::time(nullptr)) + 600;
    const int32_t ret = lingzhong->SetTaskDeadlineWithApproval(t4, deadlineEpoch,
        idDeadlineTtl);
    CrossLog("[shuyuan-ttl] expired approval consume ret=%d", ret);
    CrossCheck("ttl_expired_approval_denied", ret == SHUYUAN_ERR_PERMISSION_DENIED, 102);
    CrossLog("[shuyuan-ttl] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 102;
}

/**
 * system：为“跨 UID 审批人分离”建一个自己所属的任务，申请私有 file.read
 * 凭证，并立即尝试自批（必须被拒），把申请单写到 /data 等 root 审批。
 *
 * 这里不能复用百工自检：百工是 root 单进程，root 建任务、root 自批，只能证明
 * 单进程闭环，不能证明审批人与申请人分离。
 */
int RunStructuredApproverRequest()
{
    auto lingtai = WaitSa<ILingtaiService>(LINGTAI_SA_ID, "lingtai");
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (lingtai == nullptr || jingzhi == nullptr) {
        return 103;
    }
    std::string taskId;
    if (lingtai->SubmitIntent("structured cross-uid approval", "structured-approver",
        taskId) != SHUYUAN_OK || taskId.empty()) {
        CrossLog("[shuyuan-structured] create task failed");
        return 104;
    }
    const int32_t uid = static_cast<int32_t>(getuid());
    const std::string subject = "uid:" + std::to_string(uid);
    const std::string argsDigest = StructuredArgsDigest(STRUCTURED_PRIVATE_PATH, 2);
    int32_t verdict = VERDICT_DENY;
    std::string issued;
    std::string effect;
    std::string reason;
    const int32_t ret = jingzhi->AuthorizeToolCall(subject, taskId, "file.read",
        STRUCTURED_PRIVATE_PATH, argsDigest, 2, "", verdict, issued, effect, reason);
    CrossLog("[shuyuan-structured] request task=%s ret=%d verdict=%d id=%s reason=%s",
        taskId.c_str(), ret, verdict, issued.c_str(), reason.c_str());
    CrossCheck("structured_request_pending", ret == SHUYUAN_OK &&
        verdict == VERDICT_PENDING && !issued.empty(), 105);

    // system 只能申请，不能自己批准；审批人必须是独立 root 进程。
    const int32_t selfApprove = jingzhi->Approve(issued, reason);
    CrossLog("[shuyuan-structured] system self-approve id=%s ret=%d reason=%s",
        issued.c_str(), selfApprove, reason.c_str());
    CrossCheck("structured_system_self_approve_denied",
        selfApprove == SHUYUAN_ERR_PERMISSION_DENIED, 106);

    // PENDING 锁：审批中的任务没有派发资格，属主本人也不行。
    auto heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    if (heming == nullptr) {
        CrossLog("[shuyuan-structured] heming not reachable for pending lock");
        return 116;
    }
    std::string pendingCollab;
    const int32_t pendingDispatch = heming->DispatchPlan(taskId, "structured-pending-lock",
        pendingCollab);
    CrossLog("[shuyuan-structured] pending dispatch task=%s ret=%d collab=%s",
        taskId.c_str(), pendingDispatch, pendingCollab.c_str());
    CrossCheck("structured_pending_dispatch_denied",
        pendingDispatch == SHUYUAN_ERR_PERMISSION_DENIED, 116);

    // D1070：/data 根系统可写，按句柄写（O_NOFOLLOW、属主复核）。
    std::FILE *file = OpenOwnedRegularFile(STRUCTURED_APPROVAL_FILE, true);
    if (file == nullptr) {
        CrossLog("[shuyuan-structured] cannot write %s errno=%d", STRUCTURED_APPROVAL_FILE, errno);
        return 107;
    }
    std::fprintf(file, "%s\n%s\n%s\n%s\n", taskId.c_str(), issued.c_str(),
        argsDigest.c_str(), STRUCTURED_PRIVATE_PATH);
    std::fclose(file);
    CrossLog("[shuyuan-structured] request written task=%s id=%s", taskId.c_str(),
        issued.c_str());
    CrossLog("[shuyuan-structured] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 107;
}

/**
 * root：批准 system 的申请单，然后故意用自己的 UID 消费 system 的凭证；
 * 任务属主是 system，root 即使持有已批准凭证也必须被 owner mismatch 拒绝。
 * 最后写放行标记，让 system 自己消费。
 */
int RunStructuredApproverApprove()
{
    std::vector<std::string> lines;
    if (!WaitLines(STRUCTURED_APPROVAL_FILE, 4, 40, lines)) {
        CrossLog("[shuyuan-structured] request file %s not ready", STRUCTURED_APPROVAL_FILE);
        return 108;
    }
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (jingzhi == nullptr) {
        return 108;
    }
    const std::string taskId = lines[0];
    const std::string approvalId = lines[1];
    const std::string argsDigest = lines[2];
    const std::string path = lines[3];

    // D1070 / CR-043：申请单在 system 可写的 /data 根，旧实现读 4 行就 Approve，
    // 任何 uid 1000 进程都能伪造一张「私有 file.read」申请骗 root 盖章。先向敬止
    // 读回凭证实际绑定的申请事实；只认 uid 1000 对 private.txt 的 file.read
    // （label=2、规范摘要、taskId 与申请单第一行一致），否则拒批且不写放行标记。
    int32_t state = APPROVAL_STATE_NOT_FOUND;
    int32_t requesterUid = -1;
    int32_t dataLabel = -1;
    std::string subject;
    std::string action;
    std::string boundTaskId;
    std::string resource;
    std::string boundDigest;
    std::string infoReason;
    const int32_t infoRet = jingzhi->GetApprovalInfo(approvalId, state, requesterUid, dataLabel,
        subject, action, boundTaskId, resource, boundDigest, infoReason);
    ApprovalFacts facts;
    facts.approvalId = approvalId;
    facts.state = state;
    facts.requesterUid = requesterUid;
    facts.dataLabel = dataLabel;
    facts.subject = subject;
    facts.action = action;
    facts.taskId = boundTaskId;
    facts.resource = resource;
    facts.argsDigest = boundDigest;
    const std::string gateReason = infoRet == SHUYUAN_OK ?
        CheckStructuredApproval(facts, taskId, STRUCTURED_PRIVATE_PATH, 2) :
        "approval info unavailable";
    if (!gateReason.empty()) {
        CrossLog("[shuyuan-structured] refuse approve id=%s ret=%d reason=%s",
            approvalId.c_str(), infoRet, gateReason.c_str());
        CrossCheck("structured_root_approve_gate", false, 109);
        return 109;
    }
    CrossCheck("structured_root_approve_gate", true, 0);

    std::string reason;
    const int32_t approveRet = jingzhi->Approve(approvalId, reason);
    CrossLog("[shuyuan-structured] root approve id=%s ret=%d reason=%s", approvalId.c_str(),
        approveRet, reason.c_str());
    CrossCheck("structured_root_approve_ok", approveRet == SHUYUAN_OK, 109);

    int32_t rootVerdict = VERDICT_ALLOW;
    std::string issued;
    std::string effect;
    const int32_t rootRet = jingzhi->AuthorizeToolCall("uid:0", taskId, "file.read", path,
        argsDigest, 2, approvalId, rootVerdict, issued, effect, reason);
    CrossLog("[shuyuan-structured] root consume other-owner task=%s ret=%d verdict=%d reason=%s",
        taskId.c_str(), rootRet, rootVerdict, reason.c_str());
    CrossCheck("structured_root_cannot_consume_other_task",
        rootRet == SHUYUAN_OK && rootVerdict == VERDICT_DENY && issued.empty(), 110);

    std::FILE *file = OpenOwnedRegularFile(STRUCTURED_APPROVAL_OK_FILE, true);
    if (file == nullptr) {
        CrossLog("[shuyuan-structured] cannot write %s errno=%d", STRUCTURED_APPROVAL_OK_FILE,
            errno);
        return 111;
    }
    std::fprintf(file, "ok\n");
    std::fclose(file);
    CrossLog("[shuyuan-structured] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 111;
}

/**
 * system：等 root 批准后消费凭证，读 private.txt，校验内容摘要，再重放一次。
 * 这是 A 的 file.read 路径上第一次真正跨 UID 的“system 申请 → root 批准 →
 * system 消费”，而不是 root 单进程自批。
 */
int RunStructuredApproverConsume()
{
    std::vector<std::string> lines;
    if (!WaitLines(STRUCTURED_APPROVAL_FILE, 4, 60, lines)) {
        CrossLog("[shuyuan-structured] request file missing");
        return 112;
    }
    std::vector<std::string> okLines;
    if (!WaitLines(STRUCTURED_APPROVAL_OK_FILE, 1, 60, okLines)) {
        CrossLog("[shuyuan-structured] root approval marker missing");
        return 112;
    }
    auto jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    if (jingzhi == nullptr) {
        return 112;
    }
    auto heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    if (heming == nullptr) {
        return 117;
    }
    const std::string taskId = lines[0];
    const std::string approvalId = lines[1];
    const std::string argsDigest = lines[2];
    const std::string path = lines[3];
    const std::string subject = "uid:" + std::to_string(static_cast<int>(getuid()));
    int32_t verdict = VERDICT_DENY;
    std::string issued;
    std::string effect;
    std::string reason;
    const int32_t ret = jingzhi->AuthorizeToolCall(subject, taskId, "file.read", path,
        argsDigest, 2, approvalId, verdict, issued, effect, reason);
    CrossLog("[shuyuan-structured] system consume task=%s ret=%d verdict=%d reason=%s",
        taskId.c_str(), ret, verdict, reason.c_str());
    CrossCheck("structured_cross_uid_approval_allow",
        ret == SHUYUAN_OK && verdict == VERDICT_ALLOW && issued.empty(), 113);

    // 审批消费只是第二道闸；第一道闸是“派发归属”。所以先跑完预占事务、
    // 正式派发，再校验 collabId，最后才读取——顺序与百工执行器保持一致。

    // 派发预占的完整事务语义，在派发之前逐条钉死：
    // 1) 预占成功后，同一任务换 collabId 再预占必须 -7（一任务双派发）；
    // 2) 用不匹配的 collabId 回滚必须 -7（不能撤掉别人的预占）；
    // 3) 用匹配的 collabId 回滚成功，任务回到可派发状态。
    auto lingtai = WaitSa<ILingtaiService>(LINGTAI_SA_ID, "lingtai");
    if (lingtai == nullptr) {
        CrossLog("[shuyuan-dispatch] lingtai not reachable for reservation probe");
        return 119;
    }
    const int32_t reserveProbe = lingtai->BeginDispatch(taskId, "C-rollback-probe");
    CrossLog("[shuyuan-dispatch] reserve probe task=%s ret=%d", taskId.c_str(), reserveProbe);
    CrossCheck("dispatch_reserve_ok", reserveProbe == SHUYUAN_OK, 119);

    const int32_t doubleReserve = lingtai->BeginDispatch(taskId, "C-rollback-other");
    CrossLog("[shuyuan-dispatch] double reserve task=%s ret=%d", taskId.c_str(), doubleReserve);
    CrossCheck("dispatch_double_reserve_denied",
        doubleReserve == SHUYUAN_ERR_STATE_INVALID, 120);

    const int32_t wrongAbort = lingtai->AbortDispatch(taskId, "C-rollback-other");
    CrossLog("[shuyuan-dispatch] wrong abort task=%s ret=%d", taskId.c_str(), wrongAbort);
    CrossCheck("dispatch_wrong_abort_denied", wrongAbort == SHUYUAN_ERR_STATE_INVALID, 121);

    const int32_t abortProbe = lingtai->AbortDispatch(taskId, "C-rollback-probe");
    CrossLog("[shuyuan-dispatch] abort probe task=%s ret=%d", taskId.c_str(), abortProbe);
    CrossCheck("dispatch_abort_ok", abortProbe == SHUYUAN_OK, 122);

    // 审批消费后 PENDING 锁应解除，属主可以派发。
    std::string approvedCollab;
    const int32_t approvedDispatch = heming->DispatchPlan(taskId,
        "structured-post-approval", approvedCollab);
    CrossLog("[shuyuan-structured] approved dispatch task=%s ret=%d collab=%s",
        taskId.c_str(), approvedDispatch, approvedCollab.c_str());
    CrossCheck("structured_post_approval_dispatch_ok",
        approvedDispatch == SHUYUAN_OK && !approvedCollab.empty(), 117);

    // 派发归属校验：真的派给这个 collab 才放行；换一个 collabId 必须拒。
    // 这两条是“和鸣派发”承重的证据——没有它们，执行器只要凭证有效就能干。
    const int32_t verifyOk = lingtai->VerifyDispatch(taskId, approvedCollab);
    CrossLog("[shuyuan-dispatch] verify dispatch task=%s collab=%s ret=%d", taskId.c_str(),
        approvedCollab.c_str(), verifyOk);
    CrossCheck("dispatch_verify_ok", verifyOk == SHUYUAN_OK, 123);

    const int32_t verifyWrong = lingtai->VerifyDispatch(taskId, "C-verify-wrong");
    CrossLog("[shuyuan-dispatch] verify wrong collab task=%s ret=%d", taskId.c_str(),
        verifyWrong);
    CrossCheck("dispatch_verify_wrong_denied",
        verifyWrong == SHUYUAN_ERR_STATE_INVALID, 124);

    // 派发成立后才读取；读到的字节与摘要要与私有文件基准一致。
    std::string content;
    std::string actualDigest;
    CrossCheck("structured_cross_uid_read_ok",
        ReadStructuredFile(path, content, actualDigest) && !content.empty() &&
        actualDigest.rfind("sha256:", 0) == 0 && actualDigest.size() == 71, 114);
    CrossLog("[shuyuan-structured] read bytes=%zu digest=%s", content.size(),
        actualDigest.c_str());

    // 派发预占落下后，同一任务不允许再派发到第二个协作实例：
    // 这条断言是“预占真的记在灵台、不是和鸣自己记了一笔”的设备侧证据。
    std::string redispatchCollab;
    const int32_t redispatchRet = heming->DispatchPlan(taskId, "structured-redispatch",
        redispatchCollab);
    CrossLog("[shuyuan-structured] redispatch task=%s ret=%d collab=%s", taskId.c_str(),
        redispatchRet, redispatchCollab.c_str());
    CrossCheck("structured_redispatch_denied",
        redispatchRet == SHUYUAN_ERR_STATE_INVALID && redispatchCollab.empty(), 118);

    // 派发预占的完整事务语义已在上面逐条验证：预占成功、双派发被拒、
    // 错配回滚被拒、匹配回滚成功。这里直接进入凭证重放负向。
    int32_t replay = VERDICT_ALLOW;
    std::string replayIssued;
    std::string replayEffect;
    const int32_t replayRet = jingzhi->AuthorizeToolCall(subject, taskId, "file.read", path,
        argsDigest, 2, approvalId, replay, replayIssued, replayEffect, reason);
    CrossLog("[shuyuan-structured] replay ret=%d verdict=%d reason=%s", replayRet, replay,
        reason.c_str());
    CrossCheck("structured_cross_uid_replay_denied",
        replayRet == SHUYUAN_OK && replay == VERDICT_DENY, 115);

    CrossLog("[shuyuan-structured] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 115;
}

} // namespace

/**
 * `--create-root-task`：root 建任务，留给 system 越权。
 * `--cross-owner-probe`：system 对 root 任务做越权派发/收口，期望 `-4`。
 * `--request-cross-owner-approvals` / `--approve-cross-owner` / `--consume-cross-owner-approvals`：
 * CR-005 V2 放行通道的跨 UID 三段式（system 申请 → root 审批 → system 持凭证放行）。
 * `--ttl-expiry-probe`：持已批准的 `deadline:T4` 凭证等 320 秒后再消费，必须被拒。
 * `--structured-approver-request|approve|consume`：结构化 file.read 的跨 UID
 * 审批三段式；system 自批、root 替 system 消费都必须被拒。
 */
int RunShuyuanCrossOwnerCli(int argc, char **argv)
{
    std::string logPath = CROSS_OWNER_LOG;
    // D1071 / CR-044：--approve-cross-owner 只认 --expect-tasks 传进来的任务表
    // （root 的 delay 脚本从 --create-root-task 的 stdout 捕获）。
    std::string expectTasks;
    bool create = false;
    bool probe = false;
    bool request = false;
    bool approve = false;
    bool consume = false;
    bool ttlExpiry = false;
    bool structuredRequest = false;
    bool structuredApprove = false;
    bool structuredConsume = false;
    // 与 --approval-probe 同理：调用方传 argv+1，模式标志在 argv[0]，必须从 0 扫。
    for (int i = 0; i < argc; ++i) {
        if (std::strcmp(argv[i], "--create-root-task") == 0) {
            create = true;
        } else if (std::strcmp(argv[i], "--cross-owner-probe") == 0) {
            probe = true;
        } else if (std::strcmp(argv[i], "--request-cross-owner-approvals") == 0) {
            request = true;
        } else if (std::strcmp(argv[i], "--approve-cross-owner") == 0) {
            approve = true;
        } else if (std::strcmp(argv[i], "--consume-cross-owner-approvals") == 0) {
            consume = true;
        } else if (std::strcmp(argv[i], "--ttl-expiry-probe") == 0) {
            ttlExpiry = true;
        } else if (std::strcmp(argv[i], "--structured-approver-request") == 0) {
            structuredRequest = true;
        } else if (std::strcmp(argv[i], "--structured-approver-approve") == 0) {
            structuredApprove = true;
        } else if (std::strcmp(argv[i], "--structured-approver-consume") == 0) {
            structuredConsume = true;
        } else if (std::strcmp(argv[i], "--log") == 0 && i + 1 < argc) {
            logPath = argv[++i];
        } else if (std::strcmp(argv[i], "--expect-tasks") == 0 && i + 1 < argc) {
            expectTasks = argv[++i];
        }
    }
    const int modes = static_cast<int>(create) + static_cast<int>(probe) +
        static_cast<int>(request) + static_cast<int>(approve) + static_cast<int>(consume) +
        static_cast<int>(ttlExpiry) + static_cast<int>(structuredRequest) +
        static_cast<int>(structuredApprove) + static_cast<int>(structuredConsume);
    if (modes != 1) {
        std::fprintf(stderr, "usage: shuyuan_status --create-root-task | --cross-owner-probe | "
            "--request-cross-owner-approvals | --approve-cross-owner --expect-tasks <root stdout line> | "
            "--consume-cross-owner-approvals | --ttl-expiry-probe | "
            "--structured-approver-request | --structured-approver-approve | "
            "--structured-approver-consume [--log path]\n");
        return 82;
    }

    // D1070 / CR-043：日志路径由 delay 脚本 root 传入 /data/local/tmp 或 /data 根，
    // 两处都对 uid 1000/2000 可写；按句柄追加（O_NOFOLLOW + 属主/普通文件复核），
    // 别人预置的符号链接会让这次打开失败（rc=83），而不是把 root 日志写进别处。
    g_crossLog = OpenOwnedRegularFile(logPath, false);
    if (g_crossLog == nullptr) {
        std::fprintf(stderr, "[shuyuan-cross-owner] cannot open log %s errno=%d\n", logPath.c_str(),
            errno);
        return 83;
    }
    const char *modeName = create ? "create-root-task" : (probe ? "cross-owner-probe" :
        (request ? "request-approvals" : (approve ? "approve" :
        (consume ? "consume-approvals" : (ttlExpiry ? "ttl-expiry-probe" :
        (structuredRequest ? "structured-approver-request" :
        (structuredApprove ? "structured-approver-approve" : "structured-approver-consume")))))));
    CrossLog("[shuyuan-cross-owner] uid=%d mode=%s", static_cast<int>(getuid()), modeName);

    int rc = 82;
    if (create) {
        rc = RunCreateRootTask();
    } else if (probe) {
        rc = RunCrossOwnerProbe();
    } else if (request) {
        rc = RunRequestApprovals();
    } else if (approve) {
        rc = RunApproveApprovals(expectTasks);
    } else if (consume) {
        rc = RunConsumeApprovals();
    } else if (ttlExpiry) {
        rc = RunTtlExpiryProbe();
    } else if (structuredRequest) {
        rc = RunStructuredApproverRequest();
    } else if (structuredApprove) {
        rc = RunStructuredApproverApprove();
    } else {
        rc = RunStructuredApproverConsume();
    }
    // D1070：rc 行原来由 shuyuan_approver_delay.sh 用 `echo ... >> log` 追加（root 的
    // shell 重定向会跟随符号链接）。现在改由工具自己写进同一把 O_NOFOLLOW 句柄。
    if (create) {
        CrossLog("[shuyuan-cross-owner] create_root_task_rc=%d", rc);
    } else if (approve) {
        CrossLog("[shuyuan-cross-owner] approve_cross_owner_rc=%d", rc);
    }
    std::fclose(g_crossLog);
    return rc;
}
