#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 统一镜像硬编码审计：找出仍把板卡/分区/HDF 模板写死的位置。
# 只读，不修改被审计文件。
#
# 基线机制：
#   scripts/loongarch/unified-image-hardcodes.baseline 记录“已知且暂时接受”的硬编码。
#   --strict 只对**基线之外的新增硬编码**返回 1；基线内的命中单独计数，
#   避免把“审计通过”误解为“硬编码已清零”。
#   签名是 scope + token，不含完整文件路径：同一 token 被复制到另一文件
#   不会单独报 NEW；它拦的是“新板名/新分区/新模板”，不是“重复行”。
#
# 用法：
#   bash scripts/loongarch/audit-unified-image.sh
#   bash scripts/loongarch/audit-unified-image.sh --strict
#   bash scripts/loongarch/audit-unified-image.sh --update-baseline
#   bash scripts/loongarch/audit-unified-image.sh --root /root/oh --repo /path/to/repo

set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
OH_ROOT=/root/oh
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
STRICT=0
UPDATE_BASELINE=0
BASELINE="$SCRIPT_DIR/unified-image-hardcodes.baseline"

while [ $# -gt 0 ]; do
    case "$1" in
        --root) OH_ROOT="$2"; shift 2 ;;
        --repo) REPO_ROOT="$2"; shift 2 ;;
        --baseline) BASELINE="$2"; shift 2 ;;
        --strict) STRICT=1; shift ;;
        --update-baseline) UPDATE_BASELINE=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [ ! -d "$OH_ROOT" ]; then
    echo "ERROR: OH_ROOT not found: $OH_ROOT" >&2
    echo "该审计依赖 OpenHarmony 源码树；CI 没有 /root/oh 时不要静默跳过。" >&2
    exit 2
fi
if [ ! -d "$REPO_ROOT" ]; then
    echo "ERROR: REPO_ROOT not found: $REPO_ROOT" >&2
    exit 2
fi

declare -a SIGS=()
declare -a MESSAGES=()

add_hit() {
    local scope="$1" file="$2" line="$3" token="$4"
    local sig="$scope|$token"
    local existing
    for existing in "${SIGS[@]:-}"; do
        [ "$existing" = "$sig" ] && return 0
    done
    SIGS+=("$sig")
    MESSAGES+=("$sig@@$file:$line")
}

scan_grub() {
    local file="$1" line text token trimmed
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        trimmed="${text#"${text%%[![:space:]]*}"}"
        case "$trimmed" in \#*) continue ;; esac
        token=$(printf '%s\n' "$text" | grep -oE 'hardware=[a-zA-Z0-9_]+' | head -1 || true)
        [ -n "$token" ] && add_hit "grub-hardware" "$file" "$line" "$token"
        while IFS= read -r token; do
            [ -n "$token" ] && add_hit "grub-fixed-mount" "$file" "$line" "$token"
        done < <(printf '%s\n' "$text" | grep -oE '/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+' || true)
    done < <(grep -nE 'hardware=[a-zA-Z0-9_]+|/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+' "$file" 2>/dev/null || true)
}

scan_hdf() {
    local file="$1" line text normalized
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        normalized=$(printf '%s' "$text" | tr -d '[:space:]' | sed 's/[,;]*$//')
        add_hit "hdf-root-model" "$file" "$line" "$normalized"
    done < <(grep -nE 'module[[:space:]]*=[[:space:]]*"rockchip,rk3568_chip"' "$file" 2>/dev/null || true)
    while IFS=: read -r line text; do
        text=$(printf '%s' "$text" | grep -oE 'rk3568_[a-z0-9_]+\.hcs' | head -1 || true)
        [ -n "$text" ] && add_hit "hdf-rk3568-include" "$file" "$line" "$text"
    done < <(grep -nE 'rk3568_[a-z0-9_]+\.hcs' "$file" 2>/dev/null || true)
}

