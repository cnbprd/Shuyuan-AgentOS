/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_JINGZHI_I_JINGZHI_SERVICE_H
#define SHUYUAN_JINGZHI_I_JINGZHI_SERVICE_H

#include "iremote_broker.h"
#include "shuyuan_common.h"
#include <string>

namespace OHOS {
namespace Shuyuan {

// 敬止（治理/审批层）SA ID，与 sa_profile/9905.json 的 name 字段严格一致。
constexpr int32_t JINGZHI_SA_ID = 9905;

// 授权结论：放行 / 拦截 / 转审批。
constexpr int32_t VERDICT_ALLOW = 0;
constexpr int32_t VERDICT_DENY = 1;
constexpr int32_t VERDICT_PENDING = 2;

/**
 * 敬止对外 IPC 接口。
 * 动作出口前请求授权，行为发生后写审计。
 * 当前为骨架静态策略：默认拒绝 + 显式 allow/deny/pending 前缀；
 * 尚无调用方身份、授权令牌或下游强制校验，因此不能把本接口当作安全边界。
 */
class IJingzhiService : public IRemoteBroker {
public:
    enum {
        PRE_AUTHORIZE = 1,
        AUDIT = 2,
        IS_READY = 3,
        REQUEST_APPROVAL = 4,
        APPROVE = 5,
        PRE_AUTHORIZE_WITH_APPROVAL = 6,
        // 结构化工具调用授权。追加在尾部，避免打乱既有虚表槽位。
        AUTHORIZE_TOOL_CALL = 7,
        // 审计尾读（只允许 root）。同样追加在尾部。
        GET_AUDIT_TAIL = 8,
        // 审批凭证 TTL 配置（只允许 root）。继续尾部追加，不打乱既有槽位。
        CONFIGURE_APPROVAL_TTL = 9,
        // 审批快照只读查询（只允许 root，D1070 / CR-043）。继续尾部追加。
        GET_APPROVAL_INFO = 10,
    };

    // GetApprovalInfo 的 state 输出取值（与桥 ApprovalState、approver_gate.h 一致）。
    enum {
        APPROVAL_INFO_NOT_FOUND = 0,
        APPROVAL_INFO_PENDING = 1,
        APPROVAL_INFO_CONFIRMED = 2,
        APPROVAL_INFO_EXPIRED = 3,
    };

    /**
     * 动作出口前授权校验。
     * @param subject 行为主体（Agent / Skill 标识）。
     * @param action 待执行动作描述。
     * @param verdict 输出：VERDICT_ALLOW / DENY / PENDING。
     * @param reason 输出：结论原因或策略命中说明。
     */
    virtual int32_t PreAuthorize(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& reason) = 0;

    /** 写一条审计记录（主体、动作、时间、结论由调用方拼装为文本）。 */
    virtual int32_t Audit(const std::string& record) = 0;

    /** 查询本层是否就绪（IPC 可响应）。进程启动 ≠ 服务就绪。 */
    virtual int32_t IsReady(bool& ready) = 0;

    // 以下三个审批方法追加在接口末尾：不打乱既有虚表槽位，
    // 旧客户端二进制（只用到前三个方法）不需要重新编译也不会错位调用。
    /**
     * 请求一次性审批。与 PreAuthorize 走同一套策略，但把 NEEDS_APPROVAL 裁决
     * 变成可消费的审批凭证：VERDICT_ALLOW 时 approvalId 为空（无需审批），
     * VERDICT_DENY 时不发凭证，只有 VERDICT_PENDING 才返回非空 approvalId。
     * @param effectDigest 输出：审批绑定的精确效果摘要，审批 UI 要用它展示“批的是什么”。
     */
    virtual int32_t RequestApproval(const std::string& subject, const std::string& action,
        int32_t& verdict, std::string& approvalId, std::string& effectDigest,
        std::string& reason) = 0;

    /**
     * 审批人确认。只接受 root（uid 0）：system（uid 1000）可以请求审批，
     * 但不能自我审批，否则审批退化成“自己批自己”。
     * 审批人身份由服务端从 IPC 取，不接受调用方自报。
     */
    virtual int32_t Approve(const std::string& approvalId, std::string& reason) = 0;

