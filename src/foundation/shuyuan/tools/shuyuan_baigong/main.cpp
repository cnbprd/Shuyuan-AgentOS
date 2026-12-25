/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 百工（Baigong）· 首个受治理能力执行器
 *
 * 这一版只实现一个能力：`file.read`。它不是“读文件工具”，而是把一次真实
 * 文件读取放进枢元的治理链：
 *   灵台立案 -> 知止结构化授权 -> 和鸣派发 -> 百工执行 -> 令终收口。
 *
 * 关键边界：
 *   - 知止的 AuthorizeToolCall 把 taskId/action/resource/argsDigest/dataLabel
 *     一起绑定进审批效果摘要；路径、标签或参数摘要任一变化，凭证失效。
 *   - 百工执行前先向灵台校验“本任务确实派发给了本协作实例”（`VerifyDispatch`），
 *     再向知止校验授权。顺序不能反：反了就等于“只要凭证有效，派发可跳过”，
 *     和鸣那一段会被架空。未派发、错 collabId、已收口一律在执行前拒绝。
 *   - 百工执行前按真实参数重算 argsDigest；审批凭证不能把 shell.exec 升级。
 *   - 文件读取限制在 /data/shuyuan/baigong/ 下：dirfd 锚定、逐级 openat O_NOFOLLOW（CR-038）、普通文件、<=64 KiB。
 *   - 回执包含路径、字节数、内容 SHA-256，交给令终写入 resultSummary。
 *
 * `--probe` 是镜像内自检：root 建任务、派发、审批、执行、收口，并跑四组
 * 负向（无审批、重放、错配、shell.exec 伪装 file.read）。它证明的是治理链
 * 与执行器闭环；本探针的 root 自批不能写成“多用户审批已完成”。`file.read`
 * 的跨 UID 审批人分离由 `shuyuan_status --structured-approver-*` 覆盖；
 * CR-010 覆盖的是 dispatch/finish/attach/deadline/transition，不是本能力。
 */

#include "i_lingtai_service.h"
#include "i_jingzhi_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里。
#include "lingtai_service_proxy.h"
#include "jingzhi_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "lingzhong_closure_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "shuyuan_common.h"
#include "shuyuan_resource_policy.h"
#include "shuyuan_security.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <algorithm>
#include <chrono>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>
#include <thread>
#include <utility>
#include <vector>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

constexpr const char *kBaigongDir = "/data/shuyuan/baigong";
constexpr const char *kBaigongParent = "/data/shuyuan";
constexpr const char *kBaigongLeaf = "baigong";
constexpr const char *kPublicPath = "/data/shuyuan/baigong/public.txt";
constexpr const char *kPrivatePath = "/data/shuyuan/baigong/private.txt";
constexpr const char *kResultLogLeaf = "result.log";
constexpr size_t kMaxReadBytes = 64 * 1024;
constexpr int kConnectSeconds = 90;

FILE *g_log = nullptr;
int g_failed = 0;

void Log(const char *fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    if (g_log != nullptr) {
        std::vfprintf(g_log, fmt, args);
        std::fprintf(g_log, "\n");
        std::fflush(g_log);
    }
    va_end(args);
    va_start(args, fmt);
    std::vfprintf(stdout, fmt, args);
    va_end(args);
    std::fprintf(stdout, "\n");
    std::fflush(stdout);
}

void Check(const char *name, bool ok, const std::string &detail = "")
{
    Log("[shuyuan-baigong] %s=%s%s%s", name, ok ? "ok" : "FAIL",
        detail.empty() ? "" : " ", detail.c_str());
    if (!ok) {
        ++g_failed;
    }
}

