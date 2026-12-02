#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 生成 ls3a5000 的“仅编译占位”内核 defconfig。
#
# 背景：device/board/loongson/ls3a5000/kernel/build_kernel.sh 固定读取
#   kernel/linux/config/<ver>/arch/loongarch/configs/ls3a5000_standard_defconfig
# 但当前基线的 config 仓只有 qemu-loongarch64-linux_standard_defconfig，
# 龙芯板级 defconfig 缺失（BSP 不完整）。
#
# 本脚本复制 QEMU defconfig 作为占位，只用于让内核与系统镜像构建链路继续跑通，
# **产物不可用于 3A6000 真机启动**（缺 NVMe/7A2000/核显等真实硬件驱动）。
# 真机启动前必须换回龙芯 BSP 提供的 defconfig。
#
# 用法：bash scripts/loongarch/make-placeholder-board-defconfig.sh [KERNEL_VERSION]

set -e

KERNEL_VERSION="${1:-linux-5.10}"
CONFIG_DIR="/root/oh/kernel/linux/config/$KERNEL_VERSION/arch/loongarch/configs"
SRC="$CONFIG_DIR/qemu-loongarch64-linux_standard_defconfig"
DST="$CONFIG_DIR/ls3a5000_standard_defconfig"

if [ ! -f "$SRC" ]; then
    echo "QEMU defconfig 不存在：$SRC" >&2
    exit 1
fi

if [ -f "$DST" ]; then
    echo "已存在，不覆盖：$DST"
    exit 0
fi

cp "$SRC" "$DST"
echo "已生成占位 defconfig：$DST"
echo "警告：该配置来自 QEMU virt，仅用于编译链路验证，不可用于 3A6000 真机启动。"
