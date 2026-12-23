/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_LINGZHONG_WRITE_POLICY_H
#define SHUYUAN_LINGZHONG_WRITE_POLICY_H

#include <cstdint>
#include <string>

namespace OHOS {
namespace Shuyuan {
namespace LingzhongWrite {

/**
 * CR-010 补洞：特权 UID 的写属主判定（纯函数）。
 *
 * 历史网关把“灵台查不到任务（NOT_FOUND）”直接当成“纯本地任务、没有跨属主受害者”
 * 而放行。但灵台任务表只在内存里，令终的 TaskLedger 却落 WAL：
 *   - 灵台重启/终态回收后，旧任务在令终账本仍有属主，灵台却返回 NOT_FOUND；
 *   - root 用 AttachTask 建出的本地任务在令终账本记着 uid:0，system 也能来改；
 *   - 灵台 SA 暂时不可达时，原实现还把 IPC 不可达映射成 NOT_FOUND。
 * 这三种情况都让特权 UID（root/system）绕过“跨属主写必须持审批凭证”的闸门。
 *
 * 判定顺序：
 *   1. 灵台可达且查到属主：调用方是属主放行，否则需要审批；
 *   2. 灵台可达但任务未登记：再查令终本地账本；本地无记录才算全新的纯本地任务
 *      （只有特权身份能通过 AttachTask 建），本地有记录则按本地属主比较，
 *      属主不同必须走审批；
 *   3. 灵台查询失败（不可达/IPC）：fail-closed，把查询错误原样返回，绝不降级放行。
 *
 * 这里只处理特权调用方；非特权调用方仍由 CheckTaskOwnership 严格按灵台属主拒绝。
 */

enum class OwnerQuery {
    FOUND,
    NOT_FOUND,
    ERROR,
};

enum class OwnershipDecision {
    ALLOW,
    REQUIRE_APPROVAL,
    DENY_LOOKUP,
};

/** 解析 TaskLedger 中形如 "uid:<非负整数>" 的属主串；无法解析返回 -1。 */
inline int32_t ParseOwnerUid(const std::string& owner)
{
    constexpr const char *kPrefix = "uid:";
    constexpr std::size_t kPrefixLen = 4;
    if (owner.size() <= kPrefixLen || owner.compare(0, kPrefixLen, kPrefix) != 0) {
        return -1;
    }
    int64_t value = 0;
    for (std::size_t i = kPrefixLen; i < owner.size(); ++i) {
        const char c = owner[i];
        if (c < '0' || c > '9') {
            return -1;
        }
        value = value * 10 + static_cast<int64_t>(c - '0');
        if (value > 2147483647LL) {
            return -1;
        }
    }
    return static_cast<int32_t>(value);
}

/**
 * 特权调用方的写属主判定。
 * @param callerUid 调用方真实 UID（root=0/system=1000）
 * @param lingtaiQuery 灵台属主查询结果分类
 * @param lingtaiOwnerUid lingtaiQuery==FOUND 时的属主 UID
 * @param localRecordExists 令终本地 TaskLedger 是否已有该任务
 * @param localOwnerUid 本地任务属主 UID（解析失败为 -1）
 */
inline OwnershipDecision EvaluatePrivilegedWrite(int32_t callerUid, OwnerQuery lingtaiQuery,
    int32_t lingtaiOwnerUid, bool localRecordExists, int32_t localOwnerUid)
{
    if (lingtaiQuery == OwnerQuery::ERROR) {
        return OwnershipDecision::DENY_LOOKUP;
    }
    if (lingtaiQuery == OwnerQuery::FOUND) {
        return callerUid == lingtaiOwnerUid ? OwnershipDecision::ALLOW :
            OwnershipDecision::REQUIRE_APPROVAL;
    }
    // 灵台未登记：不得无条件放行，必须以令终账本中已落盘的属主为准。
    if (!localRecordExists) {
        return OwnershipDecision::ALLOW;
    }
    if (localOwnerUid >= 0 && callerUid == localOwnerUid) {
        return OwnershipDecision::ALLOW;
    }
    return OwnershipDecision::REQUIRE_APPROVAL;
}

} // namespace LingzhongWrite
} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_LINGZHONG_WRITE_POLICY_H