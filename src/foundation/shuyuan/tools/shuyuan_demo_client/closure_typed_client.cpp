/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 令终结构化闭环客户端（类型化版本）。
 *
 * 与 shuyuan_closure_client 的区别：
 * - 旧接口 AttachTask/GetFinalState/GetTaskResult 走 LingzhongServiceProxy；
 * - 新接口 TransitionTask/GetTaskVersion 走 LingzhongClosureProxy（IPC 6/7）。
 *
 * 两条路径都不改变 ILingzhongService 的 vtable，因此可与旧客户端共存。
 */

#include "i_lingtai_service.h"
#include "i_lingzhong_service.h"
#include "lingtai_service_proxy.h"
#include "lingzhong_closure_proxy.h"
#include "lingzhong_service_proxy.h"
#include "shuyuan_task_closure.h"

#include "iservice_registry.h"

#include <chrono>
#include <cstdio>
#include <ctime>
#include <fcntl.h>
#include <string>
#include <thread>
#include <unistd.h>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    // 慢启动 QEMU 上 service 可能晚于客户端几秒 Publish，必须等而不是立即失败。
    for (int i = 0; i < 60; ++i) {
        auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
        if (samgr != nullptr) {
            auto remote = samgr->GetSystemAbility(saId);
            if (remote != nullptr) {
                return remote;
            }
        }
        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
    std::printf("[closure-typed] SA %d not reachable\n", saId);
    return nullptr;
}

int32_t Transition(LingzhongClosureProxy& closure, const std::string& taskId,
    int64_t expectedVersion, Closure::TaskState targetState, const std::string& resultSummary,
    std::string& finalState)
{
    return closure.TransitionTask(taskId, expectedVersion,
        static_cast<int32_t>(targetState), resultSummary, "", "", 0, 0, finalState);
}

} // namespace