template<typename T>
sptr<T> WaitSa(int32_t saId, const char *label)
{
    for (int i = 0; i < kConnectSeconds; ++i) {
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
    Log("[shuyuan-baigong] %s %d not reachable", label, saId);
    return nullptr;
}

struct LayerSet {
    sptr<ILingtaiService> lingtai;
    sptr<IJingzhiService> jingzhi;
    sptr<IHemingService> heming;
    sptr<ILingzhongService> lingzhong;
};

LayerSet g_layers;

bool WaitAllLayers()
{
    g_layers.lingtai = WaitSa<ILingtaiService>(LINGTAI_SA_ID, "lingtai");
    g_layers.jingzhi = WaitSa<IJingzhiService>(JINGZHI_SA_ID, "jingzhi");
    g_layers.heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    g_layers.lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    if (g_layers.lingtai == nullptr || g_layers.jingzhi == nullptr ||
        g_layers.heming == nullptr || g_layers.lingzhong == nullptr) {
        return false;
    }
    // Publish 与 OnStart 置 ready 之间存在窗口；只查一次会在慢启动 QEMU 上误判。
    for (int i = 0; i < 60; ++i) {
        bool ready = false;
        if (g_layers.lingtai->IsReady(ready) == SHUYUAN_OK && ready &&
            g_layers.jingzhi->IsReady(ready) == SHUYUAN_OK && ready &&
            g_layers.heming->IsReady(ready) == SHUYUAN_OK && ready &&
            g_layers.lingzhong->IsReady(ready) == SHUYUAN_OK && ready) {
            return true;
        }
        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
    return false;
}

std::string ArgsDigest(const std::string &path, int32_t label)
{
    return "sha256:" + Security::Sha256Hex(
        "path=" + path + "|mode=read|label=" + std::to_string(label));
}

// CR-038：读取与写入一律改为 dirfd 锚定 + openat 逐级 O_NOFOLLOW，不再把
// 字符串路径直接交给 open()/fopen()。设备上 /data/shuyuan 由 init 预建为
// 0775 system:system（shuyuan_token_init.cfg），system(1000) 可以在其中
// 预建/替换 baigong 目录或预放符号链接；所以：
//   - /data/shuyuan 只要求是真实目录（O_DIRECTORY|O_NOFOLLOW 打开）；
//   - /data/shuyuan/baigong 必须是 root 属主、组/其他不可写的真实目录；
//   - baigong 下逐级 openat(O_DIRECTORY|O_NOFOLLOW)，末级 openat(O_NOFOLLOW)
//     并 fstat 只认 root 属主的普通文件；写入只走同一 dirfd 下的 O_NOFOLLOW。
int OpenBaigongDir(bool create)
{
    int parent = open(kBaigongParent, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (parent < 0) {
        return -1;
    }
    struct stat pst {};
    if (fstat(parent, &pst) != 0 || !S_ISDIR(pst.st_mode)) {
        close(parent);
        return -1;
    }
    if (create && mkdirat(parent, kBaigongLeaf, 0755) != 0 && errno != EEXIST) {
        close(parent);
        return -1;
    }
    int dir = openat(parent, kBaigongLeaf, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    close(parent);
    if (dir < 0) {
        return -1;
    }
    struct stat st {};
    if (fstat(dir, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != 0 ||
        (st.st_mode & (S_IWGRP | S_IWOTH)) != 0) {
        close(dir);
        return -1;
    }
    return dir;
}

int OpenBaigongFileForWrite(int dirfd, const char *leaf)
{
    int fd = openat(dirfd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0) {
        return -1;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != 0) {
        close(fd);
        return -1;
    }
    (void)fchmod(fd, 0644);
    return fd;
}

bool WriteAll(int fd, const std::string &data)
{
    size_t done = 0;
    while (done < data.size()) {
        ssize_t n = write(fd, data.data() + done, data.size() - done);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            return false;
        }
        done += static_cast<size_t>(n);
    }
    return true;
}

bool WriteFixture(int dirfd, const char *name, const std::string &body)
{
    int fd = OpenBaigongFileForWrite(dirfd, name);
    if (fd < 0) {
        return false;
    }
    const bool ok = WriteAll(fd, body);
    close(fd);
    return ok;
}

bool EnsureFixtures()
{
    if (mkdir(kBaigongParent, 0755) != 0 && errno != EEXIST) {
        return false;
    }
    int dirfd = OpenBaigongDir(true);
    if (dirfd < 0) {
        return false;
    }
    const std::string publicContent = "shuyuan public fixture\n";
    const std::string privateContent = "shuyuan private fixture: 7f9c2a1d\n";
    const bool ok = WriteFixture(dirfd, "public.txt", publicContent) &&
        WriteFixture(dirfd, "private.txt", privateContent);
    close(dirfd);
    return ok;
}

void OpenResultLog()
{
    int dirfd = OpenBaigongDir(true);
    if (dirfd < 0) {
        return;
    }
    int fd = OpenBaigongFileForWrite(dirfd, kResultLogLeaf);
    close(dirfd);
    if (fd < 0) {
        return;
    }
    g_log = ::fdopen(fd, "w");
    if (g_log == nullptr) {
        close(fd);
    }
}

bool ReadFile(const std::string &path, std::string &content, std::string &digest)
{
    content.clear();
    digest.clear();
    const std::string root = std::string(kBaigongDir) + "/";
    if (path.rfind(root, 0) != 0 || path.find("..") != std::string::npos ||
        path.find('\0') != std::string::npos) {
        return false;
    }
    int dir = OpenBaigongDir(false);
    if (dir < 0) {
        return false;
    }
    std::string rest = path.substr(root.size());
    for (;;) {
        const size_t slash = rest.find('/');
        const std::string part = (slash == std::string::npos) ? rest : rest.substr(0, slash);
        if (part.empty() || part == "." || part == "..") {
            close(dir);
            return false;
        }
        if (slash == std::string::npos) {
            break;
        }
        int next = openat(dir, part.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        close(dir);
        dir = -1;
        if (next < 0) {
            return false;
        }
        struct stat dst {};
        if (fstat(next, &dst) != 0 || !S_ISDIR(dst.st_mode) || dst.st_uid != 0 ||
            (dst.st_mode & (S_IWGRP | S_IWOTH)) != 0) {
            close(next);
            return false;
        }
        dir = next;
        rest = rest.substr(slash + 1);
        if (rest.empty()) {
            close(dir);
            return false;
        }
    }
    int fd = openat(dir, rest.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    close(dir);
    if (fd < 0) {
        return false;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
        static_cast<size_t>(st.st_size) > kMaxReadBytes || st.st_uid != 0) {
        close(fd);
        return false;
    }
    content.resize(static_cast<size_t>(st.st_size));
    size_t done = 0;
    while (done < content.size()) {
        ssize_t n = read(fd, content.data() + done, content.size() - done);
        if (n < 0 && errno == EINTR) {
            continue;
        }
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

int32_t Authorize(const std::string &taskId, const std::string &action,
    const std::string &path, const std::string &argsDigest, int32_t label,
    const std::string &approvalId, int32_t &verdict, std::string &issued,
    std::string &effect, std::string &reason)
{
    return g_layers.jingzhi->AuthorizeToolCall("baigong", taskId, action, path,
        argsDigest, label, approvalId, verdict, issued, effect, reason);
}

// 一次受治理读取的完整出口。stage 记下失败发生在哪一段，便于证据里定位：
// 1=派发归属 2=知止授权 3=真实读取。
struct ExecOutcome {
    int32_t stage = 0;
    int32_t verdict = VERDICT_DENY;
    std::string issuedApprovalId;
    std::string effectDigest;
    std::string content;
    std::string digest;
    std::string reason;
};

int32_t ExecuteRead(const std::string &taskId, const std::string &collabId,
    const std::string &path, int32_t label, const std::string &approvalId, ExecOutcome &out)
{
    out = ExecOutcome();
    // 第一道闸：这段任务是否真的派发给了这个 collab。先于知止，保证“审批凭证
    // 有效”不能替代“派发成立”；同时保证错 collab 的尝试不会消耗掉凭证。
    const int32_t dispatchRet = g_layers.lingtai->VerifyDispatch(taskId, collabId);
    if (dispatchRet != SHUYUAN_OK) {
        out.stage = 1;
        out.reason = "verify_dispatch=" + std::to_string(dispatchRet);
        return dispatchRet;
    }
    // 第二道闸：知止结构化授权。摘要按真实参数重算，凭证不可错配、不可升级。
    const std::string argsDigest = ArgsDigest(path, label);
    const int32_t authRet = Authorize(taskId, "file.read", path, argsDigest, label, approvalId,
        out.verdict, out.issuedApprovalId, out.effectDigest, out.reason);
    if (authRet != SHUYUAN_OK || out.verdict != VERDICT_ALLOW) {
        out.stage = 2;
        return authRet != SHUYUAN_OK ? authRet : SHUYUAN_ERR_PERMISSION_DENIED;
    }
    // 第三道闸：真实读取（路径前缀、O_NOFOLLOW、普通文件、大小上限在 ReadFile 内）。
    if (!ReadFile(path, out.content, out.digest)) {
        out.stage = 3;
        out.reason = "read failed";
        return SHUYUAN_ERR_IO;
    }
    return SHUYUAN_OK;
}

bool PrepareTask(std::string &taskId, std::string &collabId)
{
    taskId.clear();
    collabId.clear();
    if (g_layers.lingtai->SubmitIntent("baigong file.read governed capability",
        "baigong-probe", taskId) != SHUYUAN_OK || taskId.empty()) {
        return false;
    }
    if (g_layers.lingzhong->AttachTask(taskId) != SHUYUAN_OK) {
        return false;
    }
    // 属主本人派发：和鸣的跨属主审批边界不在这里，本步只证明“派发链存在”。
    if (g_layers.heming->DispatchPlan(taskId, "baigong.file.read", collabId) != SHUYUAN_OK ||
        collabId.empty()) {
        return false;
    }
    return true;
}

int RunProbe()
{
    (void)mkdir(kBaigongParent, 0755);
    OpenResultLog();
    Log("[shuyuan-baigong] uid=%d probe start", static_cast<int>(getuid()));
    if (getuid() != 0) {
        Log("[shuyuan-baigong] root_required=FAIL uid must be 0 for this self-probe");
        return 1;
    }
    if (!EnsureFixtures()) {
        Log("[shuyuan-baigong] fixture_setup=FAIL");
        return 1;
    }
    if (!WaitAllLayers()) {
        Check("baigong_sa_ready", false, "five layers not ready");
        Log("[shuyuan-baigong] result=FAIL");
        return 1;
    }
    Check("baigong_sa_ready", true);

    // 0) 审计链启动态：全新设备的 seq 从 0 开始；如果上一轮落盘的 audit.log 被回放，
    // 这里读到的就是上次的最后一条 seq。它同时说明“加载 + 校验”这一步没把链判死
    // （判死会让桥进入 faulty，后面所有授权一律 DENY，本探针会直接失败）。
    std::string bootTail;
    long long bootSeq = -1;
    const int32_t bootTailRet = g_layers.jingzhi->GetAuditTail(1, bootTail);
    if (bootTailRet == SHUYUAN_OK && !bootTail.empty()) {
        bootSeq = std::strtoll(bootTail.c_str(), nullptr, 10);
    }
    Log("[shuyuan-baigong] audit_boot_seq=%lld tail=%s", bootSeq, bootTail.c_str());
    // 首启空链是合法状态：没有记录就没有 tail。CR-022 实测暴露了旧断言
    // `bootSeq >= 0` 的时序竞态——同镜像两次启动，谁先写第一条审计记录取决于
    // 客户端启动顺序，先到的探针会看到空链而误判。这里只断言“尾读接口可用”；
    // 链是否健康由后续授权能否 ALLOW（而不是被 faulty 一律 DENY）来证明。
    Check("baigong_audit_boot_read", bootTailRet == SHUYUAN_OK,
        "ret=" + std::to_string(bootTailRet) + " seq=" + std::to_string(bootSeq));

    std::string taskId;
    std::string collabId;
    if (!PrepareTask(taskId, collabId)) {
        Check("baigong_task_chain", false, "create/attach/dispatch failed");
        Log("[shuyuan-baigong] result=FAIL");
        return 1;
    }
    Check("baigong_task_chain", true, "task=" + taskId + " collab=" + collabId);

    int32_t verdict = VERDICT_DENY;
    std::string issued;
    std::string effect;
    std::string reason;

    // 1) 公开文件：派发归属通过后策略直接放行，且不签发凭证。
    ExecOutcome publicOutcome;
    const int32_t publicRet = ExecuteRead(taskId, collabId, kPublicPath, 0, "", publicOutcome);
    Check("baigong_public_read_allow",
        publicRet == SHUYUAN_OK && publicOutcome.verdict == VERDICT_ALLOW &&
        publicOutcome.issuedApprovalId.empty() && !publicOutcome.content.empty(),
        "ret=" + std::to_string(publicRet) + " v=" + std::to_string(publicOutcome.verdict) +
        " bytes=" + std::to_string(publicOutcome.content.size()) + " " + publicOutcome.digest +
        " reason=" + publicOutcome.reason);

    // 1b) 未派发的任务不可执行：这是“和鸣派发”那一段是否真的承重的直接证据。
    // 只立案 + 挂接、不派发，读公开文件也必须在第一道闸被拒。
    std::string orphanTask;
    const bool orphanPrepared =
        g_layers.lingtai->SubmitIntent("baigong undispatched probe", "baigong-probe", orphanTask) ==
            SHUYUAN_OK && !orphanTask.empty() &&
        g_layers.lingzhong->AttachTask(orphanTask) == SHUYUAN_OK;
    ExecOutcome orphanOutcome;
    const int32_t orphanRet = orphanPrepared ?
        ExecuteRead(orphanTask, "C-orphan-probe", kPublicPath, 0, "", orphanOutcome) :
        SHUYUAN_ERR_IPC;
    Check("baigong_undispatched_execute_denied",
        orphanPrepared && orphanRet == SHUYUAN_ERR_STATE_INVALID && orphanOutcome.stage == 1 &&
        orphanOutcome.content.empty(),
        "task=" + orphanTask + " ret=" + std::to_string(orphanRet) +
        " stage=" + std::to_string(orphanOutcome.stage));

    // 2) 私有文件：进入审批，拿到绑定精确效果的凭证。
    const std::string privateArgs = ArgsDigest(kPrivatePath, 2);
    issued.clear();
    effect.clear();
    if (Authorize(taskId, "file.read", kPrivatePath, privateArgs, 2, "", verdict, issued,
        effect, reason) != SHUYUAN_OK || verdict != VERDICT_PENDING || issued.empty()) {
        Check("baigong_private_request_pending", false, reason);
        Log("[shuyuan-baigong] result=FAIL");
        return 1;
    }
    const std::string approvalId = issued;
    Check("baigong_private_request_pending", true, "approval=" + approvalId);

    // 3) 未确认不能执行。
    int32_t unconfirmed = VERDICT_DENY;
    if (Authorize(taskId, "file.read", kPrivatePath, privateArgs, 2, approvalId, unconfirmed,
        issued, effect, reason) != SHUYUAN_OK || unconfirmed != VERDICT_PENDING) {
        Check("baigong_unconfirmed_pending", false, reason);
    } else {
        Check("baigong_unconfirmed_pending", true);
    }

    // 4) root 确认；本探针是单进程自检，审批人分离见 CR-010。
    const int32_t approveRet = g_layers.jingzhi->Approve(approvalId, reason);
    Check("baigong_approve_ok", approveRet == SHUYUAN_OK, "ret=" + std::to_string(approveRet));

    // 5) 错 collabId 先撞第一道闸：必须拒绝，而且不能把刚批准的凭证消耗掉。
    // 随后用正确的 collabId 执行成功，这两条合起来才证明“先校验派发、再消费凭证”
    // 的顺序是真的，而不是文档里的一句话。
    ExecOutcome wrongOutcome;
    const int32_t wrongRet = ExecuteRead(taskId, "C-baigong-wrong", kPrivatePath, 2,
        approvalId, wrongOutcome);
    Check("baigong_wrong_collab_denied",
        wrongRet == SHUYUAN_ERR_STATE_INVALID && wrongOutcome.stage == 1 &&
        wrongOutcome.content.empty() && wrongOutcome.verdict == VERDICT_DENY,
        "ret=" + std::to_string(wrongRet) + " stage=" + std::to_string(wrongOutcome.stage));

    // 6) 持凭证执行：派发归属通过 → 策略放行 → 读取真实文件并生成回执。
    ExecOutcome privateOutcome;
    const int32_t privateRet = ExecuteRead(taskId, collabId, kPrivatePath, 2, approvalId,
        privateOutcome);
    if (privateRet != SHUYUAN_OK || privateOutcome.content.empty()) {
        Check("baigong_execute_allow", false,
            "ret=" + std::to_string(privateRet) + " stage=" +
            std::to_string(privateOutcome.stage) + " " + privateOutcome.reason);
        Log("[shuyuan-baigong] result=FAIL");
        return 1;
    }
    const std::string content = privateOutcome.content;
    const std::string digest = privateOutcome.digest;
    const std::string receipt = "baigong:file.read task=" + taskId + " collab=" + collabId +
        " path=" + kPrivatePath + " bytes=" + std::to_string(content.size()) + " " + digest +
        " approval=" + approvalId;
    Check("baigong_execute_allow", true, "bytes=" + std::to_string(content.size()) +
        " " + digest);
    Check("baigong_receipt_digest", digest.rfind("sha256:", 0) == 0 && digest.size() == 71);

    // 7) 令终收口，结果摘要写回执。
    std::string finalState;
    const int32_t finishRet = g_layers.lingzhong->FinishTask(taskId, receipt, finalState);
    Check("baigong_finish_done", finishRet == SHUYUAN_OK && finalState == "done",
        "ret=" + std::to_string(finishRet) + " state=" + finalState);

    // CR-021 起 `done` 是终态，不能再被拉回 `pending_approval`。后续三条负向
    // （无凭证仍 PENDING、摘要错配、伪装）需要一条**新任务**，否则测的就不是
    // 审批语义，而是“终态能不能复活”。
    std::string negTask;
    std::string negCollab;
    const bool negPrepared = PrepareTask(negTask, negCollab);
    Check("baigong_negative_task_prepared", negPrepared && !negTask.empty(),
        "task=" + negTask);

    // CR-024 之后令终以 root 运行，持久化字符串必须有上界（CR-025）。
    // 结果摘要会原样进 TaskRecord 与 WAL，这里用**尚未收口**的 negTask 验证：
    // 失败必须发生在写账本之前，否则后面的审批负向会改测“终态复活”。
    std::string oversizeState;
    const std::string oversizeResult(64 * 1024 + 1, 'x');
    const int32_t oversizeResultRet =
        g_layers.lingzhong->FinishTask(negTask, oversizeResult, oversizeState);
    Check("baigong_result_oversize_denied",
        negPrepared && oversizeResultRet == SHUYUAN_ERR_INVALID_PARAM && oversizeState.empty(),
        "ret=" + std::to_string(oversizeResultRet));

    // CR-026：资源租约的单位数与条数上界。仍用尚未收口的 negTask，
    // 超限申请必须在插入租约表之前失败，不留下空节点。
    // 资源接口在 ILingzhongClosure 上，`ILingzhongService` 没有这个成员。
    LingzhongClosureProxy closure(g_layers.lingzhong->AsObject());
    int64_t probeUnits = -1;
    const int32_t unitsProbeRet = closure.AcquireResource(
        negTask, "cpu-core", LingzhongResource::kMaxUnitsPerLease + 1, probeUnits);
    Check("baigong_units_oversize_denied",
        negPrepared && unitsProbeRet == SHUYUAN_ERR_INVALID_PARAM && probeUnits == -1,
        "ret=" + std::to_string(unitsProbeRet));

    // 32 条新租约后第 33 条必须 -6；若超限申请留下空节点，会提前到 31 拒绝。
    int32_t leaseQuotaRet = SHUYUAN_OK;
    int32_t leaseDeniedAt = -1;
    for (int32_t i = 0; i <= static_cast<int32_t>(LingzhongResource::kMaxLeasesPerTask); ++i) {
        int64_t unitsOut = -1;
        const int32_t acquireRet = closure.AcquireResource(
            negTask, "lease-" + std::to_string(i), 1, unitsOut);
        if (acquireRet != SHUYUAN_OK) {
            leaseQuotaRet = acquireRet;
            leaseDeniedAt = i;
            break;
        }
    }
    Check("baigong_task_lease_quota_denied",
        negPrepared && leaseQuotaRet == SHUYUAN_ERR_CONFLICT &&
            leaseDeniedAt == static_cast<int32_t>(LingzhongResource::kMaxLeasesPerTask),
        "ret=" + std::to_string(leaseQuotaRet) + " at=" + std::to_string(leaseDeniedAt));

    // 8) 负向：同一 task 再申请私有读，空凭证仍只能是 PENDING，不能直接放行。
    int32_t noApproval = VERDICT_DENY;
    if (!negPrepared || Authorize(negTask, "file.read", kPrivatePath, privateArgs, 2, "", noApproval, issued,
        effect, reason) != SHUYUAN_OK || noApproval != VERDICT_PENDING) {
        Check("baigong_no_approval_pending", false, reason);
    } else {
        Check("baigong_no_approval_pending", true);
    }

    // 9) 负向：已消费凭证重放。
    int32_t replay = VERDICT_DENY;
    if (Authorize(taskId, "file.read", kPrivatePath, privateArgs, 2, approvalId, replay,
        issued, effect, reason) != SHUYUAN_OK || replay != VERDICT_DENY) {
        Check("baigong_replay_denied", false, reason);
    } else {
        Check("baigong_replay_denied", true);
    }

    // 10) 负向：shell.exec 是策略硬拒绝，审批不能升级。
    int32_t shell = VERDICT_DENY;
    if (Authorize(taskId, "shell.exec", "rm -rf /data/shuyuan", "sha256:" +
        Security::Sha256Hex("cmd=rm -rf /data/shuyuan"), 0, "", shell, issued, effect,
        reason) != SHUYUAN_OK || shell != VERDICT_DENY) {
        Check("baigong_shell_denied", false, reason);
    } else {
        Check("baigong_shell_denied", true);
    }

    // 11) 负向：错配。为 A 路径申请并批准，执行时换成 B 路径摘要。
    const std::string pathB = "/data/shuyuan/baigong/other.txt";
    const std::string argsB = ArgsDigest(pathB, 2);
    issued.clear();
    effect.clear();
    if (!negPrepared || Authorize(negTask, "file.read", kPrivatePath, privateArgs, 2, "", verdict, issued,
        effect, reason) != SHUYUAN_OK || verdict != VERDICT_PENDING || issued.empty()) {
        Check("baigong_mismatch_denied", false, "second approval request failed");
    } else {
        const std::string mismatchApproval = issued;
        g_layers.jingzhi->Approve(mismatchApproval, reason);
        int32_t mismatch = VERDICT_DENY;
        if (Authorize(negTask, "file.read", kPrivatePath, argsB, 2, mismatchApproval, mismatch,
            issued, effect, reason) != SHUYUAN_OK || mismatch != VERDICT_DENY) {
            Check("baigong_mismatch_denied", false, reason);
        } else {
            Check("baigong_mismatch_denied", true);
        }
    }

    // 12) 负向：伪装。请求头写 file.read，argsDigest 却绑定 shell 参数；
    // 执行时按真实 file.read 参数重算，效果摘要必须不匹配。
    const std::string disguisedArgs = "sha256:" + Security::Sha256Hex(
        "shell.exec:rm -rf /data/shuyuan");
    issued.clear();
    effect.clear();
    if (!negPrepared || Authorize(negTask, "file.read", kPrivatePath, disguisedArgs, 2, "", verdict, issued,
        effect, reason) != SHUYUAN_OK || verdict != VERDICT_PENDING || issued.empty()) {
        Check("baigong_disguise_denied", false, "disguise approval request failed");
    } else {
        const std::string disguiseApproval = issued;
        g_layers.jingzhi->Approve(disguiseApproval, reason);
        int32_t disguise = VERDICT_DENY;
        if (Authorize(negTask, "file.read", kPrivatePath, privateArgs, 2, disguiseApproval,
            disguise, issued, effect, reason) != SHUYUAN_OK || disguise != VERDICT_DENY) {
            Check("baigong_disguise_denied", false, reason);
        } else {
            Check("baigong_disguise_denied", true);
        }
    }

    // 12b) CR-022：凭证 TTL 必须能在设备上被证伪。默认 300 秒装不进一次 QEMU
    // 前台运行（单次约 285 秒），于是先把此后签发的窗口压到 5 秒，签发后等 6 秒
    // 再消费；结果必须是 `approval expired`，而不是 `unknown approval id`——
    // 后者说明凭证只是被清掉了，审计里分不清“过期重放”和“凭空伪造”。
    std::string ttlTask;
    std::string ttlCollab;
    const bool ttlPrepared = PrepareTask(ttlTask, ttlCollab);
    const int32_t ttlSetRet = g_layers.jingzhi->ConfigureApprovalTtl(5);
    Check("baigong_ttl_configured", ttlPrepared && ttlSetRet == SHUYUAN_OK,
        "ret=" + std::to_string(ttlSetRet) + " task=" + ttlTask);

    issued.clear();
    effect.clear();
    int32_t ttlVerdict = VERDICT_DENY;
    const bool ttlIssued = ttlPrepared && ttlSetRet == SHUYUAN_OK &&
        Authorize(ttlTask, "file.read", kPrivatePath, privateArgs, 2, "", ttlVerdict, issued,
            effect, reason) == SHUYUAN_OK &&
        ttlVerdict == VERDICT_PENDING && !issued.empty();
    Check("baigong_ttl_issued", ttlIssued,
        "verdict=" + std::to_string(ttlVerdict) + " reason=" + reason);

    if (ttlIssued) {
        const std::string ttlApproval = issued;
        ::sleep(6);
        int32_t expiredVerdict = VERDICT_ALLOW;
        std::string expiredIssued;
        std::string expiredEffect;
        std::string expiredReason;
        const int32_t expiredRet = Authorize(ttlTask, "file.read", kPrivatePath, privateArgs, 2,
            ttlApproval, expiredVerdict, expiredIssued, expiredEffect, expiredReason);
        Check("baigong_ttl_expired",
            expiredRet == SHUYUAN_OK && expiredVerdict == VERDICT_DENY &&
            expiredReason == "approval expired",
            "ret=" + std::to_string(expiredRet) + " v=" + std::to_string(expiredVerdict) +
            " reason=" + expiredReason);
    } else {
        Check("baigong_ttl_expired", false, "approval was not issued");
    }

    // 12c) 恢复默认窗口：TTL 是配置项，不是一次性开关。恢复失败会让后续所有
    // 审批请求都挤在 5 秒里，必须在同一轮里证明恢复动作真的生效。
    const int32_t ttlRestoreRet = g_layers.jingzhi->ConfigureApprovalTtl(300);
    Check("baigong_ttl_restored", ttlRestoreRet == SHUYUAN_OK,
        "ret=" + std::to_string(ttlRestoreRet));

    // 13) 审计入口：把本次探针摘要写入知止审计链（结构化授权本身已逐条入链）。
    const int32_t auditRet = g_layers.jingzhi->Audit("baigong probe task=" + taskId +
        " result=" + std::string(g_failed == 0 ? "PASS" : "FAIL"));
    Check("baigong_audit", auditRet == SHUYUAN_OK, "ret=" + std::to_string(auditRet));

    // 13b) 审计盖章：root 读回尾部，必须看到服务端按内核 UID 盖的章，
    // 且本条记录就是刚才那次写入（原文里有本任务的 taskId）。
    std::string auditTail;
    const int32_t tailRet = g_layers.jingzhi->GetAuditTail(8, auditTail);
    const std::string expectStamp = "uid:" + std::to_string(getuid()) + " pid:";
    const bool stampOk = tailRet == SHUYUAN_OK && !auditTail.empty() &&
        auditTail.find(expectStamp) != std::string::npos &&
        auditTail.rfind("baigong probe task=" + taskId) != std::string::npos;
    Check("baigong_audit_stamped", stampOk, "ret=" + std::to_string(tailRet) +
        " lines=" + std::to_string(std::count(auditTail.begin(), auditTail.end(), '\n') + 1));

    // 13c) 分道：CR-020 起 root(0) / system(1000) / 非特权各一条道。
    // 本条探针以 root 运行，记录必须落在 root 道；system 与 untrusted 各自物理分开，
    // 任何一条道的洪水轮转都删不到别的道的证据。
    const char *expectLane = getuid() == 0 ? "root" : (getuid() == 1000 ? "system" : "untrusted");
    const std::string laneMark = std::string(" ") + expectLane + " ";
    const bool laneOk = tailRet == SHUYUAN_OK &&
        auditTail.find(laneMark) != std::string::npos;
    Check("baigong_audit_lane_routed", laneOk, tailRet == SHUYUAN_OK ?
        std::string("lane=") + expectLane : "ret=" + std::to_string(tailRet));

    Log("[shuyuan-baigong] audit_tail=%s", auditTail.c_str());

    Log("[shuyuan-baigong] task=%s collab=%s uid=%d failed=%d", taskId.c_str(),
        collabId.c_str(), static_cast<int>(getuid()), g_failed);
    Log("[shuyuan-baigong] result=%s", g_failed == 0 ? "PASS" : "FAIL");
    if (g_log != nullptr) {
        std::fclose(g_log);
        g_log = nullptr;
    }
    sync();
    return g_failed == 0 ? 0 : 1;
}

} // namespace

int main(int argc, char **argv)
{
    // init 服务以无参数方式拉起，默认执行自检；手动调试可显式传 --probe。
    if (argc == 1 || (argc > 1 && std::strcmp(argv[1], "--probe") == 0)) {
        return RunProbe();
    }
    std::printf("usage: %s [--probe]\n", argv[0]);
    return 2;
}
