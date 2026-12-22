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
#   bash scripts/loongarch/audit-unified-image.sh --strict --format json
#   bash scripts/loongarch/audit-unified-image.sh --update-baseline
#   bash scripts/loongarch/audit-unified-image.sh --root /root/oh --repo /path/to/repo
#   bash scripts/loongarch/audit-unified-image.sh \
#       --root scripts/loongarch/tests/fixtures/unified-image/oh \
#       --repo scripts/loongarch/tests/fixtures/unified-image/repo --strict
#
# --format json 输出 schema=shuyuan.unified-image-hardcode-audit.v1 的单对象，
# 供 CI/门禁消费；text 输出保持原格式不变。fixture 测试：
#   bash scripts/loongarch/tests/test-audit-unified-image.sh

set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
OH_ROOT=/root/oh
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
STRICT=0
UPDATE_BASELINE=0
FORMAT=text
BASELINE="$SCRIPT_DIR/unified-image-hardcodes.baseline"

while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { echo "missing value for --root" >&2; exit 2; }
            OH_ROOT="$2"; shift 2 ;;
        --repo)
            [ $# -ge 2 ] || { echo "missing value for --repo" >&2; exit 2; }
            REPO_ROOT="$2"; shift 2 ;;
        --baseline)
            [ $# -ge 2 ] || { echo "missing value for --baseline" >&2; exit 2; }
            BASELINE="$2"; shift 2 ;;
        --format)
            [ $# -ge 2 ] || { echo "missing value for --format" >&2; exit 2; }
            FORMAT="$2"; shift 2 ;;
        --strict) STRICT=1; shift ;;
        --update-baseline) UPDATE_BASELINE=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

case "$FORMAT" in
    text|json) ;;
    *) echo "unknown format: $FORMAT (expected: text|json)" >&2; exit 2 ;;
esac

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
    local file="$1" line text token normalized code
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        code="${text%%//*}"
        printf '%s' "$code" | grep -qE 'module[[:space:]]*=[[:space:]]*"rockchip,rk3568_chip"' || continue
        normalized=$(printf '%s' "$code" | tr -d '[:space:]' | sed 's/[,;]*$//')
        add_hit "hdf-root-model" "$file" "$line" "$normalized"
    done < <(grep -nE 'module[[:space:]]*=[[:space:]]*"rockchip,rk3568_chip"' "$file" 2>/dev/null || true)
    while IFS=: read -r line text; do
        code="${text%%//*}"
        token=$(printf '%s\n' "$code" | grep -oE 'rk3568_[a-z0-9_]+\.hcs' | head -1 || true)
        [ -n "$token" ] && add_hit "hdf-rk3568-include" "$file" "$line" "$token"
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

json_escape() {
    local s="$1" out="" c code i
    local LC_ALL=C
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        case "$c" in
            \\) out+='\\' ;;
            \") out+='\"' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            *)
                printf -v code '%d' "'$c" 2>/dev/null || code=0
                if [ "$code" -ge 0 ] && [ "$code" -lt 32 ]; then
                    printf -v c '\\u%04x' "$code"
                fi
                out+="$c" ;;
        esac
    done
    printf '%s' "$out"
}

# 基线比较
declare -A BASE=()
if [ -f "$BASELINE" ]; then
    while IFS= read -r line; do
        [ -n "$line" ] && BASE["$line"]=1
    done < "$BASELINE"
fi

BASELINE_HITS=0
NEW_HITS=0
declare -a HIT_CLASS=() HIT_SIG=() HIT_SCOPE=() HIT_TOKEN=() HIT_LOC=()

if [ "$FORMAT" = "text" ]; then
    echo "# 统一镜像硬编码审计"
    echo "# root: $OH_ROOT"
    echo "# repo: $REPO_ROOT"
    echo "# baseline: $BASELINE"
    echo "# date: $(date -Iseconds)"
    echo
fi

for msg in "${MESSAGES[@]:-}"; do
    [ -z "$msg" ] && continue
    sig=${msg%%@@*}
    loc=${msg#*@@}
    if [ -n "${BASE[$sig]:-}" ]; then
        BASELINE_HITS=$((BASELINE_HITS + 1))
        HIT_CLASS+=("baseline")
        if [ "$FORMAT" = "text" ]; then
            printf 'BASELINE  %-28s %s\n' "$sig" "$loc"
        fi
    else
        NEW_HITS=$((NEW_HITS + 1))
        HIT_CLASS+=("new")
        if [ "$FORMAT" = "text" ]; then
            printf 'NEW       %-28s %s\n' "$sig" "$loc"
        fi
    fi
    HIT_SIG+=("$sig")
    HIT_SCOPE+=("${sig%%|*}")
    HIT_TOKEN+=("${sig#*|}")
    HIT_LOC+=("$loc")
done

BASELINE_UPDATED=false
if [ "$UPDATE_BASELINE" -eq 1 ]; then
    if [ -L "$BASELINE" ]; then
        echo "ERROR: baseline path is a symlink, refusing write-through: $BASELINE" >&2
        exit 1
    fi
    if [ -e "$BASELINE" ] && [ ! -f "$BASELINE" ]; then
        echo "ERROR: baseline path is not a regular file: $BASELINE" >&2
        exit 1
    fi
    BASE_PARENT=$(dirname "$BASELINE")
    if [ ! -d "$BASE_PARENT" ]; then
        echo "ERROR: baseline directory not found: $BASE_PARENT" >&2
        exit 1
    fi
    BASE_TMP=$(mktemp "$BASE_PARENT/.unified-image-baseline.XXXXXX") || {
        echo "ERROR: cannot create temporary baseline in $BASE_PARENT" >&2
        exit 1
    }
    cleanup_baseline_tmp() {
        if [ -n "${BASE_TMP:-}" ] && [ -e "$BASE_TMP" ]; then
            rm -f -- "$BASE_TMP"
        fi
    }
    trap cleanup_baseline_tmp EXIT
    if ! printf '%s\n' "${SIGS[@]:-}" | sed '/^$/d' | LC_ALL=C sort -u > "$BASE_TMP"; then
        echo "ERROR: failed to generate baseline: $BASELINE" >&2
        exit 1
    fi
    if [ -e "$BASELINE" ]; then
        if ! chmod --reference="$BASELINE" "$BASE_TMP"; then
            echo "ERROR: failed to preserve baseline mode: $BASELINE" >&2
            exit 1
        fi
    else
        if ! chmod 0644 "$BASE_TMP"; then
            echo "ERROR: failed to set baseline mode: $BASELINE" >&2
            exit 1
        fi
    fi
    if [ -L "$BASELINE" ]; then
        echo "ERROR: baseline path became a symlink, refusing write-through: $BASELINE" >&2
        exit 1
    fi
    if ! mv -f -- "$BASE_TMP" "$BASELINE"; then
        echo "ERROR: failed to replace baseline: $BASELINE" >&2
        exit 1
    fi
    BASE_TMP=""
    BASELINE_UPDATED=true
fi

STATUS=pass
if [ "$STRICT" -eq 1 ] && [ "$NEW_HITS" -gt 0 ]; then
    STATUS=fail
fi

emit_json() {
    local i=0 n=${#HIT_SIG[@]}
    local strict_json=false
    [ "$STRICT" -eq 1 ] && strict_json=true
    printf '{\n'
    printf '  "schema": "shuyuan.unified-image-hardcode-audit.v1",\n'
    printf '  "date": "%s",\n' "$(json_escape "$(date -Iseconds)")"
    printf '  "oh_root": "%s",\n' "$(json_escape "$OH_ROOT")"
    printf '  "repo_root": "%s",\n' "$(json_escape "$REPO_ROOT")"
    printf '  "baseline": "%s",\n' "$(json_escape "$BASELINE")"
    printf '  "strict": %s,\n' "$strict_json"
    printf '  "status": "%s",\n' "$STATUS"
    printf '  "baseline_hits": %d,\n' "$BASELINE_HITS"
    printf '  "new_hits": %d,\n' "$NEW_HITS"
    printf '  "total_hits": %d,\n' "$((BASELINE_HITS + NEW_HITS))"
    printf '  "baseline_updated": %s,\n' "$BASELINE_UPDATED"
    printf '  "hits": ['
    for ((i = 0; i < n; i++)); do
        [ "$i" -gt 0 ] && printf ','
        printf '\n    {"class": "%s", "scope": "%s", "token": "%s", "signature": "%s", "location": "%s"}' \
            "${HIT_CLASS[$i]}" \
            "$(json_escape "${HIT_SCOPE[$i]}")" \
            "$(json_escape "${HIT_TOKEN[$i]}")" \
            "$(json_escape "${HIT_SIG[$i]}")" \
            "$(json_escape "${HIT_LOC[$i]}")"
    done
    if [ "$n" -gt 0 ]; then
        printf '\n  '
    fi
    printf ']\n'
    printf '}\n'
}

if [ "$FORMAT" = "json" ]; then
    emit_json
else
    echo
    echo "BASELINE_HITS=$BASELINE_HITS"
    echo "NEW_HITS=$NEW_HITS"
    echo "TOTAL_HITS=$((BASELINE_HITS + NEW_HITS))"
    if [ "$UPDATE_BASELINE" -eq 1 ]; then
        echo "BASELINE_UPDATED=$BASELINE"
    fi
fi

if [ "$UPDATE_BASELINE" -eq 1 ]; then
    exit 0
fi

if [ "$STRICT" -eq 1 ] && [ "$NEW_HITS" -gt 0 ]; then
    exit 1
fi
exit 0
