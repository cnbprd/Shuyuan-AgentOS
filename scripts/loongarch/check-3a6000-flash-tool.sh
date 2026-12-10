#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：3A6000 刷机脚本是否已修掉两个会直接导致首启失败的缺陷。
#   1. partition_device() 是否把 config 的 GPT type 码写进分区表；
#   2. write_images_to_device() 在 -p 跳过时是否仍推进 part_num。
#
# 用法：bash check-3a6000-flash-tool.sh [OHOS_ROOT]
set -euo pipefail

ROOT="${1:-/root/oh}"
TOOL_DIR="$ROOT/vendor/loongson/ls3a5000/tools/flash_tool"
FLASH="$TOOL_DIR/flash.sh"
CONF="$TOOL_DIR/partition_config.json"
fail=0

say_fail() { echo "[FAIL] $*" >&2; fail=$((fail + 1)); }
say_warn() { echo "[WARN] $*" >&2; }
say_ok() { echo "[PASS] $*"; }

[ -f "$FLASH" ] || { echo "[FAIL] 找不到 $FLASH" >&2; exit 1; }
[ -f "$CONF" ] || { echo "[FAIL] 找不到 $CONF" >&2; exit 1; }

bash -n "$FLASH" || say_fail "flash.sh 语法检查失败"

grep -q 'REQUIRED_TOOLS=.*partprobe' "$FLASH" \
    && say_ok "REQUIRED_TOOLS 已包含 partprobe" \
    || say_fail "REQUIRED_TOOLS 未包含 partprobe（分区后刷新设备节点可能失败）"

grep -q 'REQUIRED_TOOLS=.*blockdev' "$FLASH" \
    && say_ok "REQUIRED_TOOLS 已包含 blockdev" \
    || say_fail "REQUIRED_TOOLS 未包含 blockdev（容量/写入校验会直接失败）"

if grep -Fq 'echo -e "t\n${part_num}\n${type}\nw" | fdisk "$device"' "$FLASH"; then
    say_ok "partition_device() 会显式写入 GPT type 码"
else
    say_fail "partition_device() 未写 GPT type 码；p1 会落成默认 8300，UEFI 找不到 ESP"
fi

if grep -Fq 'local part_num=0' "$FLASH" && grep -Fq 'part_num=$((part_num + 1))' "$FLASH"; then
    say_ok "write_images_to_device() 分区号随循环推进"
else
    say_fail "write_images_to_device() 未在 continue 前推进 part_num；-p 跳过后会写错分区"
fi

# 用 awk 确认自增发生在 part_dev 赋值之前，而不是只在文件里存在。
if awk '
    /part_num=\$\(\(part_num \+ 1\)\)/ { inc=NR }
    /local part_dev="\$\{device\}\$\{part_sep\}\$\{part_num\}"/ { dev=NR }
    END { exit !(inc && dev && inc < dev) }
' "$FLASH"; then
    say_ok "part_num 自增顺序正确（先自增，再算 part_dev）"
else
    say_fail "part_num 自增不在 part_dev 赋值之前，跳过分区时仍可能错位"
fi

# 配置里的 type 必须是 4 位十六进制；否则 fdisk t 的输入不可靠。
bad_types=""
if command -v jq >/dev/null 2>&1; then
    bad_types=$(jq -r '.partitions[] | "\(.name)=\(.type)"' "$CONF" | awk -F= '$2 !~ /^[0-9A-Fa-f]{4}$/')
elif command -v python3 >/dev/null 2>&1; then
    say_warn "未安装 jq，改用 python3 校验 partition_config.json；刷机前仍需按 00-prepare-env.sh 安装 jq"
    bad_types=$(python3 - "$CONF" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
for part in data.get("partitions", []):
    ptype = str(part.get("type", ""))
    if not re.fullmatch(r"[0-9A-Fa-f]{4}", ptype):
        print(f"{part.get('name')}={ptype}")
PY
)
else
    say_fail "jq 与 python3 都不可用，无法校验 partition_config.json"
fi
if [ -z "$bad_types" ]; then
    say_ok "partition_config.json 的 type 均为 4 位十六进制"
else
    while IFS= read -r line; do
        [ -n "$line" ] && say_fail "partition_config.json 类型码无效：$line"
    done <<< "$bad_types"
fi

if [ "$fail" -ne 0 ]; then
    echo "[RESULT] FAIL: $fail 项；不要拿这个脚本去刷真机" >&2
    exit 1
fi

echo "[RESULT] PASS: 3A6000 刷机脚本已具备 GPT 类型码与跳过分区安全递增"
