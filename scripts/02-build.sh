#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 阶段零/一 · 编译入口
# 用法：
#   ./02-build.sh [产品名] [build-target]
# 产品名：
#   qemu-x86_64-linux-min       当前已实证的最小虚拟机镜像（x86_64，五层 SA 已跑通）
#   qemu-loongarch64-linux-min  龙芯目标最小虚拟机镜像（保留，待 3A6000 移植验证）
#   ls3a5000@loongson           3A5000/3A6000 7A 系列主板 PC 镜像（vendor/loongson，product_name=ls3a5000）
# 注意：公开仓内不存在 loongpc 这个产品名，也没有 3A6000 独立板级目录。
# 未传 build-target 时编译整包；传入部件名时只编对应目标（目标名以源码树为准）。
# x86_64 全量构建必须显式带 linux_kernel_version="linux-5.10"，否则会回到 6.6 内核。
set -e

PRODUCT="${1:-qemu-x86_64-linux-min}"
TARGET="${2:-}"

if [ -n "$TARGET" ]; then
    ./build.sh --product-name "$PRODUCT" --no-prebuilt-sdk --load-test-config false \
        --build-target "$TARGET" \
        --gn-args linux_kernel_version="linux-5.10"
else
    ./build.sh --product-name "$PRODUCT" --no-prebuilt-sdk --load-test-config false \
        --gn-args linux_kernel_version="linux-5.10"
fi

# P2 签名后处理预留：默认空实现，不读取私钥、不修改产物。
# 设计边界见 docs/SECURE_BOOT_AND_DISTRIBUTION.md。
HOOK="$(cd "$(dirname "$0")" && pwd)/loongarch/post-build-sign-hook.sh"
if [ -f "$HOOK" ]; then
    bash "$HOOK" "$PRODUCT" "${TARGET:-all}"
else
    echo "[sign-hook] 未找到 P2 签名预留钩子：$HOOK（构建产物保持未签名）" >&2
fi

echo "[done] 编译结束，产品：$PRODUCT"
