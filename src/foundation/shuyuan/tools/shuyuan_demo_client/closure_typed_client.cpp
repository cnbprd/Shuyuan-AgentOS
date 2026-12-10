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

#include <cstdio>
#include <string>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        std::printf("[closure-typed] samgr unavailable\n");
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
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

    std::printf("[closure-typed] PASS task=%s version=%lld state=%s result=%s lingtai=%s\n",
        taskId.c_str(), static_cast<long long>(version), state.c_str(), result.c_str(),
        lingtaiState.c_str());
    return 0;
}
