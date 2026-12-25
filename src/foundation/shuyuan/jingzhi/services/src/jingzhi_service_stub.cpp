/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "jingzhi_service_stub.h"
#include "message_parcel.h"
#include "message_option.h"

namespace OHOS {
namespace Shuyuan {

int32_t JingzhiServiceStub::OnRemoteRequest(uint32_t code, MessageParcel& data,
    MessageParcel& reply, MessageOption& option)
{
    if (data.ReadInterfaceToken() != GetDescriptor()) {
        return SHUYUAN_ERR_IPC;
    }

    switch (code) {
        case PRE_AUTHORIZE: {
            std::string subject = data.ReadString();
            std::string action = data.ReadString();
            int32_t verdict = VERDICT_ALLOW;
            std::string reason;
            int32_t err = PreAuthorize(subject, action, verdict, reason);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(verdict);
                reply.WriteString(reason);
            }
            return SHUYUAN_OK;
        }
        case REQUEST_APPROVAL: {
            std::string subject = data.ReadString();
            std::string action = data.ReadString();
            int32_t verdict = VERDICT_DENY;
            std::string approvalId;
            std::string effectDigest;
            std::string reason;
            int32_t err = RequestApproval(subject, action, verdict, approvalId, effectDigest, reason);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(verdict);
                reply.WriteString(approvalId);
                reply.WriteString(effectDigest);
                reply.WriteString(reason);
            }
            return SHUYUAN_OK;
        }
        case APPROVE: {
            std::string approvalId = data.ReadString();
            std::string reason;
            int32_t err = Approve(approvalId, reason);
            reply.WriteInt32(err);
            reply.WriteString(reason);
            return SHUYUAN_OK;
        }
        case PRE_AUTHORIZE_WITH_APPROVAL: {
            std::string subject = data.ReadString();
            std::string action = data.ReadString();
            std::string approvalId = data.ReadString();
            int32_t verdict = VERDICT_DENY;
            std::string reason;
            int32_t err = PreAuthorizeWithApproval(subject, action, approvalId, verdict, reason);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(verdict);
                reply.WriteString(reason);
            }
            return SHUYUAN_OK;
        }
        case AUDIT: {
            std::string record = data.ReadString();
            int32_t err = Audit(record);
            reply.WriteInt32(err);
            return SHUYUAN_OK;
        }
        case IS_READY: {
            bool ready = false;
            int32_t err = IsReady(ready);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(ready ? 1 : 0);
            }
            return SHUYUAN_OK;
        }
        case AUTHORIZE_TOOL_CALL: {
            std::string subject = data.ReadString();
            std::string taskId = data.ReadString();
            std::string action = data.ReadString();
            std::string resource = data.ReadString();
            std::string argsDigest = data.ReadString();
            int32_t dataLabel = data.ReadInt32();
            std::string approvalId = data.ReadString();
            int32_t verdict = VERDICT_DENY;
            std::string issuedApprovalId;
            std::string effectDigest;
            std::string reason;
            int32_t err = AuthorizeToolCall(subject, taskId, action, resource, argsDigest,
                dataLabel, approvalId, verdict, issuedApprovalId, effectDigest, reason);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(verdict);
                reply.WriteString(issuedApprovalId);
                reply.WriteString(effectDigest);
                reply.WriteString(reason);
            }
            return SHUYUAN_OK;
        }
        case GET_AUDIT_TAIL: {
            int32_t limit = data.ReadInt32();
            std::string lines;
            int32_t err = GetAuditTail(limit, lines);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(lines);
            }
            return SHUYUAN_OK;
        }
        case CONFIGURE_APPROVAL_TTL: {
            const int32_t seconds = data.ReadInt32();
            reply.WriteInt32(ConfigureApprovalTtl(seconds));
            return SHUYUAN_OK;
        }
        case GET_APPROVAL_INFO: {
            const std::string approvalId = data.ReadString();
            int32_t state = APPROVAL_INFO_NOT_FOUND;
            int32_t requesterUid = -1;
            int32_t dataLabel = -1;
            std::string subject;
            std::string action;
            std::string taskId;
            std::string resource;
            std::string argsDigest;
            std::string reason;
            int32_t err = GetApprovalInfo(approvalId, state, requesterUid, dataLabel, subject,
                action, taskId, resource, argsDigest, reason);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt32(state);
                reply.WriteInt32(requesterUid);
                reply.WriteInt32(dataLabel);
                reply.WriteString(subject);
                reply.WriteString(action);
                reply.WriteString(taskId);
                reply.WriteString(resource);
                reply.WriteString(argsDigest);
                reply.WriteString(reason);
            }
            return SHUYUAN_OK;
        }
        default:
            return IPCObjectStub::OnRemoteRequest(code, data, reply, option);
    }
}

} // namespace Shuyuan
} // namespace OHOS
