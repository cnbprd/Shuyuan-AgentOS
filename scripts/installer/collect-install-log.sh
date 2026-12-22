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

# 路径解析放到参数解析之后：--help 和参数错误路径不依赖 dirname 等外部命令，
# 在最小 PATH/救援环境下也能打印帮助或给出统一错误。
SCRIPT_DIR=""
REPO_ROOT=""
DEST_ROOT=""
FROM_PATH=""
DEVICE=""
NOTE=""
FROM_SET=0
DEVICE_SET=0
NOTE_SET=0
TMP_MNT=""
STAGING=""
SCAN_REASON=""

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 2
}

die_io() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' \
        '从安装 U 盘（或已挂载目录）收集营室失败报告包到仓库 install-logs/。' \
        '用法:' \
        '  bash scripts/installer/collect-install-log.sh --from-path /media/user/USB/SY-LOGS' \
        '  bash scripts/installer/collect-install-log.sh --device /dev/sdb1   （FAT32 ESP，只读挂载）' \
        '  ... --note "3A6000 首次安装，NVMe 写盘后报错"' \
        '收集完成后用 upload-install-log.sh 提交。'
}

has_control() {
    local value=$1
    local LC_ALL=C
    [[ "$value" == *[[:cntrl:]]* ]]
}

require_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || die_io "missing host tool: $c"
    done
}

json_escape() {
    # 逐字节按 JSON 规则转义：反斜杠/引号/换行/回车/制表/退格/换页显式转义，
    # 其余 U+0000..U+001F 控制字符转 \u00XX（NUL 无法存在 bash 变量中）。
    local s=$1 out="" c code esc i
    local LC_ALL=C
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        case "$c" in
            '\') out+='\\' ;;
            '"') out+='\"' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            $'\b') out+='\b' ;;
            $'\f') out+='\f' ;;
            *)
                printf -v code '%d' "'$c"
                if [ "$code" -lt 32 ]; then
                    printf -v esc '\\u%04x' "$code"
                    out+=$esc
                else
                    out+=$c
                fi
                ;;
        esac
    done
    printf '%s' "$out"
}