scan_product() {
    local file="$1" scope="$2" line text normalized
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        normalized=$(printf '%s' "$text" | tr -d '[:space:]' | sed 's/[,;]*$//')
        add_hit "product-name:$scope" "$file" "$line" "$normalized"
    done < <(grep -nE '"product_name"[[:space:]]*:[[:space:]]*"ls3a5000"' "$file" 2>/dev/null || true)
    while IFS=: read -r line text; do
        normalized=$(printf '%s' "$text" | tr -d '[:space:]' | sed 's/[,;]*$//')
        add_hit "product-board:$scope" "$file" "$line" "$normalized"
    done < <(grep -nE '"board"[[:space:]]*:[[:space:]]*"ls3a5000"' "$file" 2>/dev/null || true)
    while IFS=: read -r line text; do
        normalized=$(printf '%s' "$text" | tr -d '[:space:]' | sed 's/[,;]*$//')
        add_hit "product-build-path:$scope" "$file" "$line" "$normalized"
    done < <(grep -nE '"device_build_path"[[:space:]]*:[[:space:]]*"device/board/loongson/ls3a5000"' "$file" 2>/dev/null || true)
}

scan_fstab() {
    local file="$1" line text token trimmed
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        trimmed="${text#"${text%%[![:space:]]*}"}"
        case "$trimmed" in \#*) continue ;; esac
        while IFS= read -r token; do
            [ -n "$token" ] && add_hit "fstab-fixed-dev" "$file" "$line" "$token"
        done < <(printf '%s\n' "$text" | grep -oE '/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+' || true)
    done < <(grep -nE '/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+' "$file" 2>/dev/null || true)
}

# 1. GRUB 启动参数：hardware= 与固定分区号
for f in "$REPO_ROOT"/release/*/grub.cfg "$OH_ROOT"/device/board/loongson/*/kernel/grub.cfg; do
    scan_grub "$f"
done

# 2. HDF 根节点与平台配置：RK3568 模板
for f in "$OH_ROOT"/vendor/loongson/*/hdf_config/khdf/hdf.hcs; do
    scan_hdf "$f"
done

# 3. 产品配置：产品名/板名/构建路径写死
for f in "$OH_ROOT"/vendor/loongson/*/config.json; do
    scan_product "$f" "$(basename "$(dirname "$f")")"
done

# 4. fstab：固定块设备路径
for f in "$OH_ROOT"/device/board/loongson/*/cfg/fstab.*; do
    scan_fstab "$f"
done

# 基线比较
declare -A BASE=()
if [ -f "$BASELINE" ]; then
    while IFS= read -r line; do
        [ -n "$line" ] && BASE["$line"]=1
    done < "$BASELINE"
fi

BASELINE_HITS=0
NEW_HITS=0
echo "# 统一镜像硬编码审计"
echo "# root: $OH_ROOT"
echo "# repo: $REPO_ROOT"
echo "# baseline: $BASELINE"
echo "# date: $(date -Iseconds)"
echo

for msg in "${MESSAGES[@]:-}"; do
    [ -z "$msg" ] && continue
    sig=${msg%%@@*}
    loc=${msg#*@@}
    if [ -n "${BASE[$sig]:-}" ]; then
        BASELINE_HITS=$((BASELINE_HITS + 1))
        printf 'BASELINE  %-28s %s\n' "$sig" "$loc"
    else
        NEW_HITS=$((NEW_HITS + 1))
        printf 'NEW       %-28s %s\n' "$sig" "$loc"
    fi
done

echo
echo "BASELINE_HITS=$BASELINE_HITS"
echo "NEW_HITS=$NEW_HITS"
echo "TOTAL_HITS=$((BASELINE_HITS + NEW_HITS))"

if [ "$UPDATE_BASELINE" -eq 1 ]; then
    printf '%s\n' "${SIGS[@]:-}" | sed '/^$/d' | sort -u > "$BASELINE"
    echo "BASELINE_UPDATED=$BASELINE"
    exit 0
fi

if [ "$STRICT" -eq 1 ] && [ "$NEW_HITS" -gt 0 ]; then
    exit 1
fi
exit 0
