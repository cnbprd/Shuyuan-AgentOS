/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 枢元智能体操作系统 · 跨 SA 串通演示客户端（测试可执行）
 *
 * 用途：在模拟器 / 设备上验证五层 SA 是否均可被 samgr 发现并贯通调用。
 * 调用链对应架构：
 *   监观(9902) 取快照 → 灵台(9901) 注册 Agent、提交意图 →
 *   敬止(9905) 授权并审计 → 放行后和鸣(9903) 下发规划 →
 *   令终(9904) 挂接并收口 → 回读各层状态。
 *
 * 注意：这是验收工具，不是演示脚本。任一关键步骤失败必须返回非 0，
 * 否则上层冒烟会无法区分“链路打通”和“只打印了最后一行”。
 */

#include "i_lingtai_service.h"
#include "i_jingzhi_service.h"
#include "i_jianguan_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里，
// 只包含 i_*_service.h 时 iface_cast 在客户端进程里找不到 creator。
#include "lingtai_service_proxy.h"
#include "jingzhi_service_proxy.h"
#include "jianguan_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"

#include <chrono>
#include <cstdio>
#include <string>
#include <sys/stat.h>
#include <thread>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

// 失败阶段码：stdout 在 enforcing 下不进内核日志，退出码是唯一可观测通道。
// 每个阶段开始前更新，失败时原样返回，便于按码定位。
int g_failCode = 90;

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        std::printf("[shuyuan-demo] samgr unavailable, saId=%d\n", saId);
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
}

template<typename Proxy>
bool QueryReady(const char *name, const sptr<Proxy> &proxy, bool &ready)
{
    if (proxy == nullptr) {
        std::printf("[shuyuan-demo] %s proxy null\n", name);
        return false;
    }
    ready = false;
    auto ret = proxy->IsReady(ready);
    std::printf("[shuyuan-demo] %s ready=%d ret=%d\n", name, ready ? 1 : 0, static_cast<int>(ret));
    return ret == SHUYUAN_OK && ready;
}

// 等五个 SA 都从 samgr 可见再开跑。TCG 下五层注册可能晚于客户端启动
// （实测有一次 34.5s 起客户端、41.5s 才起五层），固定 sleep 必然踩空。
bool WaitAllSAs(int timeoutSec)
{
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeoutSec);
    for (;;) {
        int visible = 0;
        const int32_t ids[] = { LINGTAI_SA_ID, JIANGUAN_SA_ID, HEMING_SA_ID,
            LINGZHONG_SA_ID, JINGZHI_SA_ID };
        for (int32_t id : ids) {
            if (GetRemote(id) != nullptr) {
                ++visible;
            }
        }
        if (visible == 5) {
            return true;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            std::printf("[shuyuan-demo] wait SAs timeout, visible=%d/5\n", visible);
            return false;
        }
        std::this_thread::sleep_for(std::chrono::seconds(2));
    }
}

} // namespace

