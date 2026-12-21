/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 令终入参上界的主机侧测试（CR-025）。
 * 纯函数：任务 ID / 结果摘要 / 资源 ID 的空值与长度边界。
 */
#include "lingzhong_input_policy.h"

#include <cstdio>
#include <string>

using OHOS::Shuyuan::LingzhongInput::EvaluateEvidenceField;
using OHOS::Shuyuan::LingzhongInput::EvaluateResourceId;
using OHOS::Shuyuan::LingzhongInput::EvaluateResultSummary;
using OHOS::Shuyuan::LingzhongInput::EvaluateTaskId;
using OHOS::Shuyuan::LingzhongInput::InputDecision;
using OHOS::Shuyuan::LingzhongInput::ToString;

namespace {
int g_failed = 0;
int g_failureCode = 0;
int g_total = 0;

void Check(const std::string& name, bool ok, int failureCode)
{
    ++g_total;
    if (ok) {
        std::printf("[lingzhong-input] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    if (g_failureCode == 0) {
        g_failureCode = failureCode;
    }
    std::printf("[lingzhong-input] %s=FAIL code=%d\n", name.c_str(), failureCode);
}

bool Is(InputDecision actual, InputDecision expected)
{
    return actual == expected;
}
} // namespace

int main()
{
    // 1. 任务 ID：128 B 恰好放行，129 B 拒绝，空值拒绝。
    Check("task_id_max_allowed",
        Is(EvaluateTaskId(std::string(128, 't')), InputDecision::ALLOW), 1);
    Check("task_id_over_max_denied",
        Is(EvaluateTaskId(std::string(129, 't')), InputDecision::DENY_TOO_LONG), 2);
    Check("task_id_empty_denied",
        Is(EvaluateTaskId(""), InputDecision::DENY_EMPTY), 3);
    Check("task_id_normal_allowed",
        Is(EvaluateTaskId("T-1797337864981975-165-20"), InputDecision::ALLOW), 4);

    // 2. 结果摘要：允许空（旧客户端），64 KiB 放行，64 KiB + 1 拒绝。
    Check("result_empty_allowed",
        Is(EvaluateResultSummary(""), InputDecision::ALLOW), 5);
    Check("result_max_allowed",
        Is(EvaluateResultSummary(std::string(64 * 1024, 'r')), InputDecision::ALLOW), 6);
    Check("result_over_max_denied",
        Is(EvaluateResultSummary(std::string(64 * 1024 + 1, 'r')),
            InputDecision::DENY_TOO_LONG), 7);
    Check("result_normal_allowed",
        Is(EvaluateResultSummary("baigong:file.read task=T-1"), InputDecision::ALLOW), 8);

    // 3. 资源 ID：64 B 放行，65 B 拒绝，空值拒绝。
    Check("resource_id_max_allowed",
        Is(EvaluateResourceId(std::string(64, 'c')), InputDecision::ALLOW), 9);
    Check("resource_id_over_max_denied",
        Is(EvaluateResourceId(std::string(65, 'c')), InputDecision::DENY_TOO_LONG), 10);
    Check("resource_id_empty_denied",
        Is(EvaluateResourceId(""), InputDecision::DENY_EMPTY), 11);
    Check("resource_id_normal_allowed",
        Is(EvaluateResourceId("cpu-core"), InputDecision::ALLOW), 12);

    // 3b. 状态流转证据字段（errorCode / resourceReceipt）：空值放行，64 KiB 放行，+1 拒绝。
    Check("evidence_field_empty_allowed",
        Is(EvaluateEvidenceField(""), InputDecision::ALLOW), 17);
    Check("evidence_field_max_allowed",
        Is(EvaluateEvidenceField(std::string(64 * 1024, 'e')), InputDecision::ALLOW), 18);
    Check("evidence_field_over_max_denied",
        Is(EvaluateEvidenceField(std::string(64 * 1024 + 1, 'e')),
            InputDecision::DENY_TOO_LONG), 19);

    // 4. 枚举名：日志与断言都按字符串比对，改名必须显式失败。
    Check("name_allow", std::string(ToString(InputDecision::ALLOW)) == "allow", 13);
    Check("name_deny_empty",
        std::string(ToString(InputDecision::DENY_EMPTY)) == "deny_empty", 14);
    Check("name_deny_too_long",
        std::string(ToString(InputDecision::DENY_TOO_LONG)) == "deny_too_long", 15);
    Check("name_unknown",
        std::string(ToString(static_cast<InputDecision>(99))) == "unknown", 16);

    std::printf("[lingzhong-input] result=%s total=%d failed=%d\n",
        g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : (g_failureCode == 0 ? 1 : g_failureCode);
}