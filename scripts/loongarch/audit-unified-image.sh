#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 统一镜像硬编码审计：找出仍把板卡/分区/HDF 模板写死的位置。
# 只读，不修改任何文件。默认审计 /root/oh 与仓库 release/。
#
# 用法：
#   bash scripts/loongarch/audit-unified-image.sh [--root /root/oh] [--strict]
#
# --strict 时，发现任何命中返回 1；用于未来“统一镜像”门禁。

set -uo pipefail

OH_ROOT=/root/oh
REPO_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STRICT=0

while [ $# -gt 0 ]; do
    case "$1" in
        --root) OH_ROOT="$2"; shift 2 ;;
        --strict) STRICT=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

HITS=0
report() {
    local kind="$1" file="$2" line="$3" text="$4"
    printf '%-22s %s:%s  %s\n' "$kind" "$file" "$line" "$text"
    HITS=$((HITS + 1))
}

scan_file() {
    local kind="$1" file="$2" pattern="$3"
    [ -f "$file" ] || return 0
    while IFS=: read -r line text; do
        report "$kind" "$file" "$line" "$(echo "$text" | sed 's/^[[:space:]]*//')"
    done < <(grep -nE "$pattern" "$file" 2>/dev/null || true)
}

echo "# 统一镜像硬编码审计"
echo "# root: $OH_ROOT"
echo "# repo: $REPO_ROOT"
echo "# date: $(date -Iseconds)"
echo

# 1. GRUB 启动参数：hardware= 与固定分区号
for f in "$REPO_ROOT"/release/*/grub.cfg "$OH_ROOT"/device/board/loongson/*/kernel/grub.cfg; do
    scan_file "grub-hardware" "$f" 'hardware=[a-zA-Z0-9_]+'
    scan_file "grub-fixed-mount" "$f" '/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+'
done

# 2. HDF 根节点与平台配置：RK3568 模板
for f in "$OH_ROOT"/vendor/loongson/*/hdf_config/khdf/hdf.hcs; do
    scan_file "hdf-root-model" "$f" 'module[[:space:]]*=[[:space:]]*"rockchip,rk3568_chip"'
    scan_file "hdf-rk3568-include" "$f" 'rk3568_[a-z0-9_]+\.hcs'
done

# 3. 产品配置：产品名/板名/构建路径写死
for f in "$OH_ROOT"/vendor/loongson/*/config.json; do
    scan_file "product-name" "$f" '"product_name"[[:space:]]*:[[:space:]]*"ls3a5000"'
    scan_file "product-board" "$f" '"board"[[:space:]]*:[[:space:]]*"ls3a5000"'
    scan_file "product-build-path" "$f" '"device_build_path"[[:space:]]*:[[:space:]]*"device/board/loongson/ls3a5000"'
done

# 4. fstab：固定块设备路径
for f in "$OH_ROOT"/device/board/loongson/*/cfg/fstab.*; do
    scan_file "fstab-fixed-dev" "$f" '/dev/block/(nvme|mmcblk|sd)[a-z0-9]+p?[0-9]+'
done

echo
echo "HITS=$HITS"
if [ "$STRICT" -eq 1 ] && [ "$HITS" -gt 0 ]; then
    exit 1
fi
exit 0