int main()
{
    g_failCode = 10;
    if (!WaitAllSAs(120)) {
        return g_failCode;
    }

    g_failCode = 11;
    // 1. 监观：读取环境与任务状态快照（只读）。
    auto jianguanProxy = iface_cast<IJianguanService>(GetRemote(JIANGUAN_SA_ID));
    if (jianguanProxy == nullptr) {
        std::printf("[shuyuan-demo] jianguan proxy null, abort\n");
        return g_failCode;
    }
    std::string snapshot;
    if (jianguanProxy->GetSnapshot(snapshot) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] GetSnapshot failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] snapshot: %s\n", snapshot.c_str());

    g_failCode = 12;
    // 2. 灵台：注册一个可被调度的 Agent。
    auto lingtaiProxy = iface_cast<ILingtaiService>(GetRemote(LINGTAI_SA_ID));
    if (lingtaiProxy == nullptr) {
        std::printf("[shuyuan-demo] lingtai proxy null, abort\n");
        return g_failCode;
    }

    std::string agentId;
    if (lingtaiProxy->RegisterAgent("demo-agent", "query,summary", agentId) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] RegisterAgent failed\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] agent registered: %s\n", agentId.c_str());

    g_failCode = 14;
    // 3. 灵台：提交任务意图，创建任务实例。
    std::string taskId;
    if (lingtaiProxy->SubmitIntent("demo intent", "demo-context", taskId) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] SubmitIntent failed\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] task created: %s\n", taskId.c_str());
    // 供非特权 guard 测试读取真实任务 ID；写失败不阻断主链路，只影响 guard。
    std::FILE* taskFile = std::fopen("/data/shuyuan_demo_task.txt", "w");
    if (taskFile != nullptr) {
        std::fprintf(taskFile, "%s\n", taskId.c_str());
        std::fclose(taskFile);
    }

    g_failCode = 16;
    // 4. 敬止：动作出口前授权校验，并写审计。
    auto jingzhiProxy = iface_cast<IJingzhiService>(GetRemote(JINGZHI_SA_ID));
    if (jingzhiProxy == nullptr) {
        std::printf("[shuyuan-demo] jingzhi proxy null, abort\n");
        return g_failCode;
    }
    int32_t verdict = VERDICT_DENY;
    std::string reason;
    if (jingzhiProxy->PreAuthorize(agentId, "allow:query:demo", verdict, reason) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] PreAuthorize failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] authorize verdict=%d reason=%s\n", verdict, reason.c_str());
    if (verdict != VERDICT_ALLOW) {
        std::printf("[shuyuan-demo] authorization not allowed, abort\n");
        return g_failCode;
    }
    if (jingzhiProxy->Audit(agentId + " allow:query:demo verdict=" + std::to_string(verdict)) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] Audit failed, abort\n");
        return g_failCode;
    }

    g_failCode = 18;
    // 5. 和鸣：仅在授权放行后下发协作规划。
    auto hemingProxy = iface_cast<IHemingService>(GetRemote(HEMING_SA_ID));
    if (hemingProxy == nullptr) {
        std::printf("[shuyuan-demo] heming proxy null, abort\n");
        return g_failCode;
    }
    std::string collabId;
    if (hemingProxy->DispatchPlan(taskId, "step1,step2", collabId) != SHUYUAN_OK ||
        collabId.empty()) {
        std::printf("[shuyuan-demo] DispatchPlan failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] collab dispatched: %s\n", collabId.c_str());

    g_failCode = 19;
    // 6. 令终：挂接任务并收口，写入结果。
    auto lingzhongProxy = iface_cast<ILingzhongService>(GetRemote(LINGZHONG_SA_ID));
    if (lingzhongProxy == nullptr) {
        std::printf("[shuyuan-demo] lingzhong proxy null, abort\n");
        return g_failCode;
    }
    if (lingzhongProxy->AttachTask(taskId) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] AttachTask failed, abort\n");
        return g_failCode;
    }
    std::string finalState;
    if (lingzhongProxy->FinishTask(taskId, "demo result", finalState) != SHUYUAN_OK ||
        finalState != "done") {
        std::printf("[shuyuan-demo] FinishTask failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] task closed, final=%s\n", finalState.c_str());

    std::string result;
    if (lingzhongProxy->GetTaskResult(taskId, result) != SHUYUAN_OK) {
        std::printf("[shuyuan-demo] GetTaskResult failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] task result=%s\n", result.c_str());

    g_failCode = 22;
    // 7. 回读和鸣协作状态与灵台任务状态，作为贯通验证终点。
    std::string collabStatus;
    if (hemingProxy->GetCollabStatus(collabId, collabStatus) != SHUYUAN_OK ||
        collabStatus != "dispatched") {
        std::printf("[shuyuan-demo] collab status check failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] collab %s status=%s\n", collabId.c_str(), collabStatus.c_str());

    std::string status;
    if (lingtaiProxy->GetTaskStatus(taskId, status) != SHUYUAN_OK || status != "done") {
        std::printf("[shuyuan-demo] task status check failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] task %s status=%s final=%s\n",
        taskId.c_str(), status.c_str(), finalState.c_str());

    // CR-023 起灵台读侧按属主门禁：非特权 guard 不能再跨属主读这条任务的属主/状态。
    // 为了让“牺牲任务已收口”仍可被独立观察，由属主自己写一份完成标记，内容包含
    // 任务 ID、属主 uid 与终态。guard 只把它当“受害者自报”，权威判定仍是服务端
    // 对跨属主读返回 -4（见 guard 的 read_owner_cross_denied / read_status_cross_denied）。
    std::FILE* doneFile = std::fopen("/data/shuyuan_demo_done.txt", "w");
    if (doneFile != nullptr) {
        std::fprintf(doneFile, "%s uid:%d state:%s\n", taskId.c_str(),
            static_cast<int>(getuid()), status.c_str());
        std::fclose(doneFile);
        (void)chmod("/data/shuyuan_demo_done.txt", 0644);
    }

    g_failCode = 23;
    // 8. 就绪查询：五层 IsReady 必须全部为真；灵台另取启动汇总状态。
    bool ready = false;
    if (!QueryReady("lingtai", lingtaiProxy, ready)) {
        return g_failCode;
    }
    std::string bootStatus;
    if (lingtaiProxy->GetBootStatus(bootStatus) != SHUYUAN_OK || bootStatus != "lingtai:ready") {
        std::printf("[shuyuan-demo] boot status check failed, abort\n");
        return g_failCode;
    }
    std::printf("[shuyuan-demo] boot status: %s\n", bootStatus.c_str());
    if (!QueryReady("jianguan", jianguanProxy, ready) ||
        !QueryReady("jingzhi", jingzhiProxy, ready) ||
        !QueryReady("heming", hemingProxy, ready) ||
        !QueryReady("lingzhong", lingzhongProxy, ready)) {
        return g_failCode;
    }

    return 0;
}