    /**
     * 带审批执行。校验审批归属、精确效果、一次性与 TTL；
     * 未确认、已过期、已消费或效果不匹配一律不返回 ALLOW。
     */
    virtual int32_t PreAuthorizeWithApproval(const std::string& subject,
        const std::string& action, const std::string& approvalId, int32_t& verdict,
        std::string& reason) = 0;

    // 结构化工具调用授权（百工等执行器使用）。必须放在接口声明的最后，
    // 不能插在 IsReady 之后：C++ 虚表按基类声明顺序生成，插队会把旧的
    // RequestApproval / Approve / PreAuthorizeWithApproval 槽位整体后移。
    /**
     * 与旧的字符串动作不同，这里把 taskId、action、resource、argsDigest 和
     * 数据标签一起送入安全核心，审批效果摘要绑定这些字段。调用方先传空
     * approvalId：ALLOW 直接执行；NEEDS_APPROVAL 会返回 issuedApprovalId；
     * 审批人确认后，再带 approvalId 调用一次，消费凭证并执行。
     *
     * @param dataLabel 0=public, 1=internal, 2=private, 3=secret
     * @param issuedApprovalId 输出：本次新签发的凭证；ALLOW/DENY 时为空
     */
    virtual int32_t AuthorizeToolCall(const std::string& subject, const std::string& taskId,
        const std::string& action, const std::string& resource, const std::string& argsDigest,
        int32_t dataLabel, const std::string& approvalId, int32_t& verdict,
        std::string& issuedApprovalId, std::string& effectDigest, std::string& reason) = 0;

    /**
     * 读审计链尾部（只允许 root）。`lines` 为按行拼接的文本，每行
     * `<hash 前 16 位> <decision> <原文>`，最后一行是最新记录。
     *
     * 存在理由有两个：一是让“审计可查”不只是一句声明；二是让审计入口
     * 的调用方盖章（见 Audit）有可验证的落点——root 能读回 `uid:<uid> pid:<pid>`
     * 前缀，非特权调用方无法伪造这个前缀。
     *
     * 注意边界：审计链是内存实现，可读 ≠ 不可篡改 ≠ 可作司法证据。
     */
    virtual int32_t GetAuditTail(int32_t limit, std::string& lines) = 0;

    /**
     * 设置此后签发的一次性凭证有效期（秒，1..86400）。只允许 root。
     *
     * 存在理由：默认 300 秒装不进一次 QEMU 前台验证窗口（单次运行约 285 秒），
     * 于是“过期即拒”长期只有主机测试、没有设备证据。把它做成可配置项后，
     * 设备上可以设 5 秒、等 6 秒、再用凭证，直接观察 `approval expired`。
     *
     * 边界：只影响新签发的凭证；已签发凭证保留自己的 TTL。
     * 因此 root 改小 TTL 不会让“已批准的凭证”提前失效，也不会延长已发出的凭证。
     */
    virtual int32_t ConfigureApprovalTtl(int32_t seconds) = 0;

    /**
     * 审批快照只读查询（D1070 / CR-043）：只允许 root（审批人）调用；system 及其他
     * UID 调用返回 `SHUYUAN_ERR_PERMISSION_DENIED`，且不泄露任何申请内容。
     *
     * 存在的理由：审批人不能只看申请单文件里的 `apr_` 前缀就盖章——那个文件由
     * 申请方（uid 1000）可写。root 审批前先用本接口读回凭证实际绑定的申请事实
     * （申请人 UID / subject / 动作 / 摘要 / 任务），与自己的预期清单核对后再 Approve。
     *
     * 只读：不消费、不改状态、不写审计。approvalId 为空或超 128 B 返回 `-3`；
     * 其余返回 `SHUYUAN_OK`，由 state 给出 未找到 / 待确认 / 已确认 / 已过期。
     */
    virtual int32_t GetApprovalInfo(const std::string& approvalId, int32_t& state,
        int32_t& requesterUid, int32_t& dataLabel, std::string& subject, std::string& action,
        std::string& taskId, std::string& resource, std::string& argsDigest,
        std::string& reason) = 0;

    DECLARE_INTERFACE_DESCRIPTOR(u"OHOS.shuyuan.IJingzhiService");
};

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_JINGZHI_I_JINGZHI_SERVICE_H
