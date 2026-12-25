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

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <functional>
#include <string>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <vector>
// D1073 / CR-046：复用 shuyuan_status 探针族的句柄级安全读写（O_NOFOLLOW + 属主 / 单链接复核）。
#include "shuyuan_safe_file.h"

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

// D1073 / CR-046：验收镜像里本客户端会以 root 被拉起（scripts/loongarch/shuyuan_verify.sh 由
// root 的 shuyuan_verify.cfg 启动后再跑 demo；scripts/loongarch/shuyuan_native.cfg 的
// shuyuan_demo_native 也是 uid root）。/data 根为 system:system 0771（init：chown system
// system /data; chmod 0771 /data），system(1000) 可在其中预建 /data/shuyuan_demo_*.txt 的
// 符号链接。旧实现按路径 std::fopen(…, "w") 写三个标记、再 chmod(path, 0644)：
//   - 符号链接被跟随 → root 把链接目标截断并写成任务标记，还被改成 0644；
//   - 悬空链接 → root 在链接目标处新建文件；
// 读侧 std::fopen("/data/local/tmp/shuyuan_guard_task.txt", "r") 的 /data/local/tmp 属主 2000
// 可写，也可换成指向 root 可读文件的链接。改用 shuyuan_status 探针族同一套句柄级读写
// （shuyuan_safe_file.h：O_NOFOLLOW + fstat 属主==euid + st_nlink==1 + 复核后 ftruncate /
// 只认普通文件的有界读）。写失败 / 读不到只跳过该旁路标记，不改退出码（原语义）。
bool WriteMarkerFile(const char* path, const std::string& text, bool worldReadable)
{
    std::FILE* fp = OpenOwnedRegularFile(path, true);
    if (fp == nullptr) {
        std::printf("[shuyuan-demo] marker %s not written (errno=%d)\n", path, errno);
        return false;
    }
    const int wrote = std::fprintf(fp, "%s", text.c_str());
    const bool ok = wrote >= 0 && std::fflush(fp) == 0;
    if (worldReadable) {
        (void)fchmod(fileno(fp), 0644);
    }
    std::fclose(fp);
    return ok;
}

// 与旧 std::fscanf("%255s") 对齐：取首行第一个空白分隔 token（≤255 字节）；读不到返回 false。
bool ReadGuardTaskFile(const char* path, std::string& taskId)
{
    const std::vector<std::string> lines = ReadOwnedLines(path);
    if (lines.empty()) {
        return false;
    }
    const std::string& line = lines.front();
    const size_t begin = line.find_first_not_of(" \t");
    if (begin == std::string::npos) {
        return false;
    }
    const size_t end = line.find_first_of(" \t", begin);
    taskId = line.substr(begin, end == std::string::npos ? std::string::npos : end - begin);
    if (taskId.size() > 255) {
        taskId.resize(255);
    }
    return !taskId.empty();
}

// ---- D1075 / CR-048：跨属主收口探针的身份闸（d1075_verify.sh 按此边界整段抽取到主机编译）----
// 验收镜像用 root 拉起本客户端（shuyuan_native.cfg L15/L19 uid: root；shuyuan_verify.sh L56 在
// root 脚本里跑 /system/bin/shuyuan_demo_client）。第 9 步要把 /data/local/tmp/shuyuan_guard_task.txt
// （/data/local/tmp 属主 2000 可写）里的任务 ID 交给 UpdateTaskStatus(…, "done") 做“非属主写终态
// 必须被拒”探针：探针身份必须是 system(1000)，不能是 root——灵台状态白名单给 root 留了“任意任务
// 任意合法迁移”的运维口子（lingtai_status_policy.h L133 / L157），root 调就 ALLOW；谁往那个文件
// 写 ID，谁就能让 root 替任意属主把任务标成 done（2000 自己调是 -4，借 root 的探针就成了 0）。
// 这里只在调用期间把 euid/egid 降到 1000（saved uid 仍是 0，调用完立刻恢复）；降不了（非 root
// 非 1000、seteuid/setegid 失败）就不发这次调用、返回 -5——guard 按“没测到不算过”判 FAIL，
// 绝不退回 root 身份调用（fail-closed）。
constexpr uid_t kProbeUid = 1000;
constexpr gid_t kProbeGid = 1000;

