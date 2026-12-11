#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# audit-loongson-hdf-template.sh
#
# 扫描龙芯产品 HDF 配置里残留的非龙芯模板标记（RK3568 / HiSilicon / AP6275 等）。
# 公开的 ls3a5000 / loongpc 产品都带着同一套 RK3568 HDF 模板；这个脚本用来把
# “看起来有 HDF 目录”与“HDF 真的板级化”区分开。
#
# 用法：
#   sh audit-loongson-hdf-template.sh [VENDOR_ROOT]
#   sh audit-loongson-hdf-template.sh vendor/loongson
#   sh audit-loongson-hdf-template.sh vendor/loongson --strict
#
# 默认退出码 0；--strict 时只要发现任一标记就退出 1，便于 CI 卡口。

set -u
LC_ALL=C
export LC_ALL

ROOT="${1:-vendor/loongson}"
STRICT=0
if [ "${2:-}" = "--strict" ]; then
    STRICT=1
fi

if [ ! -d "$ROOT" ]; then
    echo "not found: $ROOT" >&2
    exit 2
fi

FOUND=0
TOKENS="rockchip rk3568 hi3881 ap6275 hisi mali ispserver"

echo "HDF template audit: $ROOT"
echo

for token in $TOKENS; do
    files=$(grep -Ril --include='*.hcs' --include='*.hcb' \
        --include='*.gn' --include='Makefile' "$token" "$ROOT" 2>/dev/null || true)
    count=$(printf '%s\n' "$files" | sed '/^$/d' | wc -l | tr -d ' ')
    printf '%-10s %s\n' "$token" "$count"
    if [ "$count" -gt 0 ]; then
        FOUND=1
        printf '%s\n' "$files" | sed 's/^/  /'
    fi
done

echo
if [ "$STRICT" -eq 1 ] && [ "$FOUND" -eq 1 ]; then
    exit 1
fi
exit 0
