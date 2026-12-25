/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "jingzhi_service_proxy.h"
#include "message_parcel.h"
#include "message_option.h"

namespace OHOS {
namespace Shuyuan {

JingzhiServiceProxy::JingzhiServiceProxy(const sptr<IRemoteObject>& impl)
    : IRemoteProxy<IJingzhiService>(impl)
{
}

int32_t JingzhiServiceProxy::PreAuthorize(const std::string& subject, const std::string& action,
    int32_t& verdict, std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(subject);
    data.WriteString(action);

    int32_t error = Remote()->SendRequest(PRE_AUTHORIZE, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        verdict = reply.ReadInt32();
        reason = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::RequestApproval(const std::string& subject,
    const std::string& action, int32_t& verdict, std::string& approvalId,
    std::string& effectDigest, std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(subject);
    data.WriteString(action);

    int32_t error = Remote()->SendRequest(REQUEST_APPROVAL, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        verdict = reply.ReadInt32();
        approvalId = reply.ReadString();
        effectDigest = reply.ReadString();
        reason = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::Approve(const std::string& approvalId, std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(approvalId);

    int32_t error = Remote()->SendRequest(APPROVE, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        reason = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::PreAuthorizeWithApproval(const std::string& subject,
    const std::string& action, const std::string& approvalId, int32_t& verdict,
    std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(subject);
    data.WriteString(action);
    data.WriteString(approvalId);

    int32_t error = Remote()->SendRequest(PRE_AUTHORIZE_WITH_APPROVAL, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        verdict = reply.ReadInt32();
        reason = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::Audit(const std::string& record)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(record);

    int32_t error = Remote()->SendRequest(AUDIT, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    return reply.ReadInt32();
}

int32_t JingzhiServiceProxy::IsReady(bool& ready)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }

    int32_t error = Remote()->SendRequest(IS_READY, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        int32_t readyVal = reply.ReadInt32();
        ready = (readyVal != 0);
    }
    return err;
}

int32_t JingzhiServiceProxy::AuthorizeToolCall(const std::string& subject,
    const std::string& taskId, const std::string& action, const std::string& resource,
    const std::string& argsDigest, int32_t dataLabel, const std::string& approvalId,
    int32_t& verdict, std::string& issuedApprovalId, std::string& effectDigest,
    std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(subject);
    data.WriteString(taskId);
    data.WriteString(action);
    data.WriteString(resource);
    data.WriteString(argsDigest);
    data.WriteInt32(dataLabel);
    data.WriteString(approvalId);

    int32_t error = Remote()->SendRequest(AUTHORIZE_TOOL_CALL, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        verdict = reply.ReadInt32();
        issuedApprovalId = reply.ReadString();
        effectDigest = reply.ReadString();
        reason = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::GetAuditTail(int32_t limit, std::string& lines)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteInt32(limit);

    int32_t error = Remote()->SendRequest(GET_AUDIT_TAIL, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        lines = reply.ReadString();
    }
    return err;
}

int32_t JingzhiServiceProxy::ConfigureApprovalTtl(int32_t seconds)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteInt32(seconds);

    int32_t error = Remote()->SendRequest(CONFIGURE_APPROVAL_TTL, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    return reply.ReadInt32();
}

int32_t JingzhiServiceProxy::GetApprovalInfo(const std::string& approvalId, int32_t& state,
    int32_t& requesterUid, int32_t& dataLabel, std::string& subject, std::string& action,
    std::string& taskId, std::string& resource, std::string& argsDigest, std::string& reason)
{
    MessageParcel data;
    MessageParcel reply;
    MessageOption option;
    if (!data.WriteInterfaceToken(GetDescriptor())) {
        return SHUYUAN_ERR_IPC;
    }
    data.WriteString(approvalId);

    int32_t error = Remote()->SendRequest(GET_APPROVAL_INFO, data, reply, option);
    if (error != ERR_NONE) {
        return SHUYUAN_ERR_IPC;
    }
    int32_t err = reply.ReadInt32();
    if (err == SHUYUAN_OK) {
        state = reply.ReadInt32();
        requesterUid = reply.ReadInt32();
        dataLabel = reply.ReadInt32();
        subject = reply.ReadString();
        action = reply.ReadString();
        taskId = reply.ReadString();
        resource = reply.ReadString();
        argsDigest = reply.ReadString();
        reason = reply.ReadString();
    }
    return err;
}

} // namespace Shuyuan
} // namespace OHOS
