#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 用 linux-6.6 源码自带的 loongson3_defconfig，生成 ls3a5000 板级 defconfig。
#
# 背景：6.6 的板级 HDF 补丁与 6.6 源码上下文一致；5.10 的补丁/配置已漂移。
# 6.6 config 仓缺 arch/loongarch/configs 目录，但内核源码自带 loongson3_defconfig
# （通用龙芯 3 系列配置，含 PCIe/NVMe/DRM 等真实硬件驱动）。
#
# 这不是占位：loongson3_defconfig 是龙芯内核自带的真实板级配置；但 3A6000
# 的 7A2000 外设是否全部覆盖，仍需真机或 HCS 静态核对。
#
# 用法：bash scripts/loongarch/make-6.6-board-defconfig.sh

set -e

ROOT="${1:-/root/oh}"
SRC="$ROOT/kernel/linux/linux-6.6/arch/loongarch/configs/loongson3_defconfig"
DST_DIR="$ROOT/kernel/linux/config/linux-6.6/arch/loongarch/configs"
DST="$DST_DIR/ls3a5000_standard_defconfig"

if [ ! -f "$SRC" ]; then
    echo "loongson3_defconfig 不存在：$SRC" >&2
    exit 1
fi

mkdir -p "$DST_DIR"
cp "$SRC" "$DST"

echo "已生成 6.6 板级 defconfig：$DST"
echo "来源：$SRC（龙芯 3 系列通用配置）"
echo "下一步：用 --gn-args 'linux_kernel_version=\"linux-6.6\"' 重新编译。"
