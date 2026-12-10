#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：bootpic.zip 必须是真实 ZIP，不能是 Git LFS 指针。
# 用法：bash check-bootpic.sh [OHOS_ROOT]
set -euo pipefail

ROOT="${1:-/root/oh}"
BOOTPIC="$ROOT/foundation/graphic/graphic_2d/frameworks/bootanimation/data/bootpic.zip"

fail() {
    echo "[FAIL] $*" >&2
    exit 1
}

[ -f "$BOOTPIC" ] || fail "缺少 $BOOTPIC"

size=$(stat -c '%s' "$BOOTPIC" 2>/dev/null || stat -f '%z' "$BOOTPIC")
if [ "$size" -lt 1024 ] && head -c 64 "$BOOTPIC" | grep -q '^version https://git-lfs'; then
    fail "$BOOTPIC 仍是 Git LFS 指针（${size} B）。先在该仓库执行 git lfs pull，或换成本地真实 zip。"
fi

if command -v unzip >/dev/null 2>&1; then
    unzip -t "$BOOTPIC" >/dev/null 2>&1 || fail "$BOOTPIC 不是可解压的 ZIP"
    config=$(unzip -p "$BOOTPIC" config.json 2>/dev/null || true)
    [ -n "$config" ] || fail "$BOOTPIC 缺少 config.json"
    echo "$config" | grep -Eq '"FrameRate"[[:space:]]*:[[:space:]]*(30|60)([^0-9]|$)' \
        || fail "$BOOTPIC 的 config.json 未声明合法的 FrameRate=30/60"
    echo "[PASS] $BOOTPIC 是真实 ZIP（${size} B），config.json 的 FrameRate 为 30/60"
else
    echo "[WARN] 未安装 unzip，只检查了 LFS 指针；请安装 unzip 后复验 ZIP 完整性" >&2
fi