int32_t RunCrossOwnerCloseProbe(const std::string& guardTask,
    const std::function<int32_t(const std::string&, const std::string&)>& updateTaskStatus,
    bool& identityDropped)
{
    identityDropped = false;
    if (guardTask.empty()) {
        return SHUYUAN_ERR_TIMEOUT;
    }
    const uid_t savedEuid = ::geteuid();
    const gid_t savedEgid = ::getegid();
    if (savedEuid == kProbeUid) {
        identityDropped = true;
        return updateTaskStatus(guardTask, "done");
    }
    if (savedEuid != 0) {
        std::printf("[shuyuan-demo] cross-owner close probe refused: euid=%d is neither 0 nor %d\n",
            static_cast<int>(savedEuid), static_cast<int>(kProbeUid));
        return SHUYUAN_ERR_TIMEOUT;
    }
    if (::setegid(kProbeGid) != 0) {
        std::printf("[shuyuan-demo] cross-owner close probe refused: setegid errno=%d\n", errno);
        return SHUYUAN_ERR_TIMEOUT;
    }
    if (::seteuid(kProbeUid) != 0) {
        const int dropErrno = errno;
        (void)::setegid(savedEgid);
        std::printf("[shuyuan-demo] cross-owner close probe refused: seteuid errno=%d\n", dropErrno);
        return SHUYUAN_ERR_TIMEOUT;
    }
    const int32_t ret = updateTaskStatus(guardTask, "done");
    (void)::seteuid(savedEuid);
    (void)::setegid(savedEgid);
    identityDropped = true;
    return ret;
}
// ---- end D1075 / CR-048 探针身份闸 ----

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
    // D1073 / CR-046：句柄级写（O_NOFOLLOW + 属主 / 单链接复核），不再按路径 fopen("w")。
    (void)WriteMarkerFile("/data/shuyuan_demo_task.txt", taskId + "\n", false);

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
    // D1073 / CR-046：句柄级写 + 只对同一已复核 fd 做 fchmod(0644)，不再按路径 chmod。
    (void)WriteMarkerFile("/data/shuyuan_demo_done.txt",
        taskId + " uid:" + std::to_string(static_cast<int>(getuid())) + " state:" + status + "\n",
        true);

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

    // 9. CR-024：以 system(1000) 非属主身份尝试把 guard(2000) 的任务标成 done。
    // 这一步不改任何真实状态：期望值就是被灵台权限层拒绝（-4）。旧实现里
    // system 非属主可以写终态（为了让令终以 uid 1000 回写收口），任何 system 进程
    // 都能绕过令终把别人的任务直接标成终态。令终改为 root 运行后，系统身份的
    // 终态豁免被撤掉，这条路径必须 fail-closed。
    // D1075 / CR-048：验收镜像以 root 拉起本客户端，旧实现在这里以 root 身份调
    // UpdateTaskStatus(guardTask, "done")：灵台给 root 的“运维兜底”白名单放行任意任务写终态，
    // /data/local/tmp（属主 2000 可写）里换成谁的任务 ID，root 就把谁的任务标成 done；期待
    // -4 的 guard 断言 system_terminal_cross_denied 也只能拿到 0。探针改经 RunCrossOwnerCloseProbe，
    // 只在调用期间降到 system(1000)。
    g_failCode = 24;
    std::printf("[shuyuan-demo] probing system cross-owner close: launcher uid=%d euid=%d probe uid=%d\n",
        static_cast<int>(getuid()), static_cast<int>(geteuid()), static_cast<int>(kProbeUid));
    std::string guardTask;
    const auto probeDeadline = std::chrono::steady_clock::now() + std::chrono::seconds(120);
    while (std::chrono::steady_clock::now() < probeDeadline) {
        // D1073 / CR-046：/data/local/tmp 属主 2000 可写，读侧改 ReadOwnedLines
        // （O_NOFOLLOW + 只认普通文件 + 有界），不再按路径 fopen("r") / fscanf。
        if (ReadGuardTaskFile("/data/local/tmp/shuyuan_guard_task.txt", guardTask)) {
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
    }

    bool probeIdentityDropped = false;
    const int32_t closeRet = RunCrossOwnerCloseProbe(guardTask,
        [&lingtaiProxy](const std::string& id, const std::string& status) {
            return lingtaiProxy->UpdateTaskStatus(id, status);
        },
        probeIdentityDropped);
    std::printf("[shuyuan-demo] cross-owner close probe ran unprivileged=%d ret=%d\n",
        probeIdentityDropped ? 1 : 0, static_cast<int>(closeRet));
    // 结果写成标记给 guard 断言。拿不到任务 ID 时写 ret=-5，guard 会判 FAIL——
    // “没测到”不能算通过。
    // D1073 / CR-046：句柄级写 + 同一已复核 fd 上 fchmod(0644)。
    (void)WriteMarkerFile("/data/shuyuan_demo_close_probe.txt",
        "ret=" + std::to_string(static_cast<int>(closeRet)) + " task=" + guardTask + "\n",
        true);
    std::printf("[shuyuan-demo] system close probe ret=%d task=%s\n",
        static_cast<int>(closeRet), guardTask.c_str());

    return 0;
}
