#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# P2 签名后处理预留钩子（当前为空实现）。
# 设计边界见 docs/SECURE_BOOT_AND_DISTRIBUTION.md：
#   - 当前 P0 不接私钥、不调用签名工具、不修改任何构建产物；
#   - 仅输出预留提示并返回 0，保证未签名构建路径不受影响。
# 用法：bash post-build-sign-hook.sh [产品名] [目标名]
set -euo pipefail

PRODUCT="${1:-unknown}"
TARGET="${2:-all}"

echo "[sign-hook] P2 预留：当前阶段不执行签名、不读取私钥、不修改产物（product=${PRODUCT}, target=${TARGET}）"
exit 0