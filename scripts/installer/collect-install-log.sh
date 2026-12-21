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

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r/\\r/g' \
        | awk 'BEGIN { ORS = "" } NR > 1 { printf "%s", "\\n" } { printf "%s", $0 }'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --from-path)
            [ $# -ge 2 ] || { echo "ERROR: --from-path requires a value" >&2; exit 2; }
            FROM_PATH=$2; shift 2 ;;
        --device)
            [ $# -ge 2 ] || { echo "ERROR: --device requires a value" >&2; exit 2; }
            DEVICE=$2; shift 2 ;;
        --note)
            [ $# -ge 2 ] || { echo "ERROR: --note requires a value" >&2; exit 2; }
            NOTE=$2; shift 2 ;;
        -h|--help) sed -n '4,10p' "$0"; exit 0 ;;
        *) echo "ERROR: unknown argument $1" >&2; exit 2 ;;
    esac
done

[ -n "$FROM_PATH" ] || [ -n "$DEVICE" ] || { echo "ERROR: need --from-path or --device" >&2; exit 2; }
if [ -n "$FROM_PATH" ] && [ -n "$DEVICE" ]; then
    echo "ERROR: --from-path and --device are mutually exclusive" >&2
    exit 2
fi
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
    # 该内核只内建 cp437、默认 cp936；脚本可能运行在同样精简的宿主/PE 环境，
    # 显式指定 iocharset/codepage，避免 mount 因 “codepage cp936 not found” 失败。
    mount -t vfat -o ro,iocharset=utf8,codepage=437 "$DEVICE" "$TMP_MNT"
    FROM_PATH="$TMP_MNT"
fi

if [ -L "$FROM_PATH/SY-LOGS" ]; then
    echo "ERROR: $FROM_PATH/SY-LOGS is a symlink, refusing to collect" >&2
    exit 2
elif [ -d "$FROM_PATH/SY-LOGS" ]; then
    SRC="$FROM_PATH/SY-LOGS"
elif [ -L "$FROM_PATH" ]; then
    echo "ERROR: $FROM_PATH is a symlink, refusing to collect" >&2
    exit 2
elif [ "$(basename "$FROM_PATH")" = "SY-LOGS" ]; then
    SRC="$FROM_PATH"
else
    echo "ERROR: $FROM_PATH does not look like SY-LOGS (missing marker dir/file)" >&2
    exit 2
fi

COUNT=0
for d in "$SRC"/*; do
    [ -d "$d" ] || continue
    # 报告包来自不可信的 U 盘/外部目录：目录或内部任意条目是符号链接、
    # 或者含设备/FIFO/套接字等特殊文件，都可能把宿主机文件拷进 install-logs 并随后被上传。
    if [ -L "$d" ]; then
        echo "ERROR: refusing symlink report entry: $d" >&2
        exit 2
    fi
    BASE=$(basename "$d")
    # 与 upload-install-log.sh / log-receiver.py 的 REPORT_ID_RE 保持同一口径。
    if ! [[ "$BASE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
        echo "ERROR: invalid report directory name: $BASE" >&2
        exit 2
    fi
    UNSAFE=$(find "$d" -mindepth 1 \( -type l -o \( ! -type f ! -type d \) \) -print -quit)
    if [ -n "$UNSAFE" ]; then
        echo "ERROR: refusing report $BASE: contains symlink or special file: $UNSAFE" >&2
        exit 2
    fi
    # 来源是不可信 U 盘：先量体积再拷，避免超大报告把宿主机磁盘写满。
    # 与 upload-install-log.sh 的 20 MiB 入库上限同口径。
    REPORT_KB=$(du -sk "$d" | cut -f1)
    if [ "${REPORT_KB:-0}" -gt 20480 ]; then
        echo "ERROR: refusing report $BASE: ${REPORT_KB} KiB exceeds 20480 KiB upload limit" >&2
        exit 2
    fi
    DEST="$DEST_ROOT/$BASE"
    n=1
    while [ -e "$DEST" ]; do
        n=$((n + 1))
        DEST="$DEST_ROOT/$BASE-$n"
    done
    mkdir -p "$DEST"
    if ! cp -a "$d"/. "$DEST"/; then
        rm -rf "$DEST"
        echo "ERROR: failed to copy report $BASE (partial destination removed)" >&2
        exit 2
    fi
    # 先把源包里可能存在的 collected.json 符号链接移除，避免重定向覆盖到宿主机任意文件。
    rm -f "$DEST/collected.json"
    {
        printf '{\n'
        printf '  "report_id": "%s",\n' "$(json_escape "$(basename "$DEST")")"
        printf '  "collected_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '  "host": "%s",\n' "$(json_escape "$(uname -n 2>/dev/null || echo unknown)")"
        printf '  "collector": "collect-install-log.sh",\n'
        printf '  "source": "%s",\n' "$(json_escape "$DEVICE")"
        printf '  "note": "%s"\n' "$(json_escape "$NOTE")"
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