#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 从安装 U 盘（或已挂载目录）收集营室失败报告包到仓库 install-logs/。
# 用法:
#   bash scripts/installer/collect-install-log.sh --from-path /media/user/USB/SY-LOGS
#   bash scripts/installer/collect-install-log.sh --device /dev/sdb1   # FAT32 ESP，只读挂载
#   ... --note "3A6000 首次安装，NVMe 写盘后报错"
# 收集完成后用 upload-install-log.sh 提交。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
DEST_ROOT="$REPO_ROOT/install-logs"
FROM_PATH=""
DEVICE=""
NOTE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --from-path) FROM_PATH=${2:-}; shift 2 ;;
        --device) DEVICE=${2:-}; shift 2 ;;
        --note) NOTE=${2:-}; shift 2 ;;
        -h|--help) sed -n '4,10p' "$0"; exit 0 ;;
        *) echo "ERROR: unknown argument $1" >&2; exit 2 ;;
    esac
done

[ -n "$FROM_PATH" ] || [ -n "$DEVICE" ] || { echo "ERROR: need --from-path or --device" >&2; exit 2; }
mkdir -p "$DEST_ROOT"

TMP_MNT=""
cleanup() {
    if [ -n "$TMP_MNT" ] && mountpoint -q "$TMP_MNT"; then
        umount "$TMP_MNT" || true
    fi
    if [ -n "$TMP_MNT" ]; then rmdir "$TMP_MNT" 2>/dev/null || true; fi
}
trap cleanup EXIT

if [ -n "$DEVICE" ]; then
    TMP_MNT=$(mktemp -d /tmp/sy-log-mnt.XXXXXX)
    mount -t vfat -o ro "$DEVICE" "$TMP_MNT"
    FROM_PATH="$TMP_MNT"
fi

if [ -d "$FROM_PATH/SY-LOGS" ]; then
    SRC="$FROM_PATH/SY-LOGS"
elif [ "$(basename "$FROM_PATH")" = "SY-LOGS" ]; then
    SRC="$FROM_PATH"
else
    echo "ERROR: $FROM_PATH does not look like SY-LOGS (missing marker dir/file)" >&2
    exit 2
fi

COUNT=0
for d in "$SRC"/*; do
    [ -d "$d" ] || continue
    BASE=$(basename "$d")
    DEST="$DEST_ROOT/$BASE"
    n=1
    while [ -e "$DEST" ]; do
        n=$((n + 1))
        DEST="$DEST_ROOT/$BASE-$n"
    done
    mkdir -p "$DEST"
    cp -a "$d"/. "$DEST"/
    {
        printf '{\n'
        printf '  "report_id": "%s",\n' "$(basename "$DEST")"
        printf '  "collected_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '  "host": "%s",\n' "$(uname -n 2>/dev/null || echo unknown)"
        printf '  "collector": "collect-install-log.sh",\n'
        printf '  "source": "%s",\n' "$(echo "$DEVICE" | sed 's/"/\\"/g')"
        printf '  "note": "%s"\n' "$(echo "$NOTE" | sed 's/"/\\"/g')"
        printf '}\n'
    } > "$DEST/collected.json"
    echo "collected: ${DEST#$REPO_ROOT/}"
    COUNT=$((COUNT + 1))
done

if [ "$COUNT" -eq 0 ]; then
    echo "ERROR: no report found under $SRC" >&2
    exit 3
fi

echo "SY_LOG_COLLECTED count=$COUNT dir=$DEST_ROOT"
echo "next: bash scripts/installer/upload-install-log.sh install-logs/<report-id>"