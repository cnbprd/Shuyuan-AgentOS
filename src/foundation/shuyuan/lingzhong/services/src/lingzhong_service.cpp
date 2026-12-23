/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "lingzhong_service.h"
#include "lingzhong_input_policy.h"
#include "lingzhong_write_policy.h"
#include "lingtai_service_proxy.h"
#include "i_jingzhi_service.h"
#include "jingzhi_service_proxy.h"
#include "iservice_registry.h"
#include "iremote_object.h"
#include "hilog/log.h"
#include "ipc_skeleton.h"

#include <chrono>
#include <cstring>
#include <ctime>
#include <string>
#include <vector>

namespace OHOS {
using HiviewDFX::HiLog;
namespace Shuyuan {

namespace {
constexpr OHOS::HiviewDFX::HiLogLabel LABEL = {LOG_CORE, 0xD001804, "ShuyuanLingzhong"};

// CR-025：令终是 root 服务，所有会被持久化或当表键的字符串先在入口卡上界。
// 判决顺序在属主校验之前：长度与空值不泄露任务是否存在。
int32_t CheckTaskIdInput(const char *operation, const std::string &taskId)
{
    const LingzhongInput::InputDecision decision = LingzhongInput::EvaluateTaskId(taskId);
    if (decision == LingzhongInput::InputDecision::ALLOW) {
        return SHUYUAN_OK;
    }
    HiLog::Warn(LABEL, "%{public}s denies taskId len=%{public}zu reason=%{public}s.",
        operation, taskId.size(), LingzhongInput::ToString(decision));
    return SHUYUAN_ERR_INVALID_PARAM;
}

int32_t CheckResultSummaryInput(const char *operation, const std::string &resultSummary)
{
    const LingzhongInput::InputDecision decision =
        LingzhongInput::EvaluateResultSummary(resultSummary);
    if (decision == LingzhongInput::InputDecision::ALLOW) {
        return SHUYUAN_OK;
    }
    HiLog::Warn(LABEL, "%{public}s denies result len=%{public}zu reason=%{public}s.",
        operation, resultSummary.size(), LingzhongInput::ToString(decision));
    return SHUYUAN_ERR_INVALID_PARAM;
}

int32_t CheckEvidenceFieldInput(const char *operation, const char *field,
    const std::string &value)
{
    const LingzhongInput::InputDecision decision =
        LingzhongInput::EvaluateEvidenceField(value);
    if (decision == LingzhongInput::InputDecision::ALLOW) {
        return SHUYUAN_OK;
    }
    HiLog::Warn(LABEL, "%{public}s denies %{public}s len=%{public}zu reason=%{public}s.",
        operation, field, value.size(), LingzhongInput::ToString(decision));
    return SHUYUAN_ERR_INVALID_PARAM;
}

int32_t CheckResourceIdInput(const char *operation, const std::string &resourceId)
{
    const LingzhongInput::InputDecision decision = LingzhongInput::EvaluateResourceId(resourceId);
    if (decision == LingzhongInput::InputDecision::ALLOW) {
        return SHUYUAN_OK;
    }
    HiLog::Warn(LABEL, "%{public}s denies resourceId len=%{public}zu reason=%{public}s.",
        operation, resourceId.size(), LingzhongInput::ToString(decision));
    return SHUYUAN_ERR_INVALID_PARAM;
}

// P0 默认 TTL：任务从挂接起最多存活 5 分钟，到期由扫描线程收口到 EXPIRED。
// 后续可从配置中心/参数系统读取，不在任务路径上硬编码业务时限。
constexpr int64_t DEFAULT_TASK_TTL_SECONDS = 300;
constexpr int64_t TTL_SWEEP_INTERVAL_MS = 500;
// 资源对账不必每 500ms 扫一遍；每 60 个 tick（约 30s）做一次兜底扫描。
constexpr uint32_t RESOURCE_RECONCILE_TICKS = 60;
constexpr const char* CLOSURE_WAL_PATHS[] = {
    // /data 根由 system(1000) 拥有，服务可直接创建自己的子目录；
    // /data/service/el1/public 是 root 0711，system 无法在此新建目录。
    "/data/shuyuan/closure.wal",
    "/data/service/el1/public/shuyuan/lingzhong/closure.wal",
    "/data/local/tmp/shuyuan_closure.wal",
};
constexpr const char* RESOURCE_WAL_PATHS[] = {
    "/data/shuyuan/resource.wal",
    "/data/service/el1/public/shuyuan/lingzhong/resource.wal",
    "/data/local/tmp/shuyuan_resource.wal",
};

// 向灵台查任务属主。灵台不可达或任务不存在时返回错误，调用方据此拒绝，
// 采用 fail-closed：查不到归属不等于“无主可动”。
int32_t QueryTaskOwner(const std::string& taskId, int32_t& ownerUid)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        // 灵台不在线不是“任务不存在”：语义必须保持为 IPC 错误，调用方据此 fail-closed。
        return SHUYUAN_ERR_IPC;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    return proxy->GetTaskOwner(taskId, ownerUid);
}

// 归属校验：特权身份直接放行；其余调用方必须与灵台登记的属主一致。
int32_t CheckTaskOwnership(const std::string& taskId, const char *operation)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (IsPrivilegedUid(callerUid)) {
        return SHUYUAN_OK;
    }
    int32_t ownerUid = -1;
    int32_t ret = QueryTaskOwner(taskId, ownerUid);
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "%{public}s denied: task=%{public}s owner lookup ret=%{public}d.",
            operation, taskId.c_str(), ret);
        return ret;
    }
    if (ownerUid != callerUid) {
        HiLog::Error(LABEL, "%{public}s denied: task=%{public}s caller=%{public}d owner=%{public}d.",
            operation, taskId.c_str(), callerUid, ownerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    return SHUYUAN_OK;
}
}

