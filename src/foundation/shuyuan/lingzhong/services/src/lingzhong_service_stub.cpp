/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "lingzhong_service_stub.h"
#include "message_parcel.h"
#include "message_option.h"

namespace OHOS {
namespace Shuyuan {

int32_t LingzhongServiceStub::OnRemoteRequest(uint32_t code, MessageParcel& data,
    MessageParcel& reply, MessageOption& option)
{
    if (data.ReadInterfaceToken() != GetDescriptor()) {
        return SHUYUAN_ERR_IPC;
    }

    switch (code) {
        case ATTACH_TASK: {
            std::string taskId = data.ReadString();
            int32_t err = AttachTask(taskId);
            reply.WriteInt32(err);
            return SHUYUAN_OK;
        }
        case FINISH_TASK: {
            std::string taskId = data.ReadString();
            std::string result = data.ReadString();
            std::string finalState;
            int32_t err = FinishTask(taskId, result, finalState);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(finalState);
            }
            return SHUYUAN_OK;
        }
        case FINISH_TASK_WITH_APPROVAL: {
            std::string taskId = data.ReadString();
            std::string result = data.ReadString();
            std::string approvalId = data.ReadString();
            std::string finalState;
            int32_t err = FinishTaskWithApproval(taskId, result, approvalId, finalState);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(finalState);
            }
            return SHUYUAN_OK;
        }
        case ATTACH_TASK_WITH_APPROVAL: {
            std::string taskId = data.ReadString();
            std::string approvalId = data.ReadString();
            int32_t err = AttachTaskWithApproval(taskId, approvalId);
            reply.WriteInt32(err);
            return SHUYUAN_OK;
        }
        case SET_TASK_DEADLINE_WITH_APPROVAL: {
            std::string taskId = data.ReadString();
            int64_t deadlineEpoch = data.ReadInt64();
            std::string approvalId = data.ReadString();
            int32_t err = SetTaskDeadlineWithApproval(taskId, deadlineEpoch, approvalId);
            reply.WriteInt32(err);
            return SHUYUAN_OK;
        }
        case TRANSITION_TASK_WITH_APPROVAL: {
            std::string taskId = data.ReadString();
            int64_t expectedVersion = data.ReadInt64();
            int32_t targetState = data.ReadInt32();
            std::string resultSummary = data.ReadString();
            std::string errorCode = data.ReadString();
            std::string resourceReceipt = data.ReadString();
            int64_t auditSeq = data.ReadInt64();
            int64_t reconcileDeadlineEpoch = data.ReadInt64();
            std::string approvalId = data.ReadString();
            std::string finalState;
            int32_t err = TransitionTaskWithApproval(taskId, expectedVersion, targetState,
                resultSummary, errorCode, resourceReceipt, auditSeq, reconcileDeadlineEpoch,
                approvalId, finalState);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(finalState);
            }
            return SHUYUAN_OK;
        }
        case GET_FINAL_STATE: {
            std::string taskId = data.ReadString();
            std::string state;
            int32_t err = GetTaskFinalState(taskId, state);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(state);
            }
            return SHUYUAN_OK;
        }
        case GET_TASK_RESULT: {
            std::string taskId = data.ReadString();
            std::string result;
            int32_t err = GetTaskResult(taskId, result);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(result);
            }
            return SHUYUAN_OK;
        }
        case TRANSITION_TASK: {
            std::string taskId = data.ReadString();
            int64_t expectedVersion = data.ReadInt64();
            int32_t targetState = data.ReadInt32();
            std::string resultSummary = data.ReadString();
            std::string errorCode = data.ReadString();
            std::string resourceReceipt = data.ReadString();
            int64_t auditSeq = data.ReadInt64();
            int64_t reconcileDeadlineEpoch = data.ReadInt64();
            std::string finalState;
            int32_t err = TransitionTask(taskId, expectedVersion, targetState, resultSummary,
                errorCode, resourceReceipt, auditSeq, reconcileDeadlineEpoch, finalState);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(finalState);
            }
            return SHUYUAN_OK;
        }
        case GET_TASK_VERSION: {
            std::string taskId = data.ReadString();
            int64_t version = 0;
            int32_t err = GetTaskVersion(taskId, version);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt64(version);
            }
            return SHUYUAN_OK;
        }
        case SET_TASK_DEADLINE: {
            std::string taskId = data.ReadString();
            int64_t deadlineEpoch = data.ReadInt64();
            int32_t err = SetTaskDeadline(taskId, deadlineEpoch);
            reply.WriteInt32(err);
            return SHUYUAN_OK;
        }
        case ACQUIRE_RESOURCE: {
            std::string taskId = data.ReadString();
            std::string resourceId = data.ReadString();
            int64_t units = data.ReadInt64();
            int64_t totalUnits = 0;
            int32_t err = AcquireResource(taskId, resourceId, units, totalUnits);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt64(totalUnits);
            }
            return SHUYUAN_OK;
        }
        case RELEASE_RESOURCE: {
            std::string taskId = data.ReadString();
            std::string resourceId = data.ReadString();
            int64_t units = data.ReadInt64();
            std::string receipt;
            int32_t err = ReleaseResource(taskId, resourceId, units, receipt);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteString(receipt);
            }
            return SHUYUAN_OK;
        }
        case GET_RESOURCE_UNITS: {
            std::string taskId = data.ReadString();
            int64_t units = 0;
            int32_t err = GetResourceUnits(taskId, units);
            reply.WriteInt32(err);
            if (err == SHUYUAN_OK) {
                reply.WriteInt64(units);
            }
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
        default:
            return IPCObjectStub::OnRemoteRequest(code, data, reply, option);
    }
}

} // namespace Shuyuan
} // namespace OHOS
