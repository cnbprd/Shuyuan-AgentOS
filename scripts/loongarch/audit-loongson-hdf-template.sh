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
#   sh audit-loongson-hdf-template.sh [VENDOR_ROOT] [--strict]
#   sh audit-loongson-hdf-template.sh vendor/loongson
#   sh audit-loongson-hdf-template.sh --strict vendor/loongson
#
# 默认退出码 0；--strict 时只要发现任一标记就退出 1，便于 CI 卡口。
# 参数错误、根目录不存在或扫描命令失败时退出 2，不把“没扫成”当成“没问题”。

set -u
LC_ALL=C
export LC_ALL

usage() {
    echo "用法：sh $0 [VENDOR_ROOT] [--strict]" >&2
}

ROOT=""
STRICT=0
ROOT_SET=0
for arg in "$@"; do
    case "$arg" in
        --strict)
            STRICT=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --*)
            echo "未知参数：$arg" >&2
            usage
            exit 2
            ;;
        *)
            if [ "$ROOT_SET" -eq 1 ]; then
                echo "多余参数：$arg" >&2
                usage
                exit 2
            fi
            ROOT="$arg"
            ROOT_SET=1
            ;;
    esac
done
ROOT="${ROOT:-vendor/loongson}"

if [ ! -d "$ROOT" ]; then
    echo "not found: $ROOT" >&2
    exit 2
fi

FOUND=0
TOKENS="rockchip rk3568 hi3881 ap6275 hisi mali ispserver"

ERRFILE=$(mktemp "${TMPDIR:-/tmp}/shuyuan-hdf-audit.XXXXXX") || {
    echo "无法创建审计临时文件" >&2
    exit 2
}
cleanup() {
    rm -f "$ERRFILE"
}
trap cleanup 0
trap 'cleanup; exit 130' HUP INT TERM

echo "HDF template audit: $ROOT"
echo

for token in $TOKENS; do
    # 按标识符边界匹配，避免 mali 命中 normalized/maling 之类的误报；
    # 型号/厂商前缀允许后续 _、数字或 s 等后缀（如 ap6275s、rk3568_uart）。
    case "$token" in
        mali)
            pattern='(^|[^[:alnum:]])mali([^[:alpha:]]|$)'
            ;;
        hisi)
            pattern='(^|[^[:alnum:]])hisi(licon)?([^[:alpha:]]|$)'
            ;;
        *)
            pattern="(^|[^[:alnum:]])${token}"
            ;;
    esac

    : > "$ERRFILE"
    files=$(grep -ril -E \
        --include='*.hcs' --include='*.hcb' \
        --include='*.gn' --include='Makefile' \
        -e "$pattern" "$ROOT" 2>"$ERRFILE")
    rc=$?
    if [ "$rc" -gt 1 ]; then
        echo "审计失败：grep 执行出错（rc=$rc，token=$token）" >&2
        cat "$ERRFILE" >&2
        exit 2
    fi
    if [ "$rc" -eq 1 ]; then
        files=""
    fi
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