# 冲突时生成合法且不超过 128 字符的报告目录名（对齐 REPORT_ID_RE）。
# 旧写法直接拼 "$BASE-$n"：BASE 长 127/128 时得到 129/130 字符，收集能落盘，
# 但 upload-install-log.sh / log-receiver.py 会以 invalid report directory name 拒收。
report_dest_name() {
    local base="$1" n="$2" suffix keep
    suffix="-$n"
    keep=$((128 - ${#suffix}))
    printf '%s%s\n' "${base:0:keep}" "${suffix}"
}

# 四件套必须存在、非空、是普通文件，且目录项大小写精确为小写：
# FAT32 挂载大小写不敏感，仅用 [ -f "$dir/META.TXT" ] 可能误接受大写文件名，
# 上传后解包到 ext4 接收端会因缺小写文件被拒收。
required_files_ok() {
    local dir="$1" name entry
    for name in meta.txt install.log dmesg.txt probe.txt; do
        local found=0
        for entry in "$dir"/*; do
            [ -f "$entry" ] || continue
            [ "$(basename -- "$entry")" = "$name" ] || continue
            if [ -s "$entry" ]; then
                found=1
                break
            fi
        done
        [ "$found" -eq 1 ] || return 1
    done
    return 0
}

# 检查报告目录树：符号链接、硬链接、设备/FIFO/套接字一律拒绝。
# 返回 0 安全，1 发现不安全项（SCAN_REASON 为路径），2 扫描失败。
scan_unsafe() {
    local dir=$1 found
    SCAN_REASON=""
    if ! found=$(find "$dir" -mindepth 1 \
        \( -type l -o \( -type f -links +1 \) -o \( ! -type f ! -type d \) \) \
        -print -quit 2>/dev/null); then
        SCAN_REASON="cannot scan report tree"
        return 2
    fi
    if [ -n "$found" ]; then
        SCAN_REASON="$found"
        return 1
    fi
    return 0
}

# 目录路径必须存在、为目录、且任意一级都不经过符号链接。输出解析后的物理绝对路径。
resolve_physical_dir() {
    local label="$1" raw="$2" varname="$3" logical physical
    [ -n "$raw" ] || die "$label must not be empty"
    if has_control "$raw"; then
        die "$label contains control characters"
    fi
    case "$raw" in
        -*) die "$label must not start with '-'" ;;
    esac
    if [ -L "$raw" ]; then
        die "$label is a symlink: $raw"
    fi
    if [ ! -d "$raw" ]; then
        die "$label does not exist or is not a directory: $raw"
    fi
    logical=$(CDPATH= cd -L -- "$raw" 2>/dev/null && pwd -L) || die "$label cannot be resolved: $raw"
    physical=$(CDPATH= cd -P -- "$raw" 2>/dev/null && pwd -P) || die "$label cannot be resolved: $raw"
    if [ "$logical" != "$physical" ]; then
        die "$label contains a symbolic link component, refusing to collect: $raw"
    fi
    [ -n "$physical" ] || die "$label cannot be resolved: $raw"
    printf -v "$varname" '%s' "$physical"
}

# 不创建任何文件，只检查目标目录现状与路径链；真正建目录延迟到首个合法报告。
validate_dest_root() {
    [ -n "$REPO_ROOT" ] && [ "$REPO_ROOT" != "/" ] || die_io "invalid repository root: $REPO_ROOT"
    [ -d "$REPO_ROOT" ] || die_io "repository root is not a directory: $REPO_ROOT"
    if [ -L "$DEST_ROOT" ]; then
        die "destination is a symlink, refusing to write: $DEST_ROOT"
    fi
    if [ -e "$DEST_ROOT" ] && [ ! -d "$DEST_ROOT" ]; then
        die "destination is not a directory, refusing to write: $DEST_ROOT"
    fi
}

ensure_dest_root() {
    if [ ! -d "$DEST_ROOT" ]; then
        mkdir -p -- "$DEST_ROOT" || die_io "cannot create destination directory: $DEST_ROOT"
    fi
    if [ -L "$DEST_ROOT" ] || [ ! -d "$DEST_ROOT" ]; then
        die "destination is not a safe directory: $DEST_ROOT"
    fi
    local real
    real=$(CDPATH= cd -P -- "$DEST_ROOT" 2>/dev/null && pwd -P) || die_io "cannot resolve destination: $DEST_ROOT"
    if [ "$real" != "$DEST_ROOT" ]; then
        die "destination resolves through a symlink: $DEST_ROOT"
    fi
}

cleanup() {
    set +e
    if [ -n "${STAGING:-}" ]; then
        rm -rf -- "$STAGING" 2>/dev/null
    fi
    if [ -n "${TMP_MNT:-}" ] && mountpoint -q "$TMP_MNT" 2>/dev/null; then
        umount -- "$TMP_MNT" 2>/dev/null || printf 'WARN: failed to unmount %s\n' "$TMP_MNT" >&2
    fi
    if [ -n "${TMP_MNT:-}" ]; then
        rmdir -- "$TMP_MNT" 2>/dev/null
    fi
}
trap cleanup EXIT

# 参数解析：拒绝空值、重复选项、与 --help 混用以及未知参数。
while [ $# -gt 0 ]; do
    case "$1" in
        --from-path)
            [ $# -ge 2 ] || die "--from-path requires a value"
            [ -n "$2" ] || die "--from-path requires a non-empty value"
            [ "$FROM_SET" -eq 0 ] || die "--from-path specified more than once"
            FROM_PATH=$2
            FROM_SET=1
            shift 2 ;;
        --device)
            [ $# -ge 2 ] || die "--device requires a value"
            [ -n "$2" ] || die "--device requires a non-empty value"
            [ "$DEVICE_SET" -eq 0 ] || die "--device specified more than once"
            DEVICE=$2
            DEVICE_SET=1
            shift 2 ;;
        --note)
            [ $# -ge 2 ] || die "--note requires a value"
            [ -n "$2" ] || die "--note requires a non-empty value"
            [ "$NOTE_SET" -eq 0 ] || die "--note specified more than once"
            NOTE=$2
            NOTE_SET=1
            shift 2 ;;
        -h|--help)
            if [ "$#" -ne 1 ] || [ "$FROM_SET" -ne 0 ] || [ "$DEVICE_SET" -ne 0 ] || [ "$NOTE_SET" -ne 0 ]; then
                die "--help cannot be combined with other arguments"
            fi
            usage
            exit 0 ;;
        *)
            die "unknown argument: $1" ;;
    esac
done

[ "$FROM_SET" -eq 1 ] || [ "$DEVICE_SET" -eq 1 ] || die "need --from-path or --device"
if [ "$FROM_SET" -eq 1 ] && [ "$DEVICE_SET" -eq 1 ]; then
    die "--from-path and --device are mutually exclusive"
fi

case "$0" in
    */*) SCRIPT_DIR_PART=${0%/*} ;;
    *) SCRIPT_DIR_PART=. ;;
esac
SCRIPT_DIR=$(cd -P -- "$SCRIPT_DIR_PART" && pwd -P) || die_io "cannot resolve script directory"
REPO_ROOT=$(cd -P -- "$SCRIPT_DIR/../.." && pwd -P) || die_io "cannot resolve repository root"
DEST_ROOT="$REPO_ROOT/install-logs"

require_cmd mkdir mktemp find wc tr cp chmod rm mv date uname basename dirname realpath awk
if [ "$DEVICE_SET" -eq 1 ]; then
    require_cmd mount mountpoint umount rmdir
fi

validate_dest_root

if [ "$FROM_SET" -eq 1 ]; then
    resolve_physical_dir "--from-path" "$FROM_PATH" FROM_ABS
    if [ -L "$FROM_ABS/SY-LOGS" ]; then
        die "$FROM_ABS/SY-LOGS is a symlink, refusing to collect"
    elif [ -d "$FROM_ABS/SY-LOGS" ]; then
        resolve_physical_dir "SY-LOGS" "$FROM_ABS/SY-LOGS" SRC
    elif [ "$(basename -- "$FROM_ABS")" = "SY-LOGS" ]; then
        SRC="$FROM_ABS"
    else
        die "$FROM_ABS does not look like SY-LOGS (missing marker dir/file)"
    fi
    SOURCE_VALUE="$SRC"
else
    if has_control "$DEVICE"; then
        die "--device contains control characters"
    fi
    case "$DEVICE" in
        */) die "--device must name a device, not a directory: $DEVICE" ;;
        /dev/*) ;;
        *) die "--device must be an absolute path under /dev: $DEVICE" ;;
    esac
    DEV_ABS=$(realpath -m -s -- "$DEVICE") || die "--device cannot be resolved: $DEVICE"
    case "$DEV_ABS" in
        /dev/*/*) die "--device must name a device directly under /dev: $DEVICE" ;;
        /dev/sd[a-z]*|/dev/vd[a-z]*|/dev/hd[a-z]*|/dev/xvd[a-z]*|/dev/nvme[0-9]*|/dev/mmcblk[0-9]*|/dev/loop[0-9]*) ;;
        /dev/*) die "--device is not a supported whole-disk/partition device path: $DEVICE" ;;
        *) die "--device escapes /dev: $DEVICE" ;;
    esac
    if [ -L "$DEVICE" ] || [ -L "$DEV_ABS" ]; then
        die "--device is a symlink, refusing to mount: $DEVICE"
    fi
    if [ -e "$DEVICE" ] && [ ! -b "$DEVICE" ]; then
        die "--device is not a block device: $DEVICE"
    fi
    TMP_MNT=$(mktemp -d /tmp/sy-log-mnt.XXXXXX) || die_io "cannot create temporary mount directory"
    if [ -L "$TMP_MNT" ] || [ ! -d "$TMP_MNT" ]; then
        die_io "temporary mount directory is not safe: $TMP_MNT"
    fi
    # 该内核只内建 cp437、默认 cp936；显式指定 iocharset/codepage。
    if ! mount -t vfat -o ro,iocharset=utf8,codepage=437 -- "$DEV_ABS" "$TMP_MNT"; then
        die_io "failed to mount $DEV_ABS read-only"
    fi
    resolve_physical_dir "mounted SY-LOGS" "$TMP_MNT/SY-LOGS" SRC
    SOURCE_VALUE="$DEV_ABS"
fi

COUNT=0
SKIPPED=0
for d in "$SRC"/*; do
    # 先判符号链接，再判目录：悬空链接或指向普通文件的链接不会通过 [ -d ]，
    # 不能静默忽略，否则来源目录里混入链接报告时会被当作“没有报告”或漏记 skipped。
    if [ -L "$d" ]; then
        echo "ERROR: refusing symlink report entry: $d (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    [ -d "$d" ] || continue
    BASE=$(basename -- "$d")
    if ! [[ "$BASE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
        echo "ERROR: invalid report directory name: $BASE (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    SCAN_RC=0
    scan_unsafe "$d" || SCAN_RC=$?
    if [ "$SCAN_RC" -eq 2 ]; then
        die_io "cannot scan report $BASE: $SCAN_REASON"
    elif [ "$SCAN_RC" -eq 1 ]; then
        echo "ERROR: refusing report $BASE: contains symlink, hardlink or special file: $SCAN_REASON (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 先做条目数与字节数上限，避免海量小文件把 required_files_ok 的四次遍历拖死。
    if ! MEMBER_COUNT=$(find "$d" -mindepth 1 -printf '.' | wc -c | tr -d '[:space:]'); then
        die_io "cannot count entries in report $BASE"
    fi
    if ! [[ "$MEMBER_COUNT" =~ ^[0-9]+$ ]]; then
        die_io "invalid entry count for report $BASE: $MEMBER_COUNT"
    fi
    if [ "$MEMBER_COUNT" -gt 198 ]; then
        echo "ERROR: refusing report $BASE: $MEMBER_COUNT entries exceed 198 member limit (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if ! REPORT_BYTES=$(find "$d" -type f -printf '%s\n' | awk '{s+=$1} END{printf "%d\n", s+0}'); then
        die_io "cannot size report $BASE"
    fi
    if ! [[ "$REPORT_BYTES" =~ ^[0-9]+$ ]]; then
        die_io "invalid byte count for report $BASE: $REPORT_BYTES"
    fi
    if [ "$REPORT_BYTES" -gt $((20 * 1024 * 1024)) ]; then
        echo "ERROR: refusing report $BASE: $REPORT_BYTES bytes exceeds 20 MiB upload limit (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if ! required_files_ok "$d"; then
        echo "ERROR: refusing report $BASE: missing/empty required files meta.txt/install.log/dmesg.txt/probe.txt (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if [ -e "$d/collected.json" ] && [ ! -f "$d/collected.json" ]; then
        echo "ERROR: refusing report $BASE: collected.json is not a regular file (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    # staging 放在仓库根（与 install-logs 同一文件系统）而不是目标目录：
    # 这样只有通过全部校验与 collected.json 体积复核的报告才会创建 install-logs，
    # 被拒绝/竞态的报告不会在目标下留下半成品目录。
    STAGING=$(mktemp -d "$REPO_ROOT/.sy-log-collect.XXXXXX") || die_io "cannot create staging directory"
    if [ -L "$STAGING" ] || [ ! -d "$STAGING" ]; then
        die_io "staging directory is not safe: $STAGING"
    fi
    if ! cp -a -- "$d"/. "$STAGING"/; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "failed to copy report $BASE (staging removed)"
    fi
    # 复制后重新检查 staging：防止校验与拷贝之间被换成符号链接/硬链接/特殊文件。
    SCAN_RC=0
    scan_unsafe "$STAGING" || SCAN_RC=$?
    if [ "$SCAN_RC" -eq 2 ]; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "cannot scan staged report $BASE"
    elif [ "$SCAN_RC" -eq 1 ]; then
        echo "ERROR: refusing report $BASE: staged copy contains symlink, hardlink or special file: $SCAN_REASON (skipped)" >&2
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # cp -a 会把源目录权限一并套到 staging 上；只读来源会让后续写 collected.json 失败。
    if ! chmod u+rwx -- "$STAGING"; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "cannot make staging writable for $BASE (staging removed)"
    fi
    if ! required_files_ok "$STAGING"; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        echo "ERROR: report $BASE incomplete after copy (staging removed, skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 源条目上限 198，加上 collected.json 后固定不超过 199。这里先完成目标目录
    # 冲突命名，确保写入 collected.json 时 report_id 与最终目录名一致。
    ensure_dest_root
    DEST="$DEST_ROOT/$BASE"
    n=1
    # 悬空符号链接对 [ -e ] 为假；只用 -e 会把已有悬空链接当作空位。
    while [ -e "$DEST" ] || [ -L "$DEST" ]; do
        n=$((n + 1))
        [ "$n" -le 10000 ] || die_io "too many report name collisions for $BASE"
        DEST="$DEST_ROOT/$(report_dest_name "$BASE" "$n")"
    done
    # 源包里已有 collected.json 就用本次收集元数据覆盖；来源已确认无符号链接和特殊文件。
    rm -f -- "$STAGING/collected.json" || {
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "failed to replace collected.json for $BASE (staging removed)"
    }
    # 注意不能用 `if ! { ...; } > 文件; then`：bash 在复合命令重定向失败时
    # 会让 `!` 后的条件走向假分支并继续执行，旧版因此曾静默成功但没写 collected.json。
    if {
        printf '{\n'
        printf '  "report_id": "%s",\n' "$(json_escape "$(basename -- "$DEST")")"
        printf '  "collected_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '  "host": "%s",\n' "$(json_escape "$(uname -n 2>/dev/null || echo unknown)")"
        printf '  "collector": "collect-install-log.sh",\n'
        printf '  "source": "%s",\n' "$(json_escape "$SOURCE_VALUE")"
        printf '  "note": "%s"\n' "$(json_escape "$NOTE")"
        printf '}\n'
    } > "$STAGING/collected.json"; then
        :
    else
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "failed to write collected.json for $BASE (staging removed)"
    fi
    # 20 MiB 上限按最终入库内容的文件字节总和计算；staging 再数一次成员数与体积。
    if ! STAGING_MEMBERS=$(find "$STAGING" -mindepth 1 -printf '.' | wc -c | tr -d '[:space:]'); then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "cannot count staged entries for $BASE"
    fi
    if ! [[ "$STAGING_MEMBERS" =~ ^[0-9]+$ ]]; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "invalid staged entry count for $BASE: $STAGING_MEMBERS"
    fi
    if [ "$STAGING_MEMBERS" -gt 199 ]; then
        echo "ERROR: refusing report $BASE: ${STAGING_MEMBERS} staged entries exceed 199 member limit (skipped)" >&2
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if ! STAGING_BYTES=$(find "$STAGING" -type f -printf '%s\n' | awk '{s+=$1} END{printf "%d\n", s+0}'); then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "cannot size staged report $BASE"
    fi
    if ! [[ "$STAGING_BYTES" =~ ^[0-9]+$ ]]; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "invalid staged byte count for $BASE: $STAGING_BYTES"
    fi
    if [ "$STAGING_BYTES" -gt $((20 * 1024 * 1024)) ]; then
        echo "ERROR: refusing report $BASE: ${STAGING_BYTES} bytes exceeds 20 MiB limit after collected.json (skipped)" >&2
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 最终发布前再次核对目标目录本身，缩小 staging 校验期间目标路径被替换的窗口。
    ensure_dest_root
    if [ -e "$DEST" ] || [ -L "$DEST" ]; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die "destination appeared during collection, refusing to overwrite: $DEST"
    fi
    if ! mv -T -n -- "$STAGING" "$DEST"; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die_io "failed to finalize report $BASE (staging removed)"
    fi
    if [ -e "$STAGING" ] || [ -L "$STAGING" ]; then
        rm -rf -- "$STAGING" 2>/dev/null || true
        STAGING=""
        die "destination appeared during collection, refusing to overwrite: $DEST"
    fi
    STAGING=""
    echo "collected: ${DEST#$REPO_ROOT/}"
    COUNT=$((COUNT + 1))
done

if [ "$COUNT" -eq 0 ]; then
    if [ "$SKIPPED" -gt 0 ]; then
        echo "ERROR: no valid report collected under $SRC ($SKIPPED invalid skipped)" >&2
        exit 2
    fi
    echo "ERROR: no report found under $SRC" >&2
    exit 3
fi

echo "SY_LOG_COLLECTED count=$COUNT dir=$DEST_ROOT"
if [ "$SKIPPED" -gt 0 ]; then
    echo "WARN: skipped $SKIPPED invalid report(s) under $SRC" >&2
fi
echo "next: bash scripts/installer/upload-install-log.sh install-logs/<report-id>"