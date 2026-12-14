/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 令终闭环运行验证客户端。
 *
 * 只走原始 IRemoteObject::SendRequest，不链接新版 liblingzhong_interfaces。
 * 这样可以单独验证服务端的新 TransitionTask/GetTaskVersion IPC，
 * 也避免把“接口库静态注册”问题和“服务状态机”问题混在一起。
 *
 * 链路：灵台 SubmitIntent -> 令终 AttachTask -> 逐步 TransitionTask
 *      -> SUCCEEDED -> 回读版本/终态/结果 -> 灵台 GetTaskStatus。
 */

#include "i_lingtai_service.h"
#include "i_lingzhong_service.h"
#include "shuyuan_task_closure.h"
#include "iservice_registry.h"
#include "message_parcel.h"
#include "message_option.h"

#include <chrono>
#include <cstdio>
#include <string>
#include <thread>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

constexpr char16_t LINGTAI_DESCRIPTOR[] = u"OHOS.shuyuan.ILingtaiService";
constexpr char16_t LINGZHONG_DESCRIPTOR[] = u"OHOS.shuyuan.ILingzhongService";

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        std::printf("[closure-test] samgr unavailable\n");
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
}

int32_t SendRaw(const sptr<IRemoteObject>& remote, uint32_t code,
    MessageParcel& data, MessageParcel& reply)
{
    if (remote == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    MessageOption option;
    const int32_t ipc = remote->SendRequest(code, data, reply, option);
    if (ipc != ERR_NONE) {
        std::printf("[closure-test] SendRequest code=%u ipc=%d\n", code, ipc);
        return SHUYUAN_ERR_IPC;
    }
    return reply.ReadInt32();
}

int32_t SubmitIntent(const sptr<IRemoteObject>& remote, const std::string& intent,
    const std::string& contextRef, std::string& taskId)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGTAI_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(intent);
    data.WriteString(contextRef);
    const int32_t err = SendRaw(remote, ILingtaiService::SUBMIT_INTENT, data, reply);
    if (err == SHUYUAN_OK) {
        taskId = reply.ReadString();
    }
    return err;
}

int32_t GetLingtaiStatus(const sptr<IRemoteObject>& remote, const std::string& taskId,
    std::string& status)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGTAI_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    const int32_t err = SendRaw(remote, ILingtaiService::GET_TASK_STATUS, data, reply);
    if (err == SHUYUAN_OK) {
        status = reply.ReadString();
    }
    return err;
}

int32_t GetVersion(const sptr<IRemoteObject>& remote, const std::string& taskId, int64_t& version)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGZHONG_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    const int32_t err = SendRaw(remote, ILingzhongService::GET_TASK_VERSION, data, reply);
    if (err == SHUYUAN_OK) {
        version = reply.ReadInt64();
    }
    return err;
}

int32_t Transition(const sptr<IRemoteObject>& remote, const std::string& taskId,
    int64_t expectedVersion, int32_t targetState, const std::string& resultSummary,
    std::string& finalState)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGZHONG_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    data.WriteInt64(expectedVersion);
    data.WriteInt32(targetState);
    data.WriteString(resultSummary);
    data.WriteString("");
    data.WriteString("");
    data.WriteInt64(0);
    data.WriteInt64(0);

    const int32_t err = SendRaw(remote, ILingzhongService::TRANSITION_TASK, data, reply);
    if (err == SHUYUAN_OK) {
        finalState = reply.ReadString();
    }
    return err;
}

int32_t GetFinalState(const sptr<IRemoteObject>& remote, const std::string& taskId,
    std::string& state)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGZHONG_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    const int32_t err = SendRaw(remote, ILingzhongService::GET_FINAL_STATE, data, reply);
    if (err == SHUYUAN_OK) {
        state = reply.ReadString();
    }
    return err;
}

int32_t GetResult(const sptr<IRemoteObject>& remote, const std::string& taskId,
    std::string& result)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGZHONG_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    const int32_t err = SendRaw(remote, ILingzhongService::GET_TASK_RESULT, data, reply);
    if (err == SHUYUAN_OK) {
        result = reply.ReadString();
    }
    return err;
}

int32_t Attach(const sptr<IRemoteObject>& remote, const std::string& taskId)
{
    MessageParcel data;
    MessageParcel reply;
    if (!data.WriteInterfaceToken(LINGZHONG_DESCRIPTOR)) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    return SendRaw(remote, ILingzhongService::ATTACH_TASK, data, reply);
}

} // namespace

