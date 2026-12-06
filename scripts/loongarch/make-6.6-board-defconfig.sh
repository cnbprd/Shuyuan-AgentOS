#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 用 linux-6.6 源码自带的 loongson3_defconfig，生成龙芯 3 系列板级 defconfig。
#
# 背景：6.6 的板级 HDF 补丁与 6.6 源码上下文一致；5.10 的补丁/配置已漂移。
# 6.6 config 仓缺 arch/loongarch/configs 目录，但内核源码自带 loongson3_defconfig
# （通用龙芯 3 系列配置，含 PCIe/NVMe/DRM 等真实硬件驱动）。
#
# 这不是占位：loongson3_defconfig 是龙芯内核自带的真实板级配置；但 3A6000
# 的 7A2000 外设是否全部覆盖，仍需真机或 HCS 静态核对。
#
# 用法：bash scripts/loongarch/make-6.6-board-defconfig.sh [OHOS_ROOT] [BOARD]
#   BOARD 默认 ls3a5000；生成 7a2000 时传 7a2000。
#   注意：7a2000 只是“机械候选”，公开仓库没有独立的 7a2000 内核配置；
#   它是否覆盖 7A2000 的显示/GPU/音频，必须用真机事实再裁。

set -e

ROOT="${1:-/root/oh}"
BOARD="${2:-ls3a5000}"
SRC="$ROOT/kernel/linux/linux-6.6/arch/loongarch/configs/loongson3_defconfig"
DST_DIR="$ROOT/kernel/linux/config/linux-6.6/arch/loongarch/configs"
DST="$DST_DIR/${BOARD}_standard_defconfig"

if [ ! -f "$SRC" ]; then
    echo "loongson3_defconfig 不存在：$SRC" >&2
    exit 1
fi

mkdir -p "$DST_DIR"
if [ -f "$DST" ] && cmp -s "$SRC" "$DST"; then
    echo "已存在且与 loongson3_defconfig 一致：$DST"
else
    if [ -f "$DST" ]; then
        cp "$DST" "${DST}.before-${BOARD}"
        echo "已备份旧文件：${DST}.before-${BOARD}"
    fi
    cp "$SRC" "$DST"
    echo "已生成 6.6 板级 defconfig：$DST"
fi
echo "来源：$SRC（龙芯 3 系列通用配置）"
echo "下一步：用 --gn-args 'linux_kernel_version=\"linux-6.6\"' 重新编译。"

# 关键项自检：缺这些就不是可启动的龙芯 3 系列配置
for sym in CONFIG_DRM_LOONGSON CONFIG_FB_EFI CONFIG_BLK_DEV_NVME \
           CONFIG_SATA_AHCI CONFIG_R8169 CONFIG_SND_HDA_INTEL CONFIG_USB_XHCI_HCD; do
    if grep -q "^${sym}=" "$DST"; then
        grep "^${sym}=" "$DST" | sed 's/^/  /'
    else
        echo "  WARN: ${sym} 未显式设置（可能是 =m 或被依赖选中）"
    fi
done

if [ "$BOARD" = "7a2000" ]; then
    echo
    echo "注意：这是 7a2000 的机械候选，不是厂商 7a2000 BSP 配置。"
    echo "它只证明内核配置入口可走通；HDF/fstab/init 的板级缺口仍未解决。"
fi
