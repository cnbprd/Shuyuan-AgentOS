/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGTAI_SERVICE_H
#define SHUYUAN_LINGTAI_SERVICE_H

#include "lingtai_service_stub.h"
#include "lingtai_capacity.h"
#include "system_ability.h"
#include <cstdint>
#include <map>
#include <mutex>
#include <string>

namespace OHOS {
namespace Shuyuan {

/**
 * 灵台服务实现类：继承 SystemAbility 与 Stub。
 * 第一版为内存态注册表与任务表，不做持久化、不做推理循环；
 * 推理由外部 Agent 运行时进程承载，灵台只负责路由、登记与状态收口。
 */
class LingtaiService : public SystemAbility, public LingtaiServiceStub {
    DECLARE_SYSTEM_ABILITY(LingtaiService);

public:
    explicit LingtaiService(int32_t saId, bool runOnCreate);
    ~LingtaiService() override = default;

    void OnStart() override;
    void OnStop() override;

    int32_t RegisterAgent(const std::string& name, const std::string& capabilities,
        std::string& agentId) override;
    int32_t UnregisterAgent(const std::string& agentId) override;
    int32_t SubmitIntent(const std::string& intent, const std::string& contextRef,
        std::string& taskId) override;
    int32_t GetTaskStatus(const std::string& taskId, std::string& status) override;
    int32_t UpdateTaskStatus(const std::string& taskId, const std::string& status) override;
    int32_t GetTaskOwner(const std::string& taskId, int32_t& ownerUid) override;
    int32_t IsReady(bool& ready) override;
    int32_t GetBootStatus(std::string& status) override;
    int32_t BeginDispatch(const std::string& taskId, const std::string& collabId) override;
    int32_t AbortDispatch(const std::string& taskId, const std::string& collabId) override;
    int32_t VerifyDispatch(const std::string& taskId, const std::string& collabId) override;

private:
    // 判断是否为不可再派发的终态。终态任务不允许被预占派发。
    static bool IsTerminalStatus(const std::string& status);
    // 回收最旧的终态任务；ownerUid < 0 表示全表任选。返回是否真的回收了一条。
    bool EvictOldestTerminalLocked(int32_t ownerUid);

    struct TaskRecord {
        std::string status;
        int32_t ownerUid = -1;
        // 派发预占：记录本轮派发绑定的协作实例，以及预占前的状态，便于事务回滚。
        std::string dispatchCollab;
        std::string statusBeforeDispatch;
        // 插入序：任务表回收终态记录时按它挑“最旧”，不依赖 taskId 字典序。
        uint64_t seq = 0;
    };

    struct AgentRecord {
        std::string name;
        std::string capabilities;
        int32_t ownerUid = -1;
    };

    std::mutex mutex_;
    std::map<std::string, AgentRecord> agentRegistry_;  // agentId -> 名称/能力/属主
    std::map<std::string, TaskRecord> taskStatus_;     // taskId -> 状态 + 属主
    int32_t agentSeq_ = 0;
    int32_t taskSeq_ = 0;
    uint64_t taskOrderSeq_ = 0;
    LingtaiCapacity::TaskCapacityLimits capacityLimits_;
    LingtaiCapacity::AgentCapacityLimits agentLimits_;
    bool ready_ = false;
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGTAI_SERVICE_H
