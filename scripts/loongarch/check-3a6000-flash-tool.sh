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

# 只承认未被注释的生效行；注释里保留旧命令不能算补丁已打。
active_has_literal() {
    local needle="$1" line code
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        # 去掉行尾注释，避免 `: # echo ... | fdisk` 这类行内注释假通过。
        code="${line%%#*}"
        [[ -z "${code//[[:space:]]/}" ]] && continue
        [[ "$code" == *"$needle"* ]] && return 0
    done < "$FLASH"
    return 1
}

required_line=""
while IFS= read -r line; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ "$line" =~ ^[[:space:]]*REQUIRED_TOOLS=\( ]]; then
        required_line="${line%%#*}"
        break
    fi
done < "$FLASH"

if [ -z "$required_line" ]; then
    say_fail "未找到生效的 REQUIRED_TOOLS=(...) 赋值（注释行不算）"
else
    required_padded=" ${required_line//[()]/ } "
    if [[ "$required_padded" == *" partprobe "* ]]; then
        say_ok "REQUIRED_TOOLS 已包含 partprobe"
    else
        say_fail "REQUIRED_TOOLS 未包含 partprobe（分区后刷新设备节点可能失败）"
    fi
    if [[ "$required_padded" == *" blockdev "* ]]; then
        say_ok "REQUIRED_TOOLS 已包含 blockdev"
    else
        say_fail "REQUIRED_TOOLS 未包含 blockdev（容量/写入校验会直接失败）"
    fi
fi

TYPE_CMD='echo -e "t\n${part_num}\n${type}\nw" | fdisk "$device"'
if active_has_literal "$TYPE_CMD"; then
    say_ok "partition_device() 会显式写入 GPT type 码"
else
    say_fail "partition_device() 未写 GPT type 码（注释里的命令不算）；p1 会落成默认 8300，UEFI 找不到 ESP"
fi

# 只提取 write_images_to_device() 函数体中未被注释的行。
active_write="$(awk '
    /^[[:space:]]*write_images_to_device\(\)/ { in_fn=1 }
    in_fn && /^}/ { exit }
    in_fn && !/^[[:space:]]*#/ { print }
' "$FLASH")"

if [ -z "$active_write" ]; then
    say_fail "未找到 write_images_to_device() 函数体（无法确认分区号推进）"
else
    if grep -Fq 'local part_num=0' <<< "$active_write" \
        && grep -Fq 'part_num=$((part_num + 1))' <<< "$active_write"; then
        say_ok "write_images_to_device() 分区号随循环推进"
    else
        say_fail "write_images_to_device() 未在 continue 前推进 part_num；-p 跳过后会写错分区"
    fi

    # 确认自增发生在 part_dev 赋值之前，且只使用循环头自增。
    if awk '
        /local part_num=0/ { zero=NR }
        /part_num=\$\(\(part_num \+ 1\)\)/ { inc=NR }
        /local part_dev="\$\{device\}\$\{part_sep\}\$\{part_num\}"/ { dev=NR }
        END { exit !(zero && inc && dev && zero < inc && inc < dev) }
    ' <<< "$active_write"; then
        say_ok "part_num 自增顺序正确（先自增，再算 part_dev）"
    else
        say_fail "part_num 自增不在 part_dev 赋值之前，跳过分区时仍可能错位"
    fi

    if grep -Eq '^[[:space:]]*\(\([[:space:]]*part_num[[:space:]]*\+\+[[:space:]]*\)\)' <<< "$active_write"; then
        say_fail "write_images_to_device() 仍保留 ((part_num++))；与循环头自增叠加会把 p1/p2/p3 写成错位分区"
    else
        say_ok "write_images_to_device() 未重复自增 part_num"
    fi
fi

# 配置必须是对象、partitions 非空数组，且每项 type 为 4 位十六进制。
# 旧版只校验“能打印出的 type”，partitions 为空或 name 里带 = 都能假通过。
config_errors=""
config_checked=0

if command -v jq >/dev/null 2>&1; then
    if config_errors=$(jq -r '
        if type != "object" then "顶层不是对象"
        elif (.partitions | type) != "array" then "partitions 不是数组"
        elif (.partitions | length) == 0 then "partitions 为空"
        else
            .partitions[] |
            if type != "object" then "分区项不是对象: " + tojson
            elif (.type | type) != "string" then
                "分区类型不是字符串: " + ((.name // "?") | tostring) + " type=" + (.type | tojson)
            elif (.type | test("^[0-9A-Fa-f]{4}$") | not) then
                "类型码无效: " + ((.name // "?") | tostring) + " type=" + .type
            else empty end
        end
    ' "$CONF" 2>&1); then
        config_checked=1
    else
        say_fail "partition_config.json JSON 解析失败：$config_errors"
        config_errors=""
    fi
elif command -v python3 >/dev/null 2>&1; then
    say_warn "未安装 jq，改用 python3 校验 partition_config.json；刷机前仍需按 00-prepare-env.sh 安装 jq"
    if config_errors=$(python3 - "$CONF" 2>&1 <<'PY'
import json
import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:
    print(f"JSON 解析失败: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(data, dict):
    print("顶层不是对象")
elif not isinstance(data.get("partitions"), list):
    print("partitions 不是数组")
elif len(data["partitions"]) == 0:
    print("partitions 为空")
else:
    for idx, part in enumerate(data["partitions"]):
        if not isinstance(part, dict):
            print(f"partitions[{idx}] 不是对象")
            continue
        name = part.get("name", "?")
        ptype = part.get("type")
        if not isinstance(ptype, str):
            print(f"分区类型不是字符串: {name} type={ptype!r}")
        elif not re.fullmatch(r"[0-9A-Fa-f]{4}", ptype):
            print(f"类型码无效: {name} type={ptype}")
PY
    ); then
        config_checked=1
    else
        say_fail "partition_config.json JSON 解析失败：$config_errors"
        config_errors=""
    fi
else
    say_fail "jq 与 python3 都不可用，无法校验 partition_config.json"
fi

if [ "$config_checked" -eq 1 ]; then
    if [ -z "$config_errors" ]; then
        say_ok "partition_config.json 有效：partitions 非空且 type 均为 4 位十六进制"
    else
        while IFS= read -r line; do
            [ -n "$line" ] && say_fail "partition_config.json 配置无效：$line"
        done <<< "$config_errors"
    fi
fi

if [ "$fail" -ne 0 ]; then
    echo "[RESULT] FAIL: $fail 项；不要拿这个脚本去刷真机" >&2
    exit 1
fi

echo "[RESULT] PASS: 3A6000 刷机脚本已具备 GPT 类型码与跳过分区安全递增"