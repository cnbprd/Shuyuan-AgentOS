/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_I_LINGZHONG_SERVICE_H
#define SHUYUAN_LINGZHONG_I_LINGZHONG_SERVICE_H

#include "iremote_broker.h"
#include "shuyuan_common.h"
#include <string>

namespace OHOS {
namespace Shuyuan {

// 令终（任务闭环）SA ID，与 sa_profile/9904.json 的 name 字段严格一致。
constexpr int32_t LINGZHONG_SA_ID = 9904;

/**
 * 令终对外 IPC 接口。
 * 负责任务状态机收口、结果回写与终结；不修改任务目标，不重复编排协作过程。
 */
class ILingzhongService : public IRemoteBroker {
public:
    enum {
        ATTACH_TASK = 1,
        FINISH_TASK = 2,
        GET_FINAL_STATE = 3,
        GET_TASK_RESULT = 4,
        IS_READY = 5,
        TRANSITION_TASK = 6,
        GET_TASK_VERSION = 7,
    };

    /** 挂接一个任务实例，纳入闭环管理。 */
    virtual int32_t AttachTask(const std::string& taskId) = 0;

    /**
     * 收口任务并写入结果。
     * @param taskId 任务标识。
     * @param result 结果摘要。
     * @param finalState 输出：终态（done / closed / rejected）。
     */
    virtual int32_t FinishTask(const std::string& taskId, const std::string& result,
        std::string& finalState) = 0;

    /** 查询任务终态。 */
    virtual int32_t GetTaskFinalState(const std::string& taskId, std::string& state) = 0;

    /** 查询任务结果摘要（FinishTask 写入的 result）。 */
    virtual int32_t GetTaskResult(const std::string& taskId, std::string& result) = 0;

    /**
     * 结构化状态转移（新接口）。
     * @param expectedVersion CAS 版本；先用 GetTaskVersion 读取，冲突时重读重试。
     * @param targetState TaskState 的整数值（0..12）。
     * @param resultSummary 成功结果摘要（SUCCEEDED 必填，可为空字符串但 hasResult=true）。
     * @param errorCode 失败/拒绝/超时/死信错误码。
     * @param resourceReceipt 取消时的资源释放回执。
     * @param auditSeq 审计序号，0 表示尚无。
     * @param reconcileDeadlineEpoch UNKNOWN 的对账截止时间（epoch 秒），必须大于当前时间。
     * @param finalState 输出：规范状态名（如 SUCCEEDED）。
     */
    virtual int32_t TransitionTask(const std::string& taskId, int64_t expectedVersion,
        int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
        const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
        std::string& finalState) = 0;

    /** 查询任务当前版本，供 TransitionTask 做 CAS。 */
    virtual int32_t GetTaskVersion(const std::string& taskId, int64_t& version) = 0;

    /** 查询本层是否就绪（IPC 可响应）。进程启动 ≠ 服务就绪。 */
    virtual int32_t IsReady(bool& ready) = 0;

    DECLARE_INTERFACE_DESCRIPTOR(u"OHOS.shuyuan.ILingzhongService");
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_I_LINGZHONG_SERVICE_H
