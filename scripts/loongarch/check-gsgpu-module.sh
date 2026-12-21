#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：gsgpu.ko 是否能被目标内核加载。
#
# 检查项：
#   1. ELF 是 LoongArch 64-bit；
#   2. vermagic 含 6.6.76 与 LOONGARCH；
#   3. depends 的每个模块在目标 .config 中末次状态为 =y 或 =m；
#      未知依赖无法映射到 CONFIG_* 时直接 FAIL，不降级为 WARN 放行；
#   4. A 路线测试内核必须关掉 CONFIG_DRM_LOONGSON（避免 lsdc 先绑定 7A2000）；
#   5. CONFIG_FB_EFI=y 作为 gsgpu 失败时的文本控制台回退。
#
# 用法：
#   bash scripts/loongarch/check-gsgpu-module.sh <gsgpu.ko> <kernel.config>
#
# 说明：<kernel.config> 必须是完整 .config（make olddefconfig 之后），
# 不是 defconfig 片段。脚本只读，不修改模块或配置。

set -u

MODULE="${1:-}"
KCONFIG="${2:-}"

if [ -z "$MODULE" ] || [ -z "$KCONFIG" ]; then
    echo "用法：bash scripts/loongarch/check-gsgpu-module.sh <gsgpu.ko> <kernel.config>" >&2
    exit 2
fi
if [ ! -f "$MODULE" ]; then
    echo "FAIL: 模块不存在：$MODULE" >&2
    exit 2
fi
if [ ! -f "$KCONFIG" ]; then
    echo "FAIL: 内核配置不存在：$KCONFIG" >&2
    exit 2
fi
if ! command -v readelf >/dev/null 2>&1; then
    echo "FAIL: 缺少 readelf" >&2
    exit 2
fi

fail=0
warn=0

pass() { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; fail=$((fail + 1)); }
warning() { echo "WARN: $*"; warn=$((warn + 1)); }

config_last_line() {
    # 同时识别启用行和 "# CONFIG_X is not set"；取文件里最后一次出现，
    # 对齐 Kconfig 语义（重复行时最后一项生效），避免旧启用行掩盖后来关闭。
    grep -E "^$1=|^# $1 is not set$" "$KCONFIG" 2>/dev/null | tail -1
}

config_value() {
    local line
    line="$(config_last_line "$1")"
    case "$line" in
        "$1="*) printf '%s\n' "${line#*=}" ;;
        *) printf '\n' ;;
    esac
}

config_enabled() {
    # 只看末次状态；y 或 m 都算“目标内核里有这个能力”
    local line
    line="$(config_last_line "$1")"
    case "$line" in
        "$1=y"|"$1=m") return 0 ;;
        *) return 1 ;;
    esac
}

echo "== gsgpu module gate =="
echo "module: $MODULE"
echo "config: $KCONFIG"

# 1. ELF 架构
FILE_OUT="$(file -b "$MODULE" 2>/dev/null || true)"
case "$FILE_OUT" in
    *"ELF 64-bit"*"LoongArch"*) pass "ELF 64-bit LoongArch" ;;
    *) bad "不是 LoongArch 64-bit ELF：$FILE_OUT" ;;
esac

# 2. vermagic
VERMAGIC="$(readelf -p .modinfo "$MODULE" 2>/dev/null | sed -n 's/.*vermagic=//p' | head -1 | sed 's/[[:space:]]*$//')"
if [ -z "$VERMAGIC" ]; then
    bad "读不到 vermagic"
else
    echo "  vermagic: $VERMAGIC"
    case "$VERMAGIC" in
        *"6.6.76"*"LOONGARCH"*) pass "vermagic 匹配 6.6.76 / LoongArch" ;;
        *) bad "vermagic 不含 6.6.76 或 LOONGARCH" ;;
    esac
fi

# 3. depends 的模块是否在目标 .config 中
DEPENDS="$(readelf -p .modinfo "$MODULE" 2>/dev/null | sed -n 's/.*depends=//p' | head -1 | sed 's/[[:space:]]*$//')"
echo "  depends: ${DEPENDS:-<none>}"
if [ -n "$DEPENDS" ]; then
    IFS=',' read -r -a DEPS <<< "$DEPENDS"
    for dep in "${DEPS[@]}"; do
        dep="$(echo "$dep" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        [ -z "$dep" ] && continue
        case "$dep" in
            drm_ttm_helper) sym=CONFIG_DRM_TTM_HELPER ;;
            gpu-sched)      sym=CONFIG_DRM_SCHED ;;
            drm_buddy)      sym=CONFIG_DRM_BUDDY ;;
            ttm)            sym=CONFIG_DRM_TTM ;;
            regmap-i2c)     sym=CONFIG_REGMAP_I2C ;;
            *)
                bad "未知依赖 $dep，无法映射到 CONFIG_*；拒绝放行（请补映射后再验证）"
                continue
                ;;
        esac
        if config_enabled "$sym"; then
            pass "依赖 $dep <- $sym=$(config_value "$sym")"
        else
            bad "依赖 $dep 缺 $sym（目标 .config 未启用）"
        fi
    done
fi

# 4. A 路线测试内核必须关掉 lsdc
if config_enabled CONFIG_DRM_LOONGSON; then
    bad "CONFIG_DRM_LOONGSON=$(config_value CONFIG_DRM_LOONGSON) 仍开启；A 路线测试内核应关闭它，避免 lsdc 先绑定 7A2000"
else
    pass "CONFIG_DRM_LOONGSON 未开启"
fi

# 5. 文本控制台回退
if [ "$(config_value CONFIG_FB_EFI)" = "y" ]; then
    pass "CONFIG_FB_EFI=y（gsgpu 失败时仍有 EFI 文本控制台）"
else
    warning "CONFIG_FB_EFI 不是 y；gsgpu probe 失败时可能没有显示回退"
fi

# 6. 如果 .config 里没有 SCHED/BUDDY，但 AMDGPU=m，说明还没 olddefconfig；
#    这不是最终可判定的 .config，给出提示而不是假装通过。
if ! config_enabled CONFIG_DRM_SCHED || ! config_enabled CONFIG_DRM_BUDDY; then
    if [ "$(config_value CONFIG_DRM_AMDGPU)" = "m" ]; then
        warning "AMDGPU=m 已开但 SCHED/BUDDY 未出现，可能还没 make olddefconfig"
    fi
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "RESULT: PASS（$fail FAIL, $warn WARN）"
    exit 0
else
    echo "RESULT: FAIL（$fail FAIL, $warn WARN）"
    exit 1
fi
