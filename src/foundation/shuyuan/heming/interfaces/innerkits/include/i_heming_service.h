/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_HEMING_I_HEMING_SERVICE_H
#define SHUYUAN_HEMING_I_HEMING_SERVICE_H

#include "iremote_broker.h"
#include "shuyuan_common.h"
#include <cstddef>
#include <string>

namespace OHOS {
namespace Shuyuan {

// 和鸣（协作机制）SA ID，与 sa_profile/9903.json 的 name 字段严格一致。
constexpr int32_t HEMING_SA_ID = 9903;

// steps 是第一阶段兼容字段：只做边界校验和长度记录，不持久化、不执行。
// 上限用于阻止调用方把无界大块文本塞进 IPC；超限直接拒绝，不静默丢弃。
constexpr size_t HEMING_MAX_PLAN_STEPS_BYTES = 64 * 1024;
// planId 即灵台任务 ID（令终侧入参上界同为 128 B）；approvalId 由敬止签发（apr_ + 16 hex）。
// 两者都会进入 HiLog 与敬止的 subject/action 串，必须先设上界再使用。
constexpr size_t HEMING_MAX_PLAN_ID_BYTES = 128;
constexpr size_t HEMING_MAX_APPROVAL_ID_BYTES = 128;

/**
 * 和鸣对外 IPC 接口。
 * 按灵台规划完成多 Agent / Skill 编排与消息中转；不持有业务规则与审批权。
 */
class IHemingService : public IRemoteBroker {
public:
    enum {
        DISPATCH_PLAN = 1,
        GET_COLLAB_STATUS = 2,
        IS_READY = 3,
        DISPATCH_PLAN_WITH_APPROVAL = 4,
    };

    /**
     * 下发协作规划。
     * 第一版 planId 必须对应灵台已登记的任务；和鸣向灵台查属主后，
     * 仅允许任务属主或特权身份（root / system）下发，查不到任务即拒绝。
     * steps 当前是兼容字段：只校验长度并记录，不持久化、不执行；超过
     * HEMING_MAX_PLAN_STEPS_BYTES 直接返回 SHUYUAN_ERR_INVALID_PARAM。
     * @param planId 灵台任务标识（当前与规划标识同值）。
     * @param steps 协作步骤描述（第一版仅做边界校验，后续结构化）。
     * @param collabId 输出：和鸣侧协作实例标识。
     * @return SHUYUAN_OK 成功；steps 超限返回 SHUYUAN_ERR_INVALID_PARAM；
     *         任务不存在返回 SHUYUAN_ERR_NOT_FOUND；
     *         非属主且非特权返回 SHUYUAN_ERR_PERMISSION_DENIED；
     *         planId 超长返回 SHUYUAN_ERR_INVALID_PARAM。
     */
    virtual int32_t DispatchPlan(const std::string& planId, const std::string& steps,
        std::string& collabId) = 0;

    /**
     * 查询协作实例状态（dispatched / running / done / failed）。
     * 只允许任务属主或 root / system 查询；不存在与无权返回同一个 -2。
     * 记录表上限 4096 条，满时淘汰最早记录（之后查询旧 ID 返回 -2）。
     */
    virtual int32_t GetCollabStatus(const std::string& collabId, std::string& status) = 0;

    /** 查询本层是否就绪（IPC 可响应）。进程启动 ≠ 服务就绪。 */
    virtual int32_t IsReady(bool& ready) = 0;

    /**
     * 带审批凭证的派发（CR-005 放行通道）。
     * 只对“特权身份跨属主”生效：属主本人仍走 DispatchPlan；非特权跨属主仍直接拒绝。
     * 服务侧以 subject=`uid:<callerUid>`、action=`dispatch:<planId>` 向敬止(9905)
     * 调用 PreAuthorizeWithApproval，凭证必须由同一主体/动作申请并经 root 确认。
     * 追加在接口末尾：不打乱既有虚表槽位。
     * @return SHUYUAN_OK 成功；其余同 DispatchPlan，另加凭证不通过返回
     *         SHUYUAN_ERR_PERMISSION_DENIED；approvalId 超长返回 SHUYUAN_ERR_INVALID_PARAM。
     */
    virtual int32_t DispatchPlanWithApproval(const std::string& planId, const std::string& steps,
        const std::string& approvalId, std::string& collabId) = 0;

    DECLARE_INTERFACE_DESCRIPTOR(u"OHOS.shuyuan.IHemingService");
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_HEMING_I_HEMING_SERVICE_H
