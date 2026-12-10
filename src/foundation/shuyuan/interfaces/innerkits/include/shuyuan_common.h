/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#ifndef SHUYUAN_COMMON_H
#define SHUYUAN_COMMON_H

#include <cstdint>

namespace OHOS {
namespace Shuyuan {

// 枢元统一错误码（公共）。各层接口、服务与测试客户端共用同一份定义，
// 避免在多个头文件中重复定义导致聚合 include 时重定义冲突。
// inline constexpr（C++17）保证多编译单元内同一定义，不产生链接重复符号。
inline constexpr int32_t SHUYUAN_OK = 0;
inline constexpr int32_t SHUYUAN_ERR_IPC = -1;
inline constexpr int32_t SHUYUAN_ERR_NOT_FOUND = -2;
inline constexpr int32_t SHUYUAN_ERR_INVALID_PARAM = -3;
// 调用方没有该操作的权限（如非任务属主修改任务状态）。只在服务侧判定后返回，
// 不接受调用方自带凭据。
inline constexpr int32_t SHUYUAN_ERR_PERMISSION_DENIED = -4;
// 任务闭环约束（见 27-全链路闭环工程约束.md）：超时、状态冲突、非法转移、死信。
// 区分这些错误码，避免调用方把“状态冲突”误判成“参数错误”而盲目重试。
inline constexpr int32_t SHUYUAN_ERR_TIMEOUT = -5;
inline constexpr int32_t SHUYUAN_ERR_CONFLICT = -6;
inline constexpr int32_t SHUYUAN_ERR_STATE_INVALID = -7;
inline constexpr int32_t SHUYUAN_ERR_DEAD_LETTER = -8;
// 持久化/WAL 写入失败。账本必须在返回成功前完成落盘；写失败时内存变更回滚。
inline constexpr int32_t SHUYUAN_ERR_IO = -9;

// 阶段一的身份边界：root 与 system 视为特权身份，可跨属主更新任务；
// 其余 UID 只能操作自己创建的任务。更细的 SA 身份（token / 调用链）留给权限子系统。
inline constexpr int32_t SHUYUAN_UID_ROOT = 0;
inline constexpr int32_t SHUYUAN_UID_SYSTEM = 1000;

inline bool IsPrivilegedUid(int32_t uid)
{
    return uid == SHUYUAN_UID_ROOT || uid == SHUYUAN_UID_SYSTEM;
}

// 就绪里程碑参数名（与 04-启动时序-载阳.md 第 3 节对齐）。
// 参数前缀规范（sys./persist.）与写入 API（SetParameter 等）以真实源码树为准，待核实。
inline constexpr const char* PARAM_JINGZHI_READY = "sys.shuyuan.jingzhi.ready";
inline constexpr const char* PARAM_LINGTAI_READY = "sys.shuyuan.lingtai.ready";
inline constexpr const char* PARAM_JIANGUAN_READY = "sys.shuyuan.jianguan.ready";
inline constexpr const char* PARAM_HEMING_READY = "sys.shuyuan.heming.ready";
inline constexpr const char* PARAM_LINGZHONG_READY = "sys.shuyuan.lingzhong.ready";
inline constexpr const char* PARAM_BOOT_COMPLETE = "sys.shuyuan.boot.complete";

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_COMMON_H
