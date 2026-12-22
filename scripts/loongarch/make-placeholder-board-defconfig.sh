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
# 用法：bash scripts/loongarch/make-placeholder-board-defconfig.sh [KERNEL_VERSION] [OHOS_ROOT]

set -euo pipefail

KERNEL_VERSION="${1-linux-5.10}"
OHOS_ROOT="${2-/root/oh}"

if [ $# -gt 2 ]; then
    echo "错误：参数过多（最多 2 个：KERNEL_VERSION OHOS_ROOT）" >&2
    exit 2
fi
if [ -z "$KERNEL_VERSION" ]; then
    echo "错误：KERNEL_VERSION 不能为空" >&2
    exit 2
fi
if [ -z "$OHOS_ROOT" ]; then
    echo "错误：OHOS_ROOT 不能为空" >&2
    exit 2
fi
if ! [[ "$KERNEL_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "错误：非法 KERNEL_VERSION：$KERNEL_VERSION" >&2
    exit 2
fi

if [ -L "$OHOS_ROOT" ]; then
    echo "错误：OHOS_ROOT 是符号链接：$OHOS_ROOT" >&2
    exit 1
fi
if [ ! -d "$OHOS_ROOT" ]; then
    echo "错误：OHOS_ROOT 不存在或不是目录：$OHOS_ROOT" >&2
    exit 1
fi

CONFIG_DIR="$OHOS_ROOT/kernel/linux/config/$KERNEL_VERSION/arch/loongarch/configs"
SRC="$CONFIG_DIR/qemu-loongarch64-linux_standard_defconfig"
DST="$CONFIG_DIR/ls3a5000_standard_defconfig"

if [ -L "$CONFIG_DIR" ]; then
    echo "错误：配置目录是符号链接：$CONFIG_DIR" >&2
    exit 1
fi
if [ ! -d "$CONFIG_DIR" ]; then
    echo "错误：配置目录不存在或不是目录：$CONFIG_DIR" >&2
    exit 1
fi

ROOT_REAL=$(realpath -e -- "$OHOS_ROOT")
CONFIG_REAL=$(realpath -e -- "$CONFIG_DIR")
ROOT_PREFIX="${ROOT_REAL%/}/"
case "$CONFIG_REAL" in
    "$ROOT_PREFIX"*) ;;
    *)
        echo "错误：配置目录越出 OHOS_ROOT：$CONFIG_DIR" >&2
        exit 1
        ;;
esac

if [ -L "$SRC" ]; then
    echo "错误：QEMU defconfig 是符号链接：$SRC" >&2
    exit 1
fi
if [ ! -e "$SRC" ]; then
    echo "QEMU defconfig 不存在：$SRC" >&2
    exit 1
fi
if [ ! -f "$SRC" ]; then
    echo "错误：QEMU defconfig 不是普通文件：$SRC" >&2
    exit 1
fi
if [ ! -s "$SRC" ]; then
    echo "错误：QEMU defconfig 为空：$SRC" >&2
    exit 1
fi

if [ -L "$DST" ]; then
    echo "错误：目标占位 defconfig 是符号链接：$DST" >&2
    exit 1
fi
if [ -e "$DST" ]; then
    if [ -f "$DST" ]; then
        echo "已存在，不覆盖：$DST"
        exit 0
    fi
    echo "错误：目标占位 defconfig 存在但不是普通文件：$DST" >&2
    exit 1
fi

TMP=""
cleanup_tmp() {
    if [ -n "${TMP:-}" ] && [ -e "$TMP" ]; then
        rm -f -- "$TMP" 2>/dev/null || true
    fi
}
trap cleanup_tmp EXIT

TMP=$(mktemp "$CONFIG_DIR/.shuyuan-placeholder.XXXXXX")
if ! cp -- "$SRC" "$TMP"; then
    echo "错误：复制 QEMU defconfig 失败：$SRC" >&2
    exit 1
fi

SRC_MODE=$(stat -c '%a' -- "$SRC")
UMASK_VAL=$(umask)
MODE_NUM=$(( 8#$SRC_MODE & ~8#$UMASK_VAL ))
MODE_OCT=$(printf '%o' "$MODE_NUM")
if ! chmod "$MODE_OCT" "$TMP"; then
    echo "错误：设置占位 defconfig 权限失败：$DST" >&2
    exit 1
fi
if ! sync -- "$TMP"; then
    echo "错误：刷写占位 defconfig 临时文件失败：$DST" >&2
    exit 1
fi

if [ -L "$DST" ]; then
    echo "错误：目标占位 defconfig 是符号链接：$DST" >&2
    exit 1
fi
if [ -e "$DST" ]; then
    if [ -f "$DST" ]; then
        echo "已存在，不覆盖：$DST"
        exit 0
    fi
    echo "错误：目标占位 defconfig 存在但不是普通文件：$DST" >&2
    exit 1
fi
if ! ln -- "$TMP" "$DST"; then
    if [ -L "$DST" ]; then
        echo "错误：目标占位 defconfig 是符号链接：$DST" >&2
        exit 1
    fi
    if [ -e "$DST" ]; then
        if [ -f "$DST" ]; then
            echo "已存在，不覆盖：$DST"
            exit 0
        fi
        echo "错误：目标占位 defconfig 存在但不是普通文件：$DST" >&2
        exit 1
    fi
    echo "错误：写入占位 defconfig 失败：$DST" >&2
    exit 1
fi
rm -f -- "$TMP"
TMP=""

echo "已生成占位 defconfig：$DST"
echo "警告：该配置来自 QEMU virt，仅用于编译链路验证，不可用于 3A6000 真机启动。"
