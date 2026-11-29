/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * 枢元智能体操作系统 · 五层 SA 状态查询工具（最小产品的可观测入口）
 *
 * 用途：不依赖 hidumper，直接通过 samgr 查询 9901–9905 是否存在，
 * 并调用各层 IsReady 输出稳定状态行，供 QEMU 串口测试或镜像内脚本使用。
 */

#include "i_lingtai_service.h"
#include "i_jingzhi_service.h"
#include "i_jianguan_service.h"
#include "i_heming_service.h"
#include "i_lingzhong_service.h"
// Proxy 头必须显式包含：BrokerDelegator<Proxy> 的静态注册发生在这些头文件里。
#include "lingtai_service_proxy.h"
#include "jingzhi_service_proxy.h"
#include "jianguan_service_proxy.h"
#include "heming_service_proxy.h"
#include "lingzhong_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"

#include <cstdio>

using namespace OHOS;
using namespace OHOS::Shuyuan;

namespace {

bool g_allReady = true;

sptr<IRemoteObject> GetRemote(int32_t saId)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return nullptr;
    }
    return samgr->GetSystemAbility(saId);
}

template<typename Proxy>
void QueryLayer(int32_t saId, const char *name)
{
    auto proxy = iface_cast<Proxy>(GetRemote(saId));
    if (proxy == nullptr) {
        std::printf("[shuyuan-status] sa=%d name=%s present=0 ready=0\n", saId, name);
        g_allReady = false;
        return;
    }
    bool ready = false;
    auto ret = proxy->IsReady(ready);
    std::printf("[shuyuan-status] sa=%d name=%s present=1 ready=%d ret=%d\n",
        saId, name, ready ? 1 : 0, static_cast<int>(ret));
    if (ret != SHUYUAN_OK || !ready) {
        g_allReady = false;
    }
}

} // namespace

int main()
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        std::printf("[shuyuan-status] samgr=unavailable\n");
        return 1;
    }
    std::printf("[shuyuan-status] samgr=ready\n");

    QueryLayer<ILingtaiService>(9901, "lingtai");
    QueryLayer<IJianguanService>(9902, "jianguan");
    QueryLayer<IHemingService>(9903, "heming");
    QueryLayer<ILingzhongService>(9904, "lingzhong");
    QueryLayer<IJingzhiService>(9905, "jingzhi");

    std::printf("[shuyuan-status] summary=%s\n", g_allReady ? "5/5 ready" : "not ready");
    return g_allReady ? 0 : 1;
}
