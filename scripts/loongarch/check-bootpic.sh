#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：bootpic.zip 必须是真实 ZIP，不能是 Git LFS 指针；
# config.json 必须是合法 JSON 对象且 FrameRate 为整数 30 或 60。
# 依赖：unzip、python3；缺少任一工具直接 FAIL，不再 WARN 放行。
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

command -v unzip >/dev/null 2>&1 || fail "未安装 unzip，无法验证 ZIP 完整性与 config.json；请安装 unzip 后复验"
unzip -t "$BOOTPIC" >/dev/null 2>&1 || fail "$BOOTPIC 不是可解压的 ZIP"
config=$(unzip -p "$BOOTPIC" config.json 2>/dev/null || true)
[ -n "$config" ] || fail "$BOOTPIC 缺少 config.json"

command -v python3 >/dev/null 2>&1 || fail "未安装 python3，无法结构化校验 config.json；请安装 python3 后复验"
PY_CHECK='import json, sys
try:
    data = json.load(sys.stdin)
except Exception as exc:
    print("config.json 不是合法 JSON：" + str(exc))
    sys.exit(1)
if not isinstance(data, dict):
    print("config.json 顶层不是 JSON 对象")
    sys.exit(1)
fr = data.get("FrameRate")
if type(fr) is not int or fr not in (30, 60):
    print("FrameRate 不是整数 30 或 60：" + repr(fr))
    sys.exit(1)'
if ! reason=$(printf '%s' "$config" | python3 -c "$PY_CHECK" 2>&1); then
    fail "$BOOTPIC 的 config.json 校验失败：${reason:-<无详情>}"
fi
echo "[PASS] $BOOTPIC 是真实 ZIP（${size} B），config.json 合法且 FrameRate 为整数 30/60"
