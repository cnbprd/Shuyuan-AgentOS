/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 枢元智能体操作系统 · 五层 SA 状态查询工具（最小产品的可观测入口）
 *
 * 用途：不依赖 hidumper，直接通过 samgr 查询 9901–9905 是否存在，
 * 并调用各层 IsReady 输出稳定状态行，供 QEMU 串口测试或镜像内脚本使用。
 *
 * 为什么内置重试：TCG 下从 bootevent.samgr.ready 到五层注册完成的间隔实测
 * 在 2.7s–22s 之间浮动，任何固定 sleep 都会被慢启动轮冲垮。客户端自己轮询，
 * 才能在任意启动速度下给出稳定结论。超时由 SHUYUAN_STATUS_TIMEOUT 覆盖（默认 90s）。
 */

#include "i_lingtai_service.h"
#include "i_jingzhi_service.h"
#include "i_jianguan_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里。
#include "lingtai_service_proxy.h"
#include "jingzhi_service_proxy.h"
#include "jianguan_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
// D1070 / CR-043：运行日志按句柄写（O_NOFOLLOW + 属主/普通文件复核）。
#include "shuyuan_safe_file.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <thread>

// 定义在 guard_test.cpp：非特权身份下的授权/归属拒绝验证（`shuyuan_status --guard`）。
int RunShuyuanGuardChecks(int argc, char **argv);
// 定义在 approval_probe.cpp：root 审批 CLI（`--approval-probe` / `--approve <id>`）。
int RunShuyuanApprovalCli(int argc, char **argv);
// 定义在 cross_owner_probe.cpp：CR-005 跨属主探针
// （`--create-root-task` / `--cross-owner-probe`）。
int RunShuyuanCrossOwnerCli(int argc, char **argv);

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

bool g_allReady = true;
int g_present = 0;
int g_ready = 0;

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
}

template<typename Proxy>
void QueryLayer(int32_t saId, const char *name, bool verbose)
{
    auto proxy = iface_cast<Proxy>(GetRemote(saId));
    if (proxy == nullptr) {
        if (verbose) {
            std::printf("[shuyuan-status] sa=%d name=%s present=0 ready=0\n", saId, name);
        }
        g_allReady = false;
        return;
    }
    ++g_present;
    bool ready = false;
    auto ret = proxy->IsReady(ready);
    if (verbose) {
        std::printf("[shuyuan-status] sa=%d name=%s present=1 ready=%d ret=%d\n",
            saId, name, ready ? 1 : 0, static_cast<int>(ret));
    }
    if (ret != SHUYUAN_OK || !ready) {
        g_allReady = false;
        return;
    }
    ++g_ready;
}

// 返回 true 表示五层全部就绪；verbose 控制是否打印逐层明细。
bool QueryAll(bool verbose)
{
    g_allReady = true;
    g_present = 0;
    g_ready = 0;

    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        if (verbose) {
            std::printf("[shuyuan-status] samgr=unavailable\n");
        }
        g_allReady = false;
        return false;
    }
    if (verbose) {
        std::printf("[shuyuan-status] samgr=ready\n");
    }

    QueryLayer<ILingtaiService>(9901, "lingtai", verbose);
    QueryLayer<IJianguanService>(9902, "jianguan", verbose);
    QueryLayer<IHemingService>(9903, "heming", verbose);
    QueryLayer<ILingzhongService>(9904, "lingzhong", verbose);
    QueryLayer<IJingzhiService>(9905, "jingzhi", verbose);

    if (verbose) {
        std::printf("[shuyuan-status] summary=%s\n", g_allReady ? "5/5 ready" : "not ready");
    }
    return g_allReady;
}

int ReadTimeout()
{
    constexpr int kDefaultSec = 90;
    const char *env = std::getenv("SHUYUAN_STATUS_TIMEOUT");
    if (env == nullptr) {
        return kDefaultSec;
    }
    int v = std::atoi(env);
    return v > 0 ? v : kDefaultSec;
}

// P1：把一次运行结果追加到专用日志文件（目录由 init 创建并打 shuyuan_log_dir 标签）。
// 写失败不影响退出码——日志是旁路证据，不能反过来把验证结果改坏。
// D1070 / CR-043：/data/shuyuan 是 0775 system:system，system 可预置 status.log /
// guard.log 的符号链接；shuyuan_status 以 root 运行时旧 fopen("a") 会跟着链接把
// root 追加写引到任意文件（如 jingzhi/audit.log 伪造审计记录）。改用 O_NOFOLLOW +
// 属主 == euid + 普通文件句柄写：预置链接/他人文件时本次写失败，按旁路约定跳过。
int AppendRunLog(const char *name, int rc, int present, int ready)
{
    char path[128] = {0};
    int n = std::snprintf(path, sizeof(path), "/data/shuyuan/%s.log", name);
    if (n <= 0 || n >= static_cast<int>(sizeof(path))) {
        return -1;
    }
    FILE *fp = OpenOwnedRegularFile(path, false);
    if (fp == nullptr) {
        return -1;
    }
    std::fprintf(fp, "ts=%lld rc=%d present=%d ready=%d\n",
        static_cast<long long>(std::time(nullptr)), rc, present, ready);
    std::fclose(fp);
    return 0;
}

} // namespace

int main(int argc, char **argv)
{
    if (argc > 1 && std::strcmp(argv[1], "--guard") == 0) {
        const int rc = RunShuyuanGuardChecks(argc - 1, argv + 1);
        AppendRunLog("guard", rc, 0, 0);
        return rc;
    }
    if (argc > 1 && (std::strcmp(argv[1], "--approval-probe") == 0 ||
        std::strcmp(argv[1], "--approve") == 0)) {
        return RunShuyuanApprovalCli(argc - 1, argv + 1);
    }
    if (argc > 1 && (std::strcmp(argv[1], "--create-root-task") == 0 ||
        std::strcmp(argv[1], "--cross-owner-probe") == 0 ||
        std::strcmp(argv[1], "--request-cross-owner-approvals") == 0 ||
        std::strcmp(argv[1], "--approve-cross-owner") == 0 ||
        std::strcmp(argv[1], "--consume-cross-owner-approvals") == 0 ||
        std::strcmp(argv[1], "--ttl-expiry-probe") == 0 ||
        std::strcmp(argv[1], "--structured-approver-request") == 0 ||
        std::strcmp(argv[1], "--structured-approver-approve") == 0 ||
        std::strcmp(argv[1], "--structured-approver-consume") == 0)) {
        return RunShuyuanCrossOwnerCli(argc - 1, argv + 1);
    }
    const int timeoutSec = ReadTimeout();
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeoutSec);

    int attempt = 0;
    for (;;) {
        ++attempt;
        // 每次轮询只打一行进度，避免把串口刷满；成功或最后一轮才打明细。
        const bool lastChance = std::chrono::steady_clock::now() + std::chrono::seconds(2) >= deadline;
        if (QueryAll(lastChance)) {
            // 成功时补一份逐层明细，供冒烟脚本 grep。
            QueryAll(true);
            AppendRunLog("status", 0, g_present, g_ready);
            return 0;
        }
        std::printf("[shuyuan-status] attempt=%d present=%d/5 ready=%d/5\n", attempt, g_present, g_ready);
        if (lastChance) {
            break;
        }
        std::this_thread::sleep_for(std::chrono::seconds(2));
    }
    std::printf("[shuyuan-status] timeout after %ds\n", timeoutSec);
    QueryAll(true);
    AppendRunLog("status", 1, g_present, g_ready);
    return 1;
}
