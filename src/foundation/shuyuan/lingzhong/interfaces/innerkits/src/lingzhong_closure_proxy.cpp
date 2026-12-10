/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "lingzhong_closure_proxy.h"

#include "i_lingzhong_service.h"
#include "message_option.h"
#include "message_parcel.h"

namespace OHOS {
namespace Shuyuan {

LingzhongClosureProxy::LingzhongClosureProxy(const sptr<IRemoteObject>& remote)
    : remote_(remote)
{
}

int32_t LingzhongClosureProxy::TransitionTask(const std::string& taskId,
    int64_t expectedVersion, int32_t targetState, const std::string& resultSummary,
    const std::string& errorCode, const std::string& resourceReceipt, int64_t auditSeq,
    int64_t reconcileDeadlineEpoch, std::string& finalState)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }

    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    data.WriteInt64(expectedVersion);
    data.WriteInt32(targetState);
    data.WriteString(resultSummary);
    data.WriteString(errorCode);
    data.WriteString(resourceReceipt);
    data.WriteInt64(auditSeq);
    data.WriteInt64(reconcileDeadlineEpoch);

    const int32_t ipc = remote_->SendRequest(ILingzhongService::TRANSITION_TASK,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    const int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        finalState = reply.ReadString();
    }
    return err;
}

int32_t LingzhongClosureProxy::GetTaskVersion(const std::string& taskId, int64_t& version)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }

    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);

    const int32_t ipc = remote_->SendRequest(ILingzhongService::GET_TASK_VERSION,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    const int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        version = reply.ReadInt64();
    }
    return err;
}

int32_t LingzhongClosureProxy::SetTaskDeadline(const std::string& taskId, int64_t deadlineEpoch)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }

    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    data.WriteInt64(deadlineEpoch);

    const int32_t ipc = remote_->SendRequest(ILingzhongService::SET_TASK_DEADLINE,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    return reply.ReadInt32();
}

int32_t LingzhongClosureProxy::AcquireResource(const std::string& taskId,
    const std::string& resourceId, int64_t units, int64_t& totalUnits)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    data.WriteString(resourceId);
    data.WriteInt64(units);
    const int32_t ipc = remote_->SendRequest(ILingzhongService::ACQUIRE_RESOURCE,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    const int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        totalUnits = reply.ReadInt64();
    }
    return err;
}

int32_t LingzhongClosureProxy::ReleaseResource(const std::string& taskId,
    const std::string& resourceId, int64_t units, std::string& receipt)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    data.WriteString(resourceId);
    data.WriteInt64(units);
    const int32_t ipc = remote_->SendRequest(ILingzhongService::RELEASE_RESOURCE,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    const int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        receipt = reply.ReadString();
    }
    return err;
}

int32_t LingzhongClosureProxy::GetResourceUnits(const std::string& taskId, int64_t& units)
{
    if (remote_ == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(ILingzhongService::GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(taskId);
    const int32_t ipc = remote_->SendRequest(ILingzhongService::GET_RESOURCE_UNITS,
        data, reply, option);
    if (ipc != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    const int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        units = reply.ReadInt64();
    }
    return err;
}

} // namespace Shuyuan
} // namespace OHOS
