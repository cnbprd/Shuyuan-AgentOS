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
     *         非属主且非特权返回 SHUYUAN_ERR_PERMISSION_DENIED。
     */
    virtual int32_t DispatchPlan(const std::string& planId, const std::string& steps,
        std::string& collabId) = 0;

    /** 查询协作实例状态（dispatched / running / done / failed）。 */
    virtual int32_t GetCollabStatus(const std::string& collabId, std::string& status) = 0;

    /** 查询本层是否就绪（IPC 可响应）。进程启动 ≠ 服务就绪。 */
    virtual int32_t IsReady(bool& ready) = 0;

    DECLARE_INTERFACE_DESCRIPTOR(u"OHOS.shuyuan.IHemingService");
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_HEMING_I_HEMING_SERVICE_H
