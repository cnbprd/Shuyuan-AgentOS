/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * CR-005 执行层收窄的跨 UID 探针（`shuyuan_status --create-root-task` / `--cross-owner-probe`）。
 *
 * 背景：`IsPrivilegedUid` 让 root/system 直接跳过属主校验，等于“特权身份可代任何人
 * 派发/收口且不留审批”。2026-12-13 在和鸣 `DispatchPlan` 与令终 `FinishTask` 上
 * 先 fail-closed：特权身份跨属主一律返回 `SHUYUAN_ERR_PERMISSION_DENIED`。
 *
 * 验证方式（两个 UID 分别跑）：
 *   1. root 跑 `--create-root-task`：建任务 T1（留给 system 越权）与 T2（自己收口），
 *      把 T1 写到 `/data/local/tmp/shuyuan_root_task.txt`，并断言 T2 收口成功；
 *   2. system 跑 `--cross-owner-probe`：读 T1，调和鸣 `DispatchPlan`、令终 `FinishTask`，
 *      两者都必须返回 `-4`。
 *
 * 边界：这只证明“特权跨属主被拒”。审批凭证（DispatchPlanWithApproval /
 * FinishTaskWithApproval）尚未实现，所以放行通道仍不存在；CR-005 未关闭。
 */

#include "i_lingtai_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里。
#include "lingtai_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "shuyuan_common.h"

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

constexpr const char *CROSS_OWNER_LOG = "/data/local/tmp/shuyuan_cross_owner.log";
constexpr const char *ROOT_TASK_FILE = "/data/local/tmp/shuyuan_root_task.txt";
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
{
    auto lingtai = WaitSa<ILingtaiService>(LINGTAI_SA_ID, "lingtai");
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
    std::FILE *file = std::fopen(ROOT_TASK_FILE, "w");
    if (file == nullptr) {
        CrossLog("[shuyuan-cross-owner] cannot write %s", ROOT_TASK_FILE);
        return 72;
    }
    std::fprintf(file, "%s\n", crossTask.c_str());
    std::fclose(file);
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

    CrossLog("[shuyuan-cross-owner] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 75;
}

/** system：对 root 的任务做跨属主派发/收口，二者都必须被拒。 */
int RunCrossOwnerProbe()
{
    std::FILE *file = std::fopen(ROOT_TASK_FILE, "r");
    if (file == nullptr) {
        CrossLog("[shuyuan-cross-owner] cannot read %s", ROOT_TASK_FILE);
        return 76;
    }
    char buffer[256] = {0};
    if (std::fgets(buffer, sizeof(buffer), file) == nullptr) {
        std::fclose(file);
        CrossLog("[shuyuan-cross-owner] empty %s", ROOT_TASK_FILE);
        return 77;
    }
    std::fclose(file);
    std::string taskId(buffer);
    while (!taskId.empty() && (taskId.back() == '\n' || taskId.back() == '\r')) {
        taskId.pop_back();
    }
    if (taskId.empty()) {
        return 77;
    }

    auto heming = WaitSa<IHemingService>(HEMING_SA_ID, "heming");
    auto lingzhong = WaitSa<ILingzhongService>(LINGZHONG_SA_ID, "lingzhong");
    if (heming == nullptr || lingzhong == nullptr) {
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

    CrossLog("[shuyuan-cross-owner] result=%s", g_crossFailed == 0 ? "PASS" : "FAIL");
    return g_crossFailed == 0 ? 0 : 81;
}

} // namespace

/**
 * `--create-root-task`：root 建任务，留给 system 越权。
 * `--cross-owner-probe`：system 对 root 任务做越权派发/收口，期望 `-4`。
 */
int RunShuyuanCrossOwnerCli(int argc, char **argv)
{
    std::string logPath = CROSS_OWNER_LOG;
    bool create = false;
    bool probe = false;
    // 与 --approval-probe 同理：调用方传 argv+1，模式标志在 argv[0]，必须从 0 扫。
    for (int i = 0; i < argc; ++i) {
        if (std::strcmp(argv[i], "--create-root-task") == 0) {
            create = true;
        } else if (std::strcmp(argv[i], "--cross-owner-probe") == 0) {
            probe = true;
        } else if (std::strcmp(argv[i], "--log") == 0 && i + 1 < argc) {
            logPath = argv[++i];
        }
    }
    if (create == probe) {
        std::fprintf(stderr,
            "usage: shuyuan_status --create-root-task | --cross-owner-probe [--log path]\n");
        return 82;
    }

    g_crossLog = std::fopen(logPath.c_str(), "a");
    if (g_crossLog == nullptr) {
        std::fprintf(stderr, "[shuyuan-cross-owner] cannot open log %s\n", logPath.c_str());
        return 83;
    }
    CrossLog("[shuyuan-cross-owner] uid=%d mode=%s", static_cast<int>(getuid()),
        create ? "create-root-task" : "cross-owner-probe");

    int rc = create ? RunCreateRootTask() : RunCrossOwnerProbe();
    std::fclose(g_crossLog);
    return rc;
}