int main()
{
    // SA 发现是启动竞态：init 并行拉起各进程，samgr 里还没注册好时 GetRemote 会返回 null。
    // 这里最多等 60 秒再判失败，否则会出现“源码没改、偶尔 exit 12”的假回归。
    auto waitRemote = [](int32_t saId) {
        for (int i = 0; i < 120; ++i) {
            auto remote = GetRemote(saId);
            if (remote != nullptr) {
                return remote;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
        }
        return sptr<IRemoteObject>(nullptr);
    };

    auto lingtai = waitRemote(LINGTAI_SA_ID);
    if (lingtai == nullptr) {
        std::printf("[closure-test] lingtai SA null\n");
        return 10;
    }

    std::string taskId;
    if (SubmitIntent(lingtai, "qemu closure intent", "qemu", taskId) != SHUYUAN_OK ||
        taskId.empty()) {
        std::printf("[closure-test] SubmitIntent failed\n");
        return 11;
    }
    std::printf("[closure-test] task created: %s\n", taskId.c_str());

    auto lingzhong = waitRemote(LINGZHONG_SA_ID);
    if (lingzhong == nullptr) {
        std::printf("[closure-test] lingzhong SA null\n");
        return 12;
    }
    // 服务端按 taskId 挂接；Attach 后版本应为 2。
    const int32_t attach = Attach(lingzhong, taskId);
    if (attach != SHUYUAN_OK) {
        std::printf("[closure-test] Attach failed: %d\n", attach);
        return 13;
    }

    int64_t version = 0;
    if (GetVersion(lingzhong, taskId, version) != SHUYUAN_OK || version != 2) {
        std::printf("[closure-test] GetTaskVersion after attach failed: %lld\n",
            static_cast<long long>(version));
        return 14;
    }
    std::printf("[closure-test] version after attach=%lld\n", static_cast<long long>(version));

    const struct {
        int32_t state;
        const char *name;
        const char *result;
    } steps[] = {
        { static_cast<int32_t>(Closure::TaskState::PLANNING), "PLANNING", "" },
        { static_cast<int32_t>(Closure::TaskState::EXECUTING), "EXECUTING", "" },
        { static_cast<int32_t>(Closure::TaskState::VERIFYING), "VERIFYING", "" },
        { static_cast<int32_t>(Closure::TaskState::SUCCEEDED), "SUCCEEDED", "qemu closure result" },
    };

    for (const auto& step : steps) {
        std::string finalState;
        const int32_t ret = Transition(lingzhong, taskId, version, step.state, step.result,
            finalState);
        if (ret != SHUYUAN_OK) {
            std::printf("[closure-test] Transition %s failed: %d\n", step.name, ret);
            return 15;
        }
        if (GetVersion(lingzhong, taskId, version) != SHUYUAN_OK) {
            std::printf("[closure-test] GetTaskVersion after %s failed\n", step.name);
            return 16;
        }
        std::printf("[closure-test] %s -> %s version=%lld\n", step.name, finalState.c_str(),
            static_cast<long long>(version));
    }

    if (version != 6) {
        std::printf("[closure-test] unexpected final version=%lld\n",
            static_cast<long long>(version));
        return 17;
    }

    std::string state;
    std::string result;
    if (GetFinalState(lingzhong, taskId, state) != SHUYUAN_OK || state != "done") {
        std::printf("[closure-test] final state check failed: %s\n", state.c_str());
        return 18;
    }
    if (GetResult(lingzhong, taskId, result) != SHUYUAN_OK || result != "qemu closure result") {
        std::printf("[closure-test] result check failed: %s\n", result.c_str());
        return 19;
    }

    // CAS 负例：旧版本不能覆盖终态；同版本同证据必须幂等。
    std::string ignored;
    const int32_t stale = Transition(lingzhong, taskId, 2,
        static_cast<int32_t>(Closure::TaskState::SUCCEEDED), "stale result", ignored);
    if (stale != SHUYUAN_ERR_CONFLICT) {
        std::printf("[closure-test] stale CAS expected CONFLICT, got %d\n", stale);
        return 20;
    }
    const int32_t idempotent = Transition(lingzhong, taskId, 6,
        static_cast<int32_t>(Closure::TaskState::SUCCEEDED), "qemu closure result", ignored);
    if (idempotent != SHUYUAN_OK) {
        std::printf("[closure-test] same-terminal idempotent failed: %d\n", idempotent);
        return 21;
    }

    std::string lingtaiState;
    if (GetLingtaiStatus(lingtai, taskId, lingtaiState) != SHUYUAN_OK || lingtaiState != "done") {
        std::printf("[closure-test] lingtai status check failed: %s\n", lingtaiState.c_str());
        return 22;
    }

    std::printf("[closure-test] PASS task=%s version=%lld state=%s result=%s lingtai=%s\n",
        taskId.c_str(), static_cast<long long>(version), state.c_str(), result.c_str(),
        lingtaiState.c_str());
    return 0;
}