/**
 * 特权跨属主统一网关（CR-010）：所有写动作（挂接/状态流转/改截止/资源）都从这里过。
 * 非属主且非特权 → `-4`；特权且是属主 → 放行（管理自己任务）；特权跨属主 → 必须持凭证，
 * 凭证按 `subject=uid:<caller>`、`action=<verb>:<taskId>` 向敬止一次性消费。
 * 现有旧接口不携带 approvalId，所以特权跨属主在旧接口上一律 fail-closed。
 */
int32_t LingzhongService::EnforceWriteOwnership(const std::string& taskId, const char *verb,
    const std::string& approvalId)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int32_t check = CheckTaskOwnership(taskId, verb);
    if (check != SHUYUAN_OK) {
        return check;
    }
    if (!IsPrivilegedUid(callerUid)) {
        return SHUYUAN_OK;
    }
    int32_t ownerUid = -1;
    const int32_t ownerRet = QueryTaskOwner(taskId, ownerUid);
    // CR-010 补洞：灵台 NOT_FOUND 不等于“无主可动”。令终账本落 WAL，灵台任务表只在内存；
    // 灵台重启/回收后旧任务仍在本地账本里，root 建出的纯本地任务也有 uid:0 属主。
    // 所以灵台未登记时必须回查本地属主：本地无记录才是全新的纯本地任务；本地属主不同
    // 仍要走审批，不能再按“没有跨属主受害者”直接放行。
    LingzhongWrite::OwnerQuery query = LingzhongWrite::OwnerQuery::ERROR;
    if (ownerRet == SHUYUAN_OK) {
        query = LingzhongWrite::OwnerQuery::FOUND;
    } else if (ownerRet == SHUYUAN_ERR_NOT_FOUND) {
        query = LingzhongWrite::OwnerQuery::NOT_FOUND;
    }
    bool localRecordExists = false;
    int32_t localOwnerUid = -1;
    if (query == LingzhongWrite::OwnerQuery::NOT_FOUND) {
        Closure::TaskRecord localRecord;
        const int32_t localRet = taskLedger_.Get(taskId, localRecord);
        if (localRet == SHUYUAN_OK) {
            localRecordExists = true;
            localOwnerUid = LingzhongWrite::ParseOwnerUid(localRecord.owner);
        } else if (localRet != SHUYUAN_ERR_NOT_FOUND) {
            HiLog::Error(LABEL, "%{public}s denied: task=%{public}s local ledger lookup ret=%{public}d.",
                verb, taskId.c_str(), localRet);
            return localRet;
        }
    }
    const LingzhongWrite::OwnershipDecision decision = LingzhongWrite::EvaluatePrivilegedWrite(
        callerUid, query, ownerUid, localRecordExists, localOwnerUid);
    if (decision == LingzhongWrite::OwnershipDecision::DENY_LOOKUP) {
        HiLog::Error(LABEL, "%{public}s denied: task=%{public}s caller=%{public}d owner lookup ret=%{public}d.",
            verb, taskId.c_str(), callerUid, ownerRet);
        return ownerRet;
    }
    if (decision == LingzhongWrite::OwnershipDecision::ALLOW) {
        return SHUYUAN_OK;
    }
    if (approvalId.empty()) {
        HiLog::Error(LABEL,
            "%{public}s denied: task=%{public}s caller=%{public}d lingtaiOwner=%{public}d "
            "localOwner=%{public}d (CR-010).",
            verb, taskId.c_str(), callerUid, ownerUid, localOwnerUid);
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(JINGZHI_SA_ID);
    if (remote == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto jingzhi = iface_cast<IJingzhiService>(remote);
    if (jingzhi == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    const std::string subject = "uid:" + std::to_string(callerUid);
    const std::string action = std::string(verb) + ":" + taskId;
    int32_t verdict = VERDICT_DENY;
    std::string reason;
    const int32_t gated = jingzhi->PreAuthorizeWithApproval(subject, action, approvalId,
        verdict, reason);
    if (gated != SHUYUAN_OK || verdict != VERDICT_ALLOW) {
        HiLog::Error(LABEL,
            "%{public}s denied by approval: task=%{public}s gated=%{public}d verdict=%{public}d "
            "reason=%{public}s.",
            verb, taskId.c_str(), gated, verdict, reason.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    HiLog::Info(LABEL, "%{public}s approved: task=%{public}s approval=%{public}s caller=%{public}d.",
        verb, taskId.c_str(), approvalId.c_str(), callerUid);
    return SHUYUAN_OK;
}

REGISTER_SYSTEM_ABILITY_BY_ID(LingzhongService, LINGZHONG_SA_ID, true);

LingzhongService::LingzhongService(int32_t saId, bool runOnCreate)
    : SystemAbility(saId, runOnCreate)
{
}

LingzhongService::~LingzhongService()
{
    StopTtlScanner();
    taskLedger_.CloseWal();
    resourceLedger_.CloseWal();
}

void LingzhongService::OnStart()
{
    HiLog::Info(LABEL, "LingzhongService::OnStart enter.");
    std::string openedWal;
    for (const char* path : CLOSURE_WAL_PATHS) {
        if (taskLedger_.OpenWal(path) == SHUYUAN_OK) {
            openedWal = path;
            break;
        }
        HiLog::Error(LABEL, "Open closure WAL failed: %{public}s.", path);
    }
    if (openedWal.empty()) {
        HiLog::Error(LABEL, "No closure WAL available; running memory-only (degraded).");
    } else {
        HiLog::Info(LABEL, "Closure WAL opened: %{public}s, replayed tasks=%{public}zu.",
            openedWal.c_str(), taskLedger_.Size());
    }

    std::string openedResourceWal;
    for (const char* path : RESOURCE_WAL_PATHS) {
        if (resourceLedger_.OpenWal(path) == SHUYUAN_OK) {
            openedResourceWal = path;
            break;
        }
        HiLog::Error(LABEL, "Open resource WAL failed: %{public}s.", path);
    }
    if (openedResourceWal.empty()) {
        HiLog::Error(LABEL, "No resource WAL available; running memory-only (degraded).");
    } else {
        HiLog::Info(LABEL, "Resource WAL opened: %{public}s, replayed leases=%{public}zu.",
            openedResourceWal.c_str(), resourceLedger_.Size());
    }
    // 启动对账：终态任务残留租约、任务账本中已不存在的孤儿租约，在这里兜底释放。
    ReconcileResourceLeases("startup");

    bool ret = Publish(this);
    if (!ret) {
        HiLog::Error(LABEL, "LingzhongService Publish to samgr failed.");
        taskLedger_.CloseWal();
        resourceLedger_.CloseWal();
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = true;
    }
    StartTtlScanner();
    HiLog::Info(LABEL, "LingzhongService published as SA %{public}d.", LINGZHONG_SA_ID);
}

void LingzhongService::OnStop()
{
    HiLog::Info(LABEL, "LingzhongService::OnStop enter.");
    StopTtlScanner();
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ready_ = false;
    }
    // 不 Reset 账本：WAL 是任务/资源生命周期的持久记录，服务重启后由 OpenWal 重放。
    taskLedger_.CloseWal();
    resourceLedger_.CloseWal();
}

void LingzhongService::StartTtlScanner()
{
    if (ttlThread_.joinable()) {
        return;
    }
    ttlStop_.store(false);
    ttlThread_ = std::thread([this]() { TtlLoop(); });
}

void LingzhongService::StopTtlScanner()
{
    ttlStop_.store(true);
    if (ttlThread_.joinable()) {
        ttlThread_.join();
    }
}

void LingzhongService::TtlLoop()
{
    while (!ttlStop_.load()) {
        for (int i = 0; i < 5 && !ttlStop_.load(); ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(TTL_SWEEP_INTERVAL_MS / 5));
        }
        if (ttlStop_.load()) {
            break;
        }

        const int64_t now = static_cast<int64_t>(std::time(nullptr));
        std::vector<Closure::TaskRecord> expired;
        std::vector<Closure::TaskRecord> reconciled;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            taskLedger_.ExpireOverdue(now, expired);
            taskLedger_.ReconcileUnknown(now, reconciled);
        }
        for (const auto& record : expired) {
            HiLog::Info(LABEL, "TTL expired task=%{public}s version=%{public}s.",
                record.taskId.c_str(), std::to_string(record.version).c_str());
            std::string resourceReceipt;
            const int64_t released = resourceLedger_.ReleaseAll(record.taskId, resourceReceipt, now);
            if (released < 0) {
                HiLog::Error(LABEL, "TTL resource release failed task=%{public}s ret=%{public}s.",
                    record.taskId.c_str(), std::to_string(released).c_str());
            } else if (released > 0) {
                HiLog::Info(LABEL, "TTL released task=%{public}s units=%{public}s.",
                    record.taskId.c_str(), std::to_string(released).c_str());
            }
            (void)NotifyLingtaiStatus(record.taskId, "expired");
        }
        for (const auto& record : reconciled) {
            HiLog::Error(LABEL, "UNKNOWN reconcile timeout task=%{public}s version=%{public}s.",
                record.taskId.c_str(), std::to_string(record.version).c_str());
            std::string resourceReceipt;
            const int64_t released = resourceLedger_.ReleaseAll(record.taskId, resourceReceipt, now);
            if (released < 0) {
                HiLog::Error(LABEL, "Reconcile resource release failed task=%{public}s ret=%{public}s.",
                    record.taskId.c_str(), std::to_string(released).c_str());
            } else if (released > 0) {
                HiLog::Error(LABEL, "Reconcile released task=%{public}s units=%{public}s.",
                    record.taskId.c_str(), std::to_string(released).c_str());
            }
            (void)NotifyLingtaiStatus(record.taskId, "failed");
        }
        if (++resourceReconcileTicks_ >= RESOURCE_RECONCILE_TICKS) {
            resourceReconcileTicks_ = 0;
            ReconcileResourceLeases("periodic");
        }
    }
}

void LingzhongService::ReconcileResourceLeases(const char* phase)
{
    if (!taskLedger_.IsWalOpen()) {
        HiLog::Warn(LABEL, "Resource reconcile skipped phase=%{public}s: task WAL not open.",
            phase == nullptr ? "unknown" : phase);
        return;
    }
    std::vector<std::string> taskIds;
    const size_t leaseTasks = resourceLedger_.ListTaskIds(taskIds);
    if (leaseTasks == 0) {
        return;
    }
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    size_t releasedTasks = 0;
    int64_t releasedUnits = 0;
    for (const auto& taskId : taskIds) {
        Closure::TaskRecord record;
        const int32_t getRet = taskLedger_.Get(taskId, record);
        if (getRet != SHUYUAN_OK && getRet != SHUYUAN_ERR_NOT_FOUND) {
            HiLog::Error(LABEL, "Resource reconcile lookup failed phase=%{public}s task=%{public}s "
                "ret=%{public}d.", phase == nullptr ? "unknown" : phase, taskId.c_str(), getRet);
            continue;
        }
        const bool orphan = (getRet == SHUYUAN_ERR_NOT_FOUND);
        if (!orphan && !Closure::IsTerminal(record.state)) {
            continue;
        }
        std::string receipt;
        const int64_t released = resourceLedger_.ReleaseAll(taskId, receipt, now);
        if (released < 0) {
            HiLog::Error(LABEL, "Resource reconcile release failed phase=%{public}s task=%{public}s "
                "ret=%{public}s.", phase == nullptr ? "unknown" : phase, taskId.c_str(),
                std::to_string(released).c_str());
            continue;
        }
        if (released > 0) {
            ++releasedTasks;
            releasedUnits += released;
            HiLog::Warn(LABEL, "Resource reconcile released phase=%{public}s task=%{public}s "
                "orphan=%{public}d units=%{public}s.", phase == nullptr ? "unknown" : phase,
                taskId.c_str(), orphan ? 1 : 0, std::to_string(released).c_str());
        }
    }
    if (releasedTasks > 0) {
        HiLog::Info(LABEL, "Resource reconcile done phase=%{public}s tasks=%{public}zu units=%{public}s.",
            phase == nullptr ? "unknown" : phase, releasedTasks, std::to_string(releasedUnits).c_str());
    }
}

int32_t LingzhongService::AttachTask(const std::string& taskId)
{
    const int32_t inputCheck = CheckTaskIdInput("AttachTask", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "attach", std::string());
    if (check != SHUYUAN_OK) {
        return check;
    }
    return AttachTaskInternal(taskId);
}

int32_t LingzhongService::AttachTaskWithApproval(const std::string& taskId,
    const std::string& approvalId)
{
    const int32_t inputCheck = CheckTaskIdInput("AttachTaskWithApproval", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "attach", approvalId);
    if (check != SHUYUAN_OK) {
        return check;
    }
    return AttachTaskInternal(taskId);
}

int32_t LingzhongService::AttachTaskInternal(const std::string& taskId)
{
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    const int64_t deadlineEpoch =
        static_cast<int64_t>(std::time(nullptr)) + DEFAULT_TASK_TTL_SECONDS;
    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.Attach(taskId, "uid:" + std::to_string(callerUid), record,
            deadlineEpoch);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "AttachTask task=%{public}s ledger ret=%{public}d.",
            taskId.c_str(), ret);
        return ret;
    }
    HiLog::Info(LABEL, "AttachTask task=%{public}s state=%{public}s version=%{public}s.",
        taskId.c_str(), Closure::ToString(record.state),
        std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::FinishTask(const std::string& taskId, const std::string& result,
    std::string& finalState)
{
    int32_t inputCheck = CheckTaskIdInput("FinishTask", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResultSummaryInput("FinishTask", result);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    // CR-005 执行层收窄：特权身份替别人收口，属于越权动作；审批通道未接前 fail-closed。
    // CheckTaskOwnership 对特权 UID 直接返回 OK，所以这里必须先单独查一次属主。
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    if (IsPrivilegedUid(callerUid)) {
        int32_t ownerUid = -1;
        const int32_t ownerRet = QueryTaskOwner(taskId, ownerUid);
        if (ownerRet != SHUYUAN_OK || callerUid != ownerUid) {
            HiLog::Error(LABEL,
                "FinishTask denied: task=%{public}s caller=%{public}d owner=%{public}d ownerRet=%{public}d "
                "privileged cross-owner finish requires approval (CR-005).",
                taskId.c_str(), callerUid, ownerUid, ownerRet);
            return SHUYUAN_ERR_PERMISSION_DENIED;
        }
    }
    int32_t check = CheckTaskOwnership(taskId, "FinishTask");
    if (check != SHUYUAN_OK) {
        return check;
    }
    return FinishTaskInternal(taskId, result, finalState);
}

// 已完成属主/审批校验后的实际收口动作。FinishTask 与 FinishTaskWithApproval 共用，
// 避免 V2 再走一遍“特权跨属主”守卫把自己拒掉。
int32_t LingzhongService::FinishTaskInternal(const std::string& taskId,
    const std::string& result, std::string& finalState)
{
    // 旧接口兼容：沿合法路径补到 SUCCEEDED，并写入 resultSummary。
    // 中间状态会逐条记入 TaskLedger，不是一步跳态。
    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.CompleteLegacy(taskId, result, record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "FinishTask task=%{public}s ledger ret=%{public}d.",
            taskId.c_str(), ret);
        return ret;
    }
    finalState = "done";

    // 旧 FinishTask 也要做资源收口：任务结束后不允许租约悬空。
    std::string resourceReceipt;
    const int64_t released = resourceLedger_.ReleaseAll(taskId, resourceReceipt,
        static_cast<int64_t>(std::time(nullptr)));
    if (released < 0) {
        HiLog::Error(LABEL, "FinishTask resource release failed task=%{public}s ret=%{public}s.",
            taskId.c_str(), std::to_string(released).c_str());
        return static_cast<int32_t>(released);
    }
    if (released > 0) {
        HiLog::Info(LABEL, "FinishTask released task=%{public}s units=%{public}s.",
            taskId.c_str(), std::to_string(released).c_str());
    }

    // 不持锁发 IPC：本地终态已写入账本，再通知灵台更新调度视图。
    // 通知失败时本地终态保留；调用方重试 FinishTask 会走幂等路径并再次通知。
    int32_t notifyRet = NotifyLingtaiStatus(taskId, finalState);
    if (notifyRet != SHUYUAN_OK) {
        HiLog::Error(LABEL, "Task %{public}s finished locally but lingtai notify failed: %{public}d.",
            taskId.c_str(), notifyRet);
        return notifyRet;
    }
    HiLog::Info(LABEL, "Task %{public}s finished, result length=%{public}zu, version=%{public}s.",
        taskId.c_str(), result.size(), std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::FinishTaskWithApproval(const std::string& taskId,
    const std::string& result, const std::string& approvalId, std::string& finalState)
{
    int32_t inputCheck = CheckTaskIdInput("FinishTaskWithApproval", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResultSummaryInput("FinishTaskWithApproval", result);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    const int32_t callerUid = IPCSkeleton::GetCallingUid();
    int32_t ownerUid = -1;
    const int32_t ownerRet = QueryTaskOwner(taskId, ownerUid);
    if (ownerRet != SHUYUAN_OK) {
        return ownerRet;
    }
    // 属主本人不需要审批：与旧接口同一语义。
    if (callerUid == ownerUid) {
        return FinishTask(taskId, result, finalState);
    }
    if (!IsPrivilegedUid(callerUid) || approvalId.empty()) {
        HiLog::Error(LABEL,
            "FinishTaskWithApproval denied: task=%{public}s caller=%{public}d owner=%{public}d "
            "approval=%{public}s.",
            taskId.c_str(), callerUid, ownerUid, approvalId.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }

    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(JINGZHI_SA_ID);
    if (remote == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    auto jingzhi = iface_cast<IJingzhiService>(remote);
    if (jingzhi == nullptr) {
        return SHUYUAN_ERR_IPC;
    }
    const std::string subject = "uid:" + std::to_string(callerUid);
    const std::string action = "finish:" + taskId;
    int32_t verdict = VERDICT_DENY;
    std::string reason;
    const int32_t gated = jingzhi->PreAuthorizeWithApproval(subject, action, approvalId,
        verdict, reason);
    if (gated != SHUYUAN_OK || verdict != VERDICT_ALLOW) {
        HiLog::Error(LABEL,
            "FinishTaskWithApproval denied: task=%{public}s gated=%{public}d verdict=%{public}d "
            "reason=%{public}s.",
            taskId.c_str(), gated, verdict, reason.c_str());
        return SHUYUAN_ERR_PERMISSION_DENIED;
    }
    HiLog::Info(LABEL,
        "FinishTaskWithApproval approved: task=%{public}s approval=%{public}s caller=%{public}d "
        "owner=%{public}d.",
        taskId.c_str(), approvalId.c_str(), callerUid, ownerUid);
    return FinishTaskInternal(taskId, result, finalState);
}

int32_t LingzhongService::GetTaskResult(const std::string& taskId, std::string& result)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = CheckTaskOwnership(taskId, "GetTaskResult");
    if (check != SHUYUAN_OK) {
        return check;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    if (!record.evidence.hasResult) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    result = record.evidence.resultSummary;
    return SHUYUAN_OK;
}

int32_t LingzhongService::TransitionTask(const std::string& taskId, int64_t expectedVersion,
    int32_t targetState, const std::string& resultSummary, const std::string& errorCode,
    const std::string& resourceReceipt, int64_t auditSeq, int64_t reconcileDeadlineEpoch,
    std::string& finalState)
{
    int32_t inputCheck = CheckTaskIdInput("TransitionTask", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResultSummaryInput("TransitionTask", resultSummary);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckEvidenceFieldInput("TransitionTask", "errorCode", errorCode);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckEvidenceFieldInput("TransitionTask", "resourceReceipt", resourceReceipt);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    if (expectedVersion < 0 || reconcileDeadlineEpoch < 0 ||
        targetState < static_cast<int32_t>(Closure::TaskState::CREATED) ||
        targetState > static_cast<int32_t>(Closure::TaskState::UNKNOWN)) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "transition", std::string());
    if (check != SHUYUAN_OK) {
        return check;
    }
    return TransitionTaskInternal(taskId, expectedVersion, targetState, resultSummary, errorCode,
        resourceReceipt, auditSeq, reconcileDeadlineEpoch, finalState);
}

int32_t LingzhongService::TransitionTaskWithApproval(const std::string& taskId,
    int64_t expectedVersion, int32_t targetState, const std::string& resultSummary,
    const std::string& errorCode, const std::string& resourceReceipt, int64_t auditSeq,
    int64_t reconcileDeadlineEpoch, const std::string& approvalId, std::string& finalState)
{
    int32_t inputCheck = CheckTaskIdInput("TransitionTaskWithApproval", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResultSummaryInput("TransitionTaskWithApproval", resultSummary);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckEvidenceFieldInput("TransitionTaskWithApproval", "errorCode", errorCode);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckEvidenceFieldInput("TransitionTaskWithApproval", "resourceReceipt",
        resourceReceipt);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    if (expectedVersion < 0 || reconcileDeadlineEpoch < 0 ||
        targetState < static_cast<int32_t>(Closure::TaskState::CREATED) ||
        targetState > static_cast<int32_t>(Closure::TaskState::UNKNOWN)) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "transition", approvalId);
    if (check != SHUYUAN_OK) {
        return check;
    }
    return TransitionTaskInternal(taskId, expectedVersion, targetState, resultSummary, errorCode,
        resourceReceipt, auditSeq, reconcileDeadlineEpoch, finalState);
}

int32_t LingzhongService::TransitionTaskInternal(const std::string& taskId,
    int64_t expectedVersion, int32_t targetState, const std::string& resultSummary,
    const std::string& errorCode, const std::string& resourceReceipt, int64_t auditSeq,
    int64_t reconcileDeadlineEpoch, std::string& finalState)
{
    Closure::TaskEvidence evidence;
    evidence.resultSummary = resultSummary;
    evidence.hasResult = (targetState == static_cast<int32_t>(Closure::TaskState::SUCCEEDED) &&
        !resultSummary.empty());
    evidence.errorCode = errorCode;
    evidence.resourceReceipt = resourceReceipt;
    evidence.auditSeq = auditSeq > 0 ? static_cast<uint64_t>(auditSeq) : 0;
    evidence.reconcileDeadlineEpoch = reconcileDeadlineEpoch;

    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.Transition(taskId,
            static_cast<uint64_t>(expectedVersion),
            static_cast<Closure::TaskState>(targetState), evidence, "ipc transition", record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "TransitionTask task=%{public}s target=%{public}d ret=%{public}d.",
            taskId.c_str(), targetState, ret);
        return ret;
    }

    finalState = Closure::ToString(record.state);
    if (Closure::IsTerminal(record.state)) {
        std::string resourceReceipt;
        const int64_t released = resourceLedger_.ReleaseAll(taskId, resourceReceipt,
            static_cast<int64_t>(std::time(nullptr)));
        if (released < 0) {
            HiLog::Error(LABEL, "TransitionTask resource release failed task=%{public}s ret=%{public}s.",
                taskId.c_str(), std::to_string(released).c_str());
            return static_cast<int32_t>(released);
        }
        if (released > 0) {
            HiLog::Info(LABEL, "TransitionTask released task=%{public}s units=%{public}s.",
                taskId.c_str(), std::to_string(released).c_str());
        }
        const int32_t notifyRet = NotifyLingtaiStatus(taskId, LegacyStateName(record.state));
        if (notifyRet != SHUYUAN_OK) {
            HiLog::Error(LABEL, "Task %{public}s terminal locally but notify failed: %{public}d.",
                taskId.c_str(), notifyRet);
            return notifyRet;
        }
    }
    HiLog::Info(LABEL, "TransitionTask task=%{public}s state=%{public}s version=%{public}s.",
        taskId.c_str(), finalState.c_str(), std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::GetTaskVersion(const std::string& taskId, int64_t& version)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = CheckTaskOwnership(taskId, "GetTaskVersion");
    if (check != SHUYUAN_OK) {
        return check;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    version = static_cast<int64_t>(record.version);
    return SHUYUAN_OK;
}

int32_t LingzhongService::SetTaskDeadline(const std::string& taskId, int64_t deadlineEpoch)
{
    if (taskId.empty() || deadlineEpoch < 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "deadline", std::string());
    if (check != SHUYUAN_OK) {
        return check;
    }
    return SetTaskDeadlineInternal(taskId, deadlineEpoch);
}

int32_t LingzhongService::SetTaskDeadlineWithApproval(const std::string& taskId,
    int64_t deadlineEpoch, const std::string& approvalId)
{
    if (taskId.empty() || deadlineEpoch < 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "deadline", approvalId);
    if (check != SHUYUAN_OK) {
        return check;
    }
    return SetTaskDeadlineInternal(taskId, deadlineEpoch);
}

int32_t LingzhongService::SetTaskDeadlineInternal(const std::string& taskId,
    int64_t deadlineEpoch)
{
    Closure::TaskRecord record;
    int32_t ret = SHUYUAN_OK;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        ret = taskLedger_.SetDeadline(taskId, deadlineEpoch, record);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "SetTaskDeadline task=%{public}s deadline=%{public}s ret=%{public}d.",
            taskId.c_str(), std::to_string(deadlineEpoch).c_str(), ret);
        return ret;
    }
    HiLog::Info(LABEL, "SetTaskDeadline task=%{public}s deadline=%{public}s version=%{public}s.",
        taskId.c_str(), std::to_string(deadlineEpoch).c_str(),
        std::to_string(record.version).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::AcquireResource(const std::string& taskId,
    const std::string& resourceId, int64_t units, int64_t& totalUnits)
{
    int32_t inputCheck = CheckTaskIdInput("AcquireResource", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResourceIdInput("AcquireResource", resourceId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    if (units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "resource", std::string());
    if (check != SHUYUAN_OK) {
        return check;
    }
    Closure::ResourceLease lease;
    int32_t ret = SHUYUAN_OK;
    {
        // 与终态转移共用 mutex_：终态后不允许再产生新租约，避免 ReleaseAll 之后又借出。
        std::lock_guard<std::mutex> lock(mutex_);
        Closure::TaskRecord record;
        ret = taskLedger_.Get(taskId, record);
        if (ret != SHUYUAN_OK) {
            return ret;
        }
        if (Closure::IsTerminal(record.state)) {
            return SHUYUAN_ERR_STATE_INVALID;
        }
        ret = resourceLedger_.Acquire(taskId, resourceId, units, lease);
    }
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "AcquireResource task=%{public}s resource=%{public}s ret=%{public}d.",
            taskId.c_str(), resourceId.c_str(), ret);
        return ret;
    }
    totalUnits = lease.units;
    HiLog::Info(LABEL, "AcquireResource task=%{public}s resource=%{public}s total=%{public}s.",
        taskId.c_str(), resourceId.c_str(), std::to_string(totalUnits).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::ReleaseResource(const std::string& taskId,
    const std::string& resourceId, int64_t units, std::string& receipt)
{
    int32_t inputCheck = CheckTaskIdInput("ReleaseResource", taskId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    inputCheck = CheckResourceIdInput("ReleaseResource", resourceId);
    if (inputCheck != SHUYUAN_OK) {
        return inputCheck;
    }
    if (units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = EnforceWriteOwnership(taskId, "resource", std::string());
    if (check != SHUYUAN_OK) {
        return check;
    }
    const int32_t ret = resourceLedger_.Release(taskId, resourceId, units, receipt);
    if (ret != SHUYUAN_OK) {
        HiLog::Error(LABEL, "ReleaseResource task=%{public}s resource=%{public}s ret=%{public}d.",
            taskId.c_str(), resourceId.c_str(), ret);
        return ret;
    }
    HiLog::Info(LABEL, "ReleaseResource task=%{public}s resource=%{public}s units=%{public}s.",
        taskId.c_str(), resourceId.c_str(), std::to_string(units).c_str());
    return SHUYUAN_OK;
}

int32_t LingzhongService::GetResourceUnits(const std::string& taskId, int64_t& units)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = CheckTaskOwnership(taskId, "GetResourceUnits");
    if (check != SHUYUAN_OK) {
        return check;
    }
    units = resourceLedger_.OutstandingUnits(taskId);
    return SHUYUAN_OK;
}

std::string LingzhongService::LegacyStateName(Closure::TaskState state)
{
    switch (state) {
        case Closure::TaskState::CREATED: return "created";
        case Closure::TaskState::ADMITTED: return "attached";
        case Closure::TaskState::PLANNING: return "planning";
        case Closure::TaskState::AWAITING_APPROVAL: return "pending_approval";
        case Closure::TaskState::EXECUTING: return "executing";
        case Closure::TaskState::VERIFYING: return "verifying";
        case Closure::TaskState::SUCCEEDED: return "done";
        case Closure::TaskState::FAILED: return "failed";
        case Closure::TaskState::REJECTED: return "rejected";
        case Closure::TaskState::CANCELLED: return "cancelled";
        case Closure::TaskState::EXPIRED: return "expired";
        case Closure::TaskState::DEAD_LETTERED: return "dead_lettered";
        case Closure::TaskState::UNKNOWN: return "unknown";
        default: return "unknown";
    }
}

int32_t LingzhongService::NotifyLingtaiStatus(const std::string& taskId, const std::string& state)
{
    auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
    if (samgr == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: samgr unavailable.");
        return SHUYUAN_ERR_IPC;
    }
    auto remote = samgr->GetSystemAbility(LINGTAI_SA_ID);
    if (remote == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: lingtai SA %{public}d not found.", LINGTAI_SA_ID);
        return SHUYUAN_ERR_NOT_FOUND;
    }
    auto proxy = iface_cast<ILingtaiService>(remote);
    if (proxy == nullptr) {
        HiLog::Error(LABEL, "NotifyLingtaiStatus: iface_cast to lingtai failed.");
        return SHUYUAN_ERR_IPC;
    }
    return proxy->UpdateTaskStatus(taskId, state);
}

int32_t LingzhongService::GetTaskFinalState(const std::string& taskId, std::string& state)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int32_t check = CheckTaskOwnership(taskId, "GetTaskFinalState");
    if (check != SHUYUAN_OK) {
        return check;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    Closure::TaskRecord record;
    const int32_t ret = taskLedger_.Get(taskId, record);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    state = LegacyStateName(record.state);
    return SHUYUAN_OK;
}

int32_t LingzhongService::IsReady(bool& ready)
{
    std::lock_guard<std::mutex> lock(mutex_);
    ready = ready_;
    return SHUYUAN_OK;
}

} // namespace Shuyuan
} // namespace OHOS