int main()
{
    auto lingtaiRemote = GetRemote(LINGTAI_SA_ID);
    auto lingtai = iface_cast<ILingtaiService>(lingtaiRemote);
    if (lingtai == nullptr) {
        std::printf("[closure-typed] lingtai proxy null\n");
        return 10;
    }

    std::string taskId;
    if (lingtai->SubmitIntent("qemu typed closure intent", "qemu", taskId) != SHUYUAN_OK ||
        taskId.empty()) {
        std::printf("[closure-typed] SubmitIntent failed\n");
        return 11;
    }

    auto lingzhongRemote = GetRemote(LINGZHONG_SA_ID);
    auto lingzhong = iface_cast<ILingzhongService>(lingzhongRemote);
    LingzhongClosureProxy closure(lingzhongRemote);
    if (lingzhong == nullptr || !closure.IsValid()) {
        std::printf("[closure-typed] lingzhong proxy null\n");
        return 12;
    }

    if (lingzhong->AttachTask(taskId) != SHUYUAN_OK) {
        std::printf("[closure-typed] AttachTask failed\n");
        return 13;
    }

    // WAL 重启探针：固定 taskId 第一次创建到 EXECUTING，第二次启动应能读回。
    // marker 用于区分“首次创建”和“重启重放”；marker 在而任务不在，直接失败。
    const std::string persistTask = "qemu-wal-persist";
    const char* persistMarker = "/data/qemu_wal_probe.marker";
    const bool markerExists = access(persistMarker, F_OK) == 0;
    int64_t persistVersion = 0;
    const int32_t persistRet = closure.GetTaskVersion(persistTask, persistVersion);
    if (persistRet == SHUYUAN_ERR_NOT_FOUND) {
        if (markerExists) {
            std::printf("[closure-typed] WAL lost: marker exists but task missing\n");
            return 34;
        }
        if (lingzhong->AttachTask(persistTask) != SHUYUAN_OK ||
            closure.GetTaskVersion(persistTask, persistVersion) != SHUYUAN_OK) {
            std::printf("[closure-typed] WAL probe create failed\n");
            return 30;
        }
        std::string ignoredState;
        if (Transition(closure, persistTask, persistVersion, Closure::TaskState::PLANNING,
            "", ignoredState) != SHUYUAN_OK ||
            closure.GetTaskVersion(persistTask, persistVersion) != SHUYUAN_OK ||
            Transition(closure, persistTask, persistVersion, Closure::TaskState::EXECUTING,
            "", ignoredState) != SHUYUAN_OK) {
            std::printf("[closure-typed] WAL probe transition failed\n");
            return 31;
        }
        const int markerFd = open(persistMarker, O_CREAT | O_WRONLY, 0600);
        if (markerFd >= 0) {
            close(markerFd);
        }
        std::printf("[closure-typed] WAL probe created task=%s\n", persistTask.c_str());
    } else if (persistRet == SHUYUAN_OK) {
        if (!markerExists) {
            std::printf("[closure-typed] WAL probe task exists without marker\n");
            return 35;
        }
        std::string persistState;
        if (persistVersion != 4 ||
            lingzhong->GetTaskFinalState(persistTask, persistState) != SHUYUAN_OK ||
            persistState != "executing") {
            std::printf("[closure-typed] WAL replay mismatch version=%lld state=%s\n",
                static_cast<long long>(persistVersion), persistState.c_str());
            return 32;
        }
        std::printf("[closure-typed] WAL probe replayed task=%s version=%lld\n",
            persistTask.c_str(), static_cast<long long>(persistVersion));
    } else {
        std::printf("[closure-typed] WAL probe lookup failed: %d\n", persistRet);
        return 33;
    }

    // 资源 WAL 重启探针：首次创建任务并借 7 单位 gpu-mem 后退出；
    // 第二次启动同一 userdata，资源账本应从 resource.wal 重放该租约，再显式释放。
    const std::string resourceProbeTask = "qemu-resource-wal-persist";
    const char* resourceMarker = "/data/qemu_resource_wal_probe.marker";
    const bool resourceMarkerExists = access(resourceMarker, F_OK) == 0;
    int64_t resourceProbeVersion = 0;
    int64_t resourceProbeUnits = 0;
    const int32_t resourceProbeRet = closure.GetTaskVersion(resourceProbeTask, resourceProbeVersion);
    if (resourceProbeRet == SHUYUAN_ERR_NOT_FOUND) {
        if (resourceMarkerExists) {
            std::printf("[closure-typed] resource WAL lost: marker exists but task missing\n");
            return 47;
        }
        if (lingzhong->AttachTask(resourceProbeTask) != SHUYUAN_OK ||
            closure.AcquireResource(resourceProbeTask, "gpu-mem", 7, resourceProbeUnits) !=
            SHUYUAN_OK || resourceProbeUnits != 7) {
            std::printf("[closure-typed] resource WAL probe create failed: %lld\n",
                static_cast<long long>(resourceProbeUnits));
            return 48;
        }
        const int resourceMarkerFd = open(resourceMarker, O_CREAT | O_WRONLY, 0600);
        if (resourceMarkerFd >= 0) {
            close(resourceMarkerFd);
        }
        std::printf("[closure-typed] resource WAL probe created task=%s units=%lld\n",
            resourceProbeTask.c_str(), static_cast<long long>(resourceProbeUnits));
    } else if (resourceProbeRet == SHUYUAN_OK) {
        if (!resourceMarkerExists) {
            std::printf("[closure-typed] resource WAL probe task exists without marker\n");
            return 49;
        }
        if (closure.GetResourceUnits(resourceProbeTask, resourceProbeUnits) != SHUYUAN_OK ||
            resourceProbeUnits != 7) {
            std::printf("[closure-typed] resource WAL replay mismatch units=%lld\n",
                static_cast<long long>(resourceProbeUnits));
            return 50;
        }
        std::string resourceProbeReceipt;
        if (closure.ReleaseResource(resourceProbeTask, "gpu-mem", 7, resourceProbeReceipt) !=
            SHUYUAN_OK || resourceProbeReceipt.empty() ||
            closure.GetResourceUnits(resourceProbeTask, resourceProbeUnits) != SHUYUAN_OK ||
            resourceProbeUnits != 0) {
            std::printf("[closure-typed] resource WAL replay release failed: %lld\n",
                static_cast<long long>(resourceProbeUnits));
            return 51;
        }
        std::printf("[closure-typed] resource WAL probe replayed task=%s version=%lld\n",
            resourceProbeTask.c_str(), static_cast<long long>(resourceProbeVersion));
    } else {
        std::printf("[closure-typed] resource WAL probe lookup failed: %d\n", resourceProbeRet);
        return 52;
    }

    int64_t version = 0;
    if (closure.GetTaskVersion(taskId, version) != SHUYUAN_OK || version != 2) {
        std::printf("[closure-typed] version after attach=%lld\n",
            static_cast<long long>(version));
        return 14;
    }

    const Closure::TaskState steps[] = {
        Closure::TaskState::PLANNING,
        Closure::TaskState::EXECUTING,
        Closure::TaskState::VERIFYING,
        Closure::TaskState::SUCCEEDED,
    };
    int64_t resourceUnits = 0;
    if (closure.AcquireResource(taskId, "gpu-mem", 16, resourceUnits) != SHUYUAN_OK ||
        resourceUnits != 16) {
        std::printf("[closure-typed] AcquireResource failed: %lld\n",
            static_cast<long long>(resourceUnits));
        return 36;
    }
    const char* names[] = { "PLANNING", "EXECUTING", "VERIFYING", "SUCCEEDED" };
    for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); ++i) {
        std::string finalState;
        const std::string result = (steps[i] == Closure::TaskState::SUCCEEDED)
            ? "qemu typed closure result" : "";
        const int32_t ret = Transition(closure, taskId, version, steps[i], result, finalState);
        if (ret != SHUYUAN_OK) {
            std::printf("[closure-typed] Transition %s failed: %d\n", names[i], ret);
            return 15;
        }
        if (closure.GetTaskVersion(taskId, version) != SHUYUAN_OK) {
            std::printf("[closure-typed] GetTaskVersion after %s failed\n", names[i]);
            return 16;
        }
        std::printf("[closure-typed] %s -> %s version=%lld\n", names[i], finalState.c_str(),
            static_cast<long long>(version));
    }

    if (version != 6) {
        std::printf("[closure-typed] unexpected final version=%lld\n",
            static_cast<long long>(version));
        return 17;
    }

    std::string state;
    std::string result;
    if (lingzhong->GetTaskFinalState(taskId, state) != SHUYUAN_OK || state != "done") {
        std::printf("[closure-typed] final state check failed: %s\n", state.c_str());
        return 18;
    }
    if (lingzhong->GetTaskResult(taskId, result) != SHUYUAN_OK ||
        result != "qemu typed closure result") {
        std::printf("[closure-typed] result check failed: %s\n", result.c_str());
        return 19;
    }

    std::string ignored;
    const int32_t stale = closure.TransitionTask(taskId, 2,
        static_cast<int32_t>(Closure::TaskState::SUCCEEDED), "stale result", "", "", 0, 0,
        ignored);
    if (stale != SHUYUAN_ERR_CONFLICT) {
        std::printf("[closure-typed] stale CAS expected CONFLICT, got %d\n", stale);
        return 20;
    }
    const int32_t idempotent = closure.TransitionTask(taskId, 6,
        static_cast<int32_t>(Closure::TaskState::SUCCEEDED), "qemu typed closure result", "",
        "", 0, 0, ignored);
    if (idempotent != SHUYUAN_OK) {
        std::printf("[closure-typed] same-terminal idempotent failed: %d\n", idempotent);
        return 21;
    }

    std::string lingtaiState;
    if (lingtai->GetTaskStatus(taskId, lingtaiState) != SHUYUAN_OK || lingtaiState != "done") {
        std::printf("[closure-typed] lingtai status check failed: %s\n", lingtaiState.c_str());
        return 22;
    }
    if (closure.GetResourceUnits(taskId, resourceUnits) != SHUYUAN_OK || resourceUnits != 0) {
        std::printf("[closure-typed] terminal resource not released: %lld\n",
            static_cast<long long>(resourceUnits));
        return 37;
    }
    int64_t lateUnits = 0;
    if (closure.AcquireResource(taskId, "gpu-mem", 1, lateUnits) != SHUYUAN_ERR_STATE_INVALID) {
        std::printf("[closure-typed] terminal task accepted new resource lease\n");
        return 46;
    }

    // TTL 运行验证：把新任务截止时间压到 1 秒，服务扫描线程应主动收口到 expired。
    std::string ttlTask;
    if (lingtai->SubmitIntent("qemu typed ttl intent", "qemu", ttlTask) != SHUYUAN_OK ||
        lingzhong->AttachTask(ttlTask) != SHUYUAN_OK) {
        std::printf("[closure-typed] ttl task setup failed\n");
        return 23;
    }
    const int64_t ttlDeadline = static_cast<int64_t>(std::time(nullptr)) + 1;
    if (closure.AcquireResource(ttlTask, "cpu-core", 4, resourceUnits) != SHUYUAN_OK ||
        resourceUnits != 4) {
        std::printf("[closure-typed] ttl AcquireResource failed\n");
        return 38;
    }
    std::string resourceReceipt;
    if (closure.ReleaseResource(ttlTask, "cpu-core", 4, resourceReceipt) != SHUYUAN_OK ||
        resourceReceipt.empty()) {
        std::printf("[closure-typed] ReleaseResource failed\n");
        return 39;
    }
    if (closure.GetResourceUnits(ttlTask, resourceUnits) != SHUYUAN_OK || resourceUnits != 0) {
        std::printf("[closure-typed] released resource still held: %lld\n",
            static_cast<long long>(resourceUnits));
        return 40;
    }
    if (closure.SetTaskDeadline(ttlTask, ttlDeadline) != SHUYUAN_OK) {
        std::printf("[closure-typed] SetTaskDeadline failed\n");
        return 24;
    }
    std::string ttlState;
    bool ttlExpired = false;
    for (int i = 0; i < 6; ++i) {
        sleep(1);
        if (lingzhong->GetTaskFinalState(ttlTask, ttlState) == SHUYUAN_OK &&
            ttlState == "expired") {
            ttlExpired = true;
            break;
        }
    }
    if (!ttlExpired) {
        std::printf("[closure-typed] ttl task not expired, last=%s\n", ttlState.c_str());
        return 25;
    }

    // TTL 到期时仍持有资源：扫描线程清退任务的同时必须 ReleaseAll，不能留下孤儿租约。
    std::string ttlHoldTask;
    if (lingtai->SubmitIntent("qemu typed ttl hold intent", "qemu", ttlHoldTask) != SHUYUAN_OK ||
        lingzhong->AttachTask(ttlHoldTask) != SHUYUAN_OK) {
        std::printf("[closure-typed] ttl hold task setup failed\n");
        return 41;
    }
    if (closure.AcquireResource(ttlHoldTask, "gpu-mem", 8, resourceUnits) != SHUYUAN_OK ||
        resourceUnits != 8) {
        std::printf("[closure-typed] ttl hold AcquireResource failed\n");
        return 42;
    }
    if (closure.SetTaskDeadline(ttlHoldTask, static_cast<int64_t>(std::time(nullptr)) + 1) !=
        SHUYUAN_OK) {
        std::printf("[closure-typed] ttl hold SetTaskDeadline failed\n");
        return 43;
    }
    std::string ttlHoldState;
    bool ttlHoldExpired = false;
    for (int i = 0; i < 6; ++i) {
        sleep(1);
        if (lingzhong->GetTaskFinalState(ttlHoldTask, ttlHoldState) == SHUYUAN_OK &&
            ttlHoldState == "expired") {
            ttlHoldExpired = true;
            break;
        }
    }
    if (!ttlHoldExpired) {
        std::printf("[closure-typed] ttl hold task not expired, last=%s\n", ttlHoldState.c_str());
        return 44;
    }
    if (closure.GetResourceUnits(ttlHoldTask, resourceUnits) != SHUYUAN_OK || resourceUnits != 0) {
        std::printf("[closure-typed] ttl expired but resource held: %lld\n",
            static_cast<long long>(resourceUnits));
        return 45;
    }

    // UNKNOWN 对账：对账截止时间 1 秒，扫描线程应把 UNKNOWN 收口为 FAILED。
    std::string unknownTask;
    if (lingtai->SubmitIntent("qemu typed unknown intent", "qemu", unknownTask) != SHUYUAN_OK ||
        lingzhong->AttachTask(unknownTask) != SHUYUAN_OK) {
        std::printf("[closure-typed] unknown task setup failed\n");
        return 26;
    }
    int64_t unknownVersion = 0;
    if (closure.GetTaskVersion(unknownTask, unknownVersion) != SHUYUAN_OK) {
        std::printf("[closure-typed] unknown task version failed\n");
        return 27;
    }
    const int64_t reconcileDeadline = static_cast<int64_t>(std::time(nullptr)) + 1;
    std::string unknownState;
    if (closure.TransitionTask(unknownTask, unknownVersion,
        static_cast<int32_t>(Closure::TaskState::UNKNOWN), "", "", "", 0, reconcileDeadline,
        unknownState) != SHUYUAN_OK) {
        std::printf("[closure-typed] transition to UNKNOWN failed\n");
        return 28;
    }
    bool reconciled = false;
    for (int i = 0; i < 6; ++i) {
        sleep(1);
        if (lingzhong->GetTaskFinalState(unknownTask, unknownState) == SHUYUAN_OK &&
            unknownState == "failed") {
            reconciled = true;
            break;
        }
    }
    if (!reconciled) {
        std::printf("[closure-typed] UNKNOWN not reconciled, last=%s\n", unknownState.c_str());
        return 29;
    }

    std::printf("[closure-typed] PASS task=%s version=%lld state=%s result=%s lingtai=%s "
        "ttl=%s unknown=%s\n", taskId.c_str(), static_cast<long long>(version), state.c_str(),
        result.c_str(), lingtaiState.c_str(), ttlState.c_str(), unknownState.c_str());
    return 0;
}
