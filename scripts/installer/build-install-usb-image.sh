#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# Build the Shuyuan OS installation USB raw image (GPT: p1 ESP + p2 ext4 payload).
# This only writes regular files; it never opens a host block device.
#
# Environment (same interface as before, but explicit empty values are rejected):
#   RELEASE_DIR   release directory (default: $REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix)
#   OUT_DIR       output directory (default: $REPO_ROOT/release/installer)
#   INITRAMFS     installer initramfs image (default: $OUT_DIR/install-yingshi.img)
#   OUT           output raw image path (default: $OUT_DIR/shuyuan-install-usb.img)
#   ESP_MIB       ESP partition size in MiB, 1..65536 (default: 512)
#   PAYLOAD_MIB   payload partition size in MiB, 1..65536 (default: 2300)
#   PAYLOAD_IMAGE optional existing ext4 payload image reused byte-for-byte as p2 (must be
#                 exactly PAYLOAD_MIB MiB, regular non-symlink file): skips the payload
#                 staging + mkfs step, so an already-built payload can be carried over
#                 without formatting anything (D1077). Unset = build the payload with mkfs.
#   VOLUME_ICON   ESP volume icon (default: <script>/common/shuyuan-volume-icon.ico)
#   VOLUME_LABEL  FAT label / autorun label, [A-Z0-9_]{1,11} (default: SHUYUAN_OS)
#   SOURCE_DATE_EPOCH optional epoch seconds 315532800..4354819198 (1980-01-01..2107-12-31):
#                 pin every in-use ESP FAT directory-entry timestamp (create/access/write)
#                 to this value via normalize-fat-times.py so identical inputs rebuild to a
#                 byte-identical image (D1078). On the default payload path it also pins the
#                 p2 ext4 metadata: fixed filesystem UUID / hash seed, E2FSPROGS_FAKE_TIME for
#                 mke2fs, and normalize-ext4-times.py for every in-use inode timestamp (D1079).
#                 Unset = mtools stamps the current time and mke2fs picks a random UUID.
set -euo pipefail

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

usage_error() {
    printf 'ERROR: %s\n' "$*" >&2
    printf 'usage: build-install-usb-image.sh (no arguments; configure via environment)\n' >&2
    exit 2
}

has_control() {
    local value=$1
    local LC_ALL=C
    [[ "$value" == *[[:cntrl:]]* ]]
}

canonicalize_path() {
    local label=$1 raw=$2 varname=$3 kind=${4:-file}
    [ -n "$raw" ] || die "$label must not be empty"
    if has_control "$raw"; then
        die "$label contains control characters"
    fi
    case "$raw" in
        -*) die "$label must not start with '-'" ;;
    esac
    if [ "$kind" = file ]; then
        case "$raw" in
            */|*/.|*/..) die "$label must name a file: $raw" ;;
        esac
    else
        case "$raw" in
            */.|*/..) die "$label must name a directory: $raw" ;;
        esac
    fi
    local resolved
    if ! resolved=$(realpath -m -s -- "$raw"); then
        die "$label cannot be resolved: $raw"
    fi
    [ -n "$resolved" ] || die "$label cannot be resolved: $raw"
    printf -v "$varname" '%s' "$resolved"
}

read_env() {
    local name=$1 default=$2 varname=$3
    if [ "${!name+x}" = x ]; then
        local value=${!name}
        [ -n "$value" ] || die "$name must not be empty when set"
        printf -v "$varname" '%s' "$value"
    else
        printf -v "$varname" '%s' "$default"
    fi
}

validate_path_components() {
    local label=$1 path=$2
    local rest=${path#/} prefix="" part remaining
    while [ -n "$rest" ]; do
        case "$rest" in
            */*) part=${rest%%/*}; remaining=${rest#*/} ;;
            *) part=$rest; remaining="" ;;
        esac
        if [ -z "$part" ]; then
            rest=$remaining
            continue
        fi
        prefix="$prefix/$part"
        if [ -L "$prefix" ]; then
            die "$label path contains symlink: $prefix"
        fi
        if [ -n "$remaining" ] && { [ -e "$prefix" ] || [ -L "$prefix" ]; }; then
            if [ ! -d "$prefix" ]; then
                die "$label parent is not a directory: $prefix"
            fi
        fi
        rest=$remaining
    done
}

require_regular_nonempty() {
    local label=$1 path=$2
    validate_path_components "$label" "$path"
    if [ -L "$path" ]; then
        die "$label is a symlink: $path"
    fi
    if [ ! -e "$path" ]; then
        die "missing $path"
    fi
    if [ ! -f "$path" ]; then
        die "$label is not a regular file: $path"
    fi
    if [ ! -s "$path" ]; then
        die "$label is empty: $path"
    fi
    if [ ! -r "$path" ]; then
        die "$label is not readable: $path"
    fi
}

validate_positive_int() {
    local label=$1 value=$2 max=$3
    [ -n "$value" ] || die "$label must not be empty"
    case "$value" in
        0) die "$label must be in 1..$max" ;;
        0*) die "$label must not have leading zeros" ;;
        *[!0-9]*) die "$label must be a positive integer: $value" ;;
    esac
    if [ "${#value}" -gt 6 ]; then
        die "$label must be in 1..$max"
    fi
    local number=$((10#$value))
    if [ "$number" -lt 1 ] || [ "$number" -gt "$max" ]; then
        die "$label must be in 1..$max"
    fi
}

validate_label() {
    local value=$1
    case "$value" in
        *[!A-Z0-9_]*) die "VOLUME_LABEL must match [A-Z0-9_]{1,11}: $value" ;;
    esac
    if [ "${#value}" -lt 1 ] || [ "${#value}" -gt 11 ]; then
        die "VOLUME_LABEL must match [A-Z0-9_]{1,11}: $value"
    fi
}

check_target_conflicts() {
    local target=$1 label=$2 other=$3 other_label=$4 path
    if [ -e "$target" ] && [ -e "$other" ] && [ "$target" -ef "$other" ]; then
        die "$label conflicts with $other_label: $other"
    fi
    for path in "${PROTECTED_FILES[@]}"; do
        if [ -e "$target" ] && [ -e "$path" ] && [ "$target" -ef "$path" ]; then
            die "$label conflicts with input file: $path"
        fi
    done
}

validate_output_target() {
    local target=$1 label=$2 other=$3 other_label=$4
    validate_path_components "$label" "$target"
    if [ -e "$target" ] || [ -L "$target" ]; then
        if [ ! -f "$target" ]; then
            die "$label exists and is not a regular file: $target"
        fi
    fi
    check_target_conflicts "$target" "$label" "$other" "$other_label"
}

validate_publish_targets() {
    validate_path_components "OUT" "$OUT"
    validate_path_components "OUT.sha256" "$OUT.sha256"
    local parent=${OUT%/*}
    [ -n "$parent" ] || parent=/
    validate_path_components "OUT parent" "$parent"
    if [ ! -d "$parent" ]; then
        die "OUT parent is not a directory: $parent"
    fi
    if [ -e "$OUT" ] || [ -L "$OUT" ]; then
        [ -f "$OUT" ] || die "OUT exists and is not a regular file: $OUT"
    fi
    if [ -e "$OUT.sha256" ] || [ -L "$OUT.sha256" ]; then
        [ -f "$OUT.sha256" ] || die "OUT.sha256 exists and is not a regular file: $OUT.sha256"
    fi
    check_target_conflicts "$OUT" "OUT" "$OUT.sha256" "OUT.sha256"
    check_target_conflicts "$OUT.sha256" "OUT.sha256" "$OUT" "OUT"
    [ "$OUT" != "$OUT.sha256" ] || die "OUT and OUT.sha256 resolve to the same path"
}

WORK=""
STAGE=""
STAGE_OUT=""
BACKUP_OUT=""
BACKUP_SHA=""
PUBLISH_DIRTY=0
INSTALLED_OUT=0
INSTALLED_SHA=0
HAD_OUT=0
HAD_SHA=0
KEEP_STAGE=0

rollback_publish() {
    if [ "$INSTALLED_OUT" = 1 ]; then
        rm -f -- "$OUT" || { printf 'ERROR: failed to remove partially installed %s\n' "$OUT" >&2; KEEP_STAGE=1; }
        INSTALLED_OUT=0
    fi
    if [ "$INSTALLED_SHA" = 1 ]; then
        rm -f -- "$OUT.sha256" || { printf 'ERROR: failed to remove partially installed %s\n' "$OUT.sha256" >&2; KEEP_STAGE=1; }
        INSTALLED_SHA=0
    fi
    if [ "$HAD_OUT" = 1 ]; then
        if mv -f -T -- "$BACKUP_OUT" "$OUT"; then
            HAD_OUT=0
        else
            printf 'ERROR: failed to restore %s from %s\n' "$OUT" "$BACKUP_OUT" >&2
            KEEP_STAGE=1
        fi
    fi
    if [ "$HAD_SHA" = 1 ]; then
        if mv -f -T -- "$BACKUP_SHA" "$OUT.sha256"; then
            HAD_SHA=0
        else
            printf 'ERROR: failed to restore %s from %s\n' "$OUT.sha256" "$BACKUP_SHA" >&2
            KEEP_STAGE=1
        fi
    fi
    if [ "$KEEP_STAGE" = 0 ]; then
        PUBLISH_DIRTY=0
    fi
}

publish_outputs() {
    validate_publish_targets
    if [ -n "$BACKUP_OUT" ] && { [ -e "$BACKUP_OUT" ] || [ -L "$BACKUP_OUT" ]; }; then
        die "staging path already exists: $BACKUP_OUT"
    fi
    if [ -n "$BACKUP_SHA" ] && { [ -e "$BACKUP_SHA" ] || [ -L "$BACKUP_SHA" ]; }; then
        die "staging path already exists: $BACKUP_SHA"
    fi
    PUBLISH_DIRTY=1
    if [ -e "$OUT" ]; then
        mv -f -T -- "$OUT" "$BACKUP_OUT" || die "cannot back up existing $OUT"
        HAD_OUT=1
    fi
    if [ -e "$OUT.sha256" ]; then
        mv -f -T -- "$OUT.sha256" "$BACKUP_SHA" || die "cannot back up existing $OUT.sha256"
        HAD_SHA=1
    fi
    mv -f -T -- "$STAGE_OUT" "$OUT" || die "cannot install $OUT"
    INSTALLED_OUT=1
    mv -f -T -- "$STAGE_OUT.sha256" "$OUT.sha256" || die "cannot install $OUT.sha256"
    INSTALLED_SHA=1
    PUBLISH_DIRTY=0
    INSTALLED_OUT=0
    INSTALLED_SHA=0
    HAD_OUT=0
    HAD_SHA=0
}

on_exit() {
    local rc=$?
    trap - EXIT
    if [ "$PUBLISH_DIRTY" = 1 ]; then
        rollback_publish
    fi
    if [ "$KEEP_STAGE" = 0 ] && [ -n "$STAGE" ] && [ -d "$STAGE" ] && [ ! -L "$STAGE" ]; then
        rm -rf -- "$STAGE" || true
    fi
    if [ -n "$WORK" ] && [ -d "$WORK" ] && [ ! -L "$WORK" ]; then
        rm -rf -- "$WORK" || true
    fi
    exit "$rc"
}

if [ "$#" -ne 0 ]; then
    usage_error "unexpected argument(s): $*"
fi

trap on_exit EXIT

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)

read_env RELEASE_DIR "$REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix" RAW_RELEASE_DIR
read_env OUT_DIR "$REPO_ROOT/release/installer" RAW_OUT_DIR
read_env PAYLOAD_MIB "2300" PAYLOAD_MIB
read_env ESP_MIB "512" ESP_MIB
read_env VOLUME_ICON "$SCRIPT_DIR/common/shuyuan-volume-icon.ico" RAW_VOLUME_ICON
read_env VOLUME_LABEL "SHUYUAN_OS" VOLUME_LABEL

validate_positive_int PAYLOAD_MIB "$PAYLOAD_MIB" 65536
validate_positive_int ESP_MIB "$ESP_MIB" 65536
validate_label "$VOLUME_LABEL"

canonicalize_path RELEASE_DIR "$RAW_RELEASE_DIR" RELEASE_DIR dir
canonicalize_path OUT_DIR "$RAW_OUT_DIR" OUT_DIR dir
read_env INITRAMFS "$OUT_DIR/install-yingshi.img" RAW_INITRAMFS
read_env OUT "$OUT_DIR/shuyuan-install-usb.img" RAW_OUT
canonicalize_path INITRAMFS "$RAW_INITRAMFS" INITRAMFS file
canonicalize_path VOLUME_ICON "$RAW_VOLUME_ICON" VOLUME_ICON file
canonicalize_path OUT "$RAW_OUT" OUT file

# D1077: PAYLOAD_IMAGE reuse (optional). When set, the payload partition is taken
# byte-for-byte from this file and the payload staging + mkfs step is skipped.
REUSE_PAYLOAD=0
if [ "${PAYLOAD_IMAGE+x}" = x ]; then
    [ -n "$PAYLOAD_IMAGE" ] || die "PAYLOAD_IMAGE must not be empty when set"
    canonicalize_path PAYLOAD_IMAGE "$PAYLOAD_IMAGE" PAYLOAD_IMAGE file
    REUSE_PAYLOAD=1
fi

# D1078: reproducible builds (optional). With SOURCE_DATE_EPOCH set, every in-use
# FAT directory entry of the staged ESP gets the same fixed create/access/write
# time; mtools (mcopy/mlabel) would otherwise stamp "now" and the finished image
# hash would differ on every rebuild. Unset = timestamps stay as mtools wrote them.
PIN_TIMES=0
FAT_NORMALIZE_PY="$SCRIPT_DIR/normalize-fat-times.py"
if [ "${SOURCE_DATE_EPOCH+x}" = x ]; then
    [ -n "$SOURCE_DATE_EPOCH" ] || die "SOURCE_DATE_EPOCH must not be empty when set"
    case "$SOURCE_DATE_EPOCH" in
        *[!0-9]*) die "SOURCE_DATE_EPOCH must be a non-negative integer: $SOURCE_DATE_EPOCH" ;;
    esac
    if [ "${#SOURCE_DATE_EPOCH}" -gt 10 ] || { [ "${#SOURCE_DATE_EPOCH}" -gt 1 ] && [ "${SOURCE_DATE_EPOCH#0}" != "$SOURCE_DATE_EPOCH" ]; }; then
        die "SOURCE_DATE_EPOCH must be within 1980-01-01..2107-12-31 (315532800..4354819198): $SOURCE_DATE_EPOCH"
    fi
    if [ "$((10#$SOURCE_DATE_EPOCH))" -lt 315532800 ] || [ "$((10#$SOURCE_DATE_EPOCH))" -gt 4354819198 ]; then
        die "SOURCE_DATE_EPOCH must be within 1980-01-01..2107-12-31 (315532800..4354819198): $SOURCE_DATE_EPOCH"
    fi
    PIN_TIMES=1
fi

# D1079: the default (non-reuse) payload path gets the same treatment when
# SOURCE_DATE_EPOCH is set: mke2fs runs with this fixed filesystem UUID and hash
# seed plus E2FSPROGS_FAKE_TIME, then normalize-ext4-times.py pins every in-use
# inode timestamp (mke2fs -d would otherwise copy source atime/mtime/ctime and
# stamp "now" into crtime, and its UUID/hash seed are random).
EXT4_NORMALIZE_PY="$SCRIPT_DIR/normalize-ext4-times.py"
PAYLOAD_FS_UUID="c4a1b7e2-9d3f-4e58-8a6c-2f0d5b7e9a31"

if [ "$RELEASE_DIR" = "/" ]; then
    die "RELEASE_DIR must not be /"
fi
if [ "$OUT_DIR" = "/" ]; then
    die "OUT_DIR must not be /"
fi
if [ "$OUT" = "/" ]; then
    die "OUT must name a file"
fi

for tool in mcopy mdel mdir mlabel python3 cp truncate sha256sum mktemp realpath mv mkdir rm chmod ls cat dirname stat; do
    command -v "$tool" >/dev/null || die "missing host tool $tool"
done
MKE2FS_BIN=""
DEBUGFS_BIN=""
if [ "$REUSE_PAYLOAD" = 0 ]; then
    MKE2FS_BIN=$(command -v mke2fs || command -v mkfs.ext4 || true)
    [ -n "$MKE2FS_BIN" ] || die "missing host tool mke2fs/mkfs.ext4"
    if [ "$PIN_TIMES" = 1 ]; then
        DEBUGFS_BIN=$(command -v debugfs || true)
        [ -n "$DEBUGFS_BIN" ] || die "missing host tool debugfs"
    fi
fi

OUT_SHA256="${OUT}.sha256"
OUT_PARENT=${OUT%/*}
[ -n "$OUT_PARENT" ] || OUT_PARENT=/

validate_path_components RELEASE_DIR "$RELEASE_DIR"
if [ ! -d "$RELEASE_DIR" ]; then
    die "RELEASE_DIR is not a directory: $RELEASE_DIR"
fi
if [ ! -r "$RELEASE_DIR" ] || [ ! -x "$RELEASE_DIR" ]; then
    die "RELEASE_DIR is not readable/searchable: $RELEASE_DIR"
fi
validate_path_components OUT_DIR "$OUT_DIR"
if [ -e "$OUT_DIR" ] || [ -L "$OUT_DIR" ]; then
    [ -d "$OUT_DIR" ] || die "OUT_DIR is not a directory: $OUT_DIR"
fi
validate_path_components OUT_PARENT "$OUT_PARENT"
if [ -e "$OUT_PARENT" ] || [ -L "$OUT_PARENT" ]; then
    [ -d "$OUT_PARENT" ] || die "OUT parent is not a directory: $OUT_PARENT"
fi

RELEASE_FILES=(
    "$RELEASE_DIR/efi.img"
    "$RELEASE_DIR/system.img"
    "$RELEASE_DIR/vendor.img"
    "$RELEASE_DIR/eng_system.img"
    "$RELEASE_DIR/vmlinux.efi"
    "$RELEASE_DIR/ramdisk.img"
    "$RELEASE_DIR/flash_tool/partition_config.json"
)
GRUB_CFG="$SCRIPT_DIR/grub-installer.cfg"
MKUSB_PY="$SCRIPT_DIR/mkusb_gpt.py"

require_regular_nonempty "efi.img" "${RELEASE_FILES[0]}"
require_regular_nonempty "system.img" "${RELEASE_FILES[1]}"
require_regular_nonempty "vendor.img" "${RELEASE_FILES[2]}"
require_regular_nonempty "eng_system.img" "${RELEASE_FILES[3]}"
require_regular_nonempty "vmlinux.efi" "${RELEASE_FILES[4]}"
require_regular_nonempty "ramdisk.img" "${RELEASE_FILES[5]}"
require_regular_nonempty "partition_config.json" "${RELEASE_FILES[6]}"
require_regular_nonempty "INITRAMFS" "$INITRAMFS"
require_regular_nonempty "grub-installer.cfg" "$GRUB_CFG"
require_regular_nonempty "VOLUME_ICON" "$VOLUME_ICON"
require_regular_nonempty "mkusb_gpt.py" "$MKUSB_PY"
require_regular_nonempty "normalize-fat-times.py" "$FAT_NORMALIZE_PY"
require_regular_nonempty "normalize-ext4-times.py" "$EXT4_NORMALIZE_PY"

if [ "$REUSE_PAYLOAD" = 1 ]; then
    require_regular_nonempty "PAYLOAD_IMAGE" "$PAYLOAD_IMAGE"
    PAYLOAD_IMAGE_SIZE=$(stat -c '%s' -- "$PAYLOAD_IMAGE") || die "cannot read size of PAYLOAD_IMAGE: $PAYLOAD_IMAGE"
    case "$PAYLOAD_IMAGE_SIZE" in
        ''|*[!0-9]*) die "PAYLOAD_IMAGE has an invalid size: $PAYLOAD_IMAGE_SIZE" ;;
    esac
    EXPECTED_PAYLOAD_BYTES=$((PAYLOAD_MIB * 1024 * 1024))
    if [ "$PAYLOAD_IMAGE_SIZE" -ne "$EXPECTED_PAYLOAD_BYTES" ]; then
        die "PAYLOAD_IMAGE must be exactly PAYLOAD_MIB=$PAYLOAD_MIB MiB ($EXPECTED_PAYLOAD_BYTES bytes): got $PAYLOAD_IMAGE_SIZE bytes"
    fi
fi

PROTECTED_FILES=("${RELEASE_FILES[@]}" "$INITRAMFS" "$GRUB_CFG" "$VOLUME_ICON" "$MKUSB_PY" "$FAT_NORMALIZE_PY" "$EXT4_NORMALIZE_PY" "$SCRIPT_DIR/build-install-usb-image.sh")
if [ "$REUSE_PAYLOAD" = 1 ]; then
    PROTECTED_FILES+=("$PAYLOAD_IMAGE")
fi
validate_output_target "$OUT" "OUT" "$OUT_SHA256" "OUT.sha256"
validate_output_target "$OUT_SHA256" "OUT.sha256" "$OUT" "OUT"
[ "$OUT" != "$OUT_SHA256" ] || die "OUT and OUT.sha256 resolve to the same path"

if ! WORK=$(mktemp -d /tmp/sy-usb-build.XXXXXX); then
    die "cannot create temporary workspace"
fi
mkdir -p -- "$WORK/payload/images" "$WORK/payload/policy" || die "cannot create payload staging directories"
mkdir -p -- "$OUT_DIR" || die "cannot create OUT_DIR: $OUT_DIR"
validate_path_components OUT_DIR "$OUT_DIR"
if [ ! -d "$OUT_DIR" ] || [ -L "$OUT_DIR" ]; then
    die "OUT_DIR is not a directory: $OUT_DIR"
fi

if [ "$REUSE_PAYLOAD" = 1 ]; then
    echo "[1/5] skip payload staging (PAYLOAD_IMAGE reuse): $PAYLOAD_IMAGE"
else
    echo "[1/5] stage payload files"
    cp -- "$RELEASE_DIR/efi.img"        "$WORK/payload/images/efi.img"
    cp -- "$RELEASE_DIR/system.img"     "$WORK/payload/images/system.img"
    cp -- "$RELEASE_DIR/vendor.img"     "$WORK/payload/images/vendor.img"
    cp -- "$RELEASE_DIR/eng_system.img" "$WORK/payload/images/eng_system.img"
    cp -- "$RELEASE_DIR/vmlinux.efi"    "$WORK/payload/images/vmlinux.efi"
    cp -- "$RELEASE_DIR/ramdisk.img"    "$WORK/payload/images/ramdisk.img"
    cp -- "$RELEASE_DIR/flash_tool/partition_config.json" "$WORK/payload/policy/partition.json"
    ( cd -- "$WORK/payload" && sha256sum images/* > SHA256SUMS )
    cat -- "$WORK/payload/SHA256SUMS"
fi

echo "[2/5] build installer ESP from efi.img template"
cp -- "$RELEASE_DIR/efi.img" "$WORK/esp.img"
mdel -i "$WORK/esp.img" ::/ramdisk.img >/dev/null 2>&1 || true
mcopy -o -i "$WORK/esp.img" "$INITRAMFS" ::/install-yingshi.img
mcopy -o -i "$WORK/esp.img" "$GRUB_CFG" ::/boot/grub/grub.cfg
# 标记文件：安装器失败时用它识别“这是枢元安装 U 盘的 ESP”，Windows 收集脚本也用它定位。
printf 'shuyuan-install-usb\nlog_dir=SY-LOGS\n' > "$WORK/SY-INSTALL-TAG"
mcopy -o -i "$WORK/esp.img" "$WORK/SY-INSTALL-TAG" ::/SY-INSTALL-TAG
# 卷标与盘符图标：Windows 资源管理器读取 FAT 根目录 autorun.inf 的 icon= 显示枢元 logo。
mlabel -i "$WORK/esp.img" "::${VOLUME_LABEL}" >/dev/null
printf '[autorun]\r\nicon=.VolumeIcon.ico,0\r\nlabel=%s\r\n' "$VOLUME_LABEL" > "$WORK/autorun.inf"
mcopy -o -i "$WORK/esp.img" "$VOLUME_ICON" ::/.VolumeIcon.ico
mcopy -o -i "$WORK/esp.img" "$WORK/autorun.inf" ::/autorun.inf
MDIR_OUT=$(mdir -i "$WORK/esp.img" ::/)
if [ -n "$MDIR_OUT" ]; then
    while IFS= read -r line; do
        printf '  %s\n' "$line"
    done <<< "$MDIR_OUT"
fi
if [ "$PIN_TIMES" = 1 ]; then
    echo "[2/5] pin ESP FAT timestamps (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)"
    python3 "$FAT_NORMALIZE_PY" --epoch "$SOURCE_DATE_EPOCH" "$WORK/esp.img" || die "cannot pin ESP FAT timestamps"
fi

PAYLOAD_PATH="$WORK/payload.ext4"
if [ "$REUSE_PAYLOAD" = 1 ]; then
    echo "[3/5] reuse PAYLOAD_IMAGE byte-for-byte (${PAYLOAD_MIB} MiB, no mkfs): $PAYLOAD_IMAGE"
    PAYLOAD_PATH="$PAYLOAD_IMAGE"
else
    echo "[3/5] build p2 ext4 payload partition image (${PAYLOAD_MIB} MiB, LABEL=SHUYUAN_PAYLOAD)"
    truncate -s "${PAYLOAD_MIB}M" "$WORK/payload.ext4"
    if [ "$PIN_TIMES" = 1 ]; then
        echo "[3/5] pin p2 ext4 metadata (UUID=$PAYLOAD_FS_UUID, E2FSPROGS_FAKE_TIME=$SOURCE_DATE_EPOCH)"
        E2FSPROGS_FAKE_TIME="$SOURCE_DATE_EPOCH" "$MKE2FS_BIN" -q -t ext4 -F -L SHUYUAN_PAYLOAD \
            -U "$PAYLOAD_FS_UUID" \
            -E "hash_seed=$PAYLOAD_FS_UUID,lazy_itable_init=0,lazy_journal_init=0,nodiscard" \
            -d "$WORK/payload" "$WORK/payload.ext4" \
            || die "cannot build p2 ext4 payload partition image"
        python3 "$EXT4_NORMALIZE_PY" --epoch "$SOURCE_DATE_EPOCH" --debugfs "$DEBUGFS_BIN" "$WORK/payload.ext4" \
            || die "cannot pin p2 ext4 inode timestamps"
    else
        "$MKE2FS_BIN" -q -t ext4 -F -L SHUYUAN_PAYLOAD -d "$WORK/payload" "$WORK/payload.ext4"
    fi
fi

echo "[4/5] assemble GPT raw image (p1 ESP + p2 payload)"
if [ -e "$OUT_PARENT" ] || [ -L "$OUT_PARENT" ]; then
    [ -d "$OUT_PARENT" ] || die "OUT parent is not a directory: $OUT_PARENT"
else
    mkdir -p -- "$OUT_PARENT" || die "cannot create OUT parent directory: $OUT_PARENT"
    validate_path_components OUT_PARENT "$OUT_PARENT"
    [ -d "$OUT_PARENT" ] || die "OUT parent is not a directory: $OUT_PARENT"
fi
if ! STAGE=$(mktemp -d "$OUT_PARENT/.sy-usb-out.XXXXXX"); then
    die "cannot create output staging directory in $OUT_PARENT"
fi
if [ ! -d "$STAGE" ] || [ -L "$STAGE" ]; then
    die "output staging directory is not a regular directory: $STAGE"
fi
STAGE_OUT="$STAGE/shuyuan-install-usb.img"
BACKUP_OUT="$STAGE/backup.out.img"
BACKUP_SHA="$STAGE/backup.out.img.sha256"

if ! MKUSB_STDOUT=$(python3 "$MKUSB_PY" --out "$STAGE_OUT" --esp "$WORK/esp.img" --payload "$PAYLOAD_PATH" --esp-mib "$ESP_MIB"); then
    exit 1
fi
if [ -n "$MKUSB_STDOUT" ]; then
    while IFS= read -r line; do
        printf '%s\n' "${line//"$STAGE_OUT"/"$OUT"}"
    done <<< "$MKUSB_STDOUT"
fi
if [ ! -f "$STAGE_OUT" ] || [ -L "$STAGE_OUT" ] || [ ! -s "$STAGE_OUT" ]; then
    die "mkusb_gpt.py did not produce a non-empty regular image"
fi

echo "[5/5] checksum"
if ! SHA_LINE=$(sha256sum -- "$STAGE_OUT"); then
    die "sha256sum failed"
fi
HASH=${SHA_LINE%% *}
case "$HASH" in
    ''|*[!0-9a-f]*) die "sha256sum returned an invalid digest" ;;
esac
if [ "${#HASH}" -ne 64 ]; then
    die "sha256sum returned an invalid digest"
fi
if ! printf '%s\n' "$HASH" > "$STAGE_OUT.sha256"; then
    die "cannot write staged checksum file"
fi

validate_publish_targets
if [ -e "$OUT" ]; then
    OUT_MODE=$(stat -c '%a' -- "$OUT") || die "cannot read mode of $OUT"
    case "$OUT_MODE" in
        [0-7]) OUT_MODE="00$OUT_MODE" ;;
        [0-7][0-7]) OUT_MODE="0$OUT_MODE" ;;
        [0-7][0-7][0-7]) ;;
        *[0-7][0-7][0-7]) OUT_MODE=${OUT_MODE: -3} ;;
        *) die "unexpected mode for $OUT: $OUT_MODE" ;;
    esac
    chmod "0$OUT_MODE" "$STAGE_OUT" || die "cannot preserve mode of $OUT"
fi
if [ -e "$OUT_SHA256" ]; then
    chmod --reference="$OUT_SHA256" "$STAGE_OUT.sha256" || die "cannot preserve mode of $OUT_SHA256"
fi
publish_outputs

ls -l "$OUT"
echo "SHA256=$(cat "$OUT_SHA256")"
echo "Note: unsigned P1 installer image; Secure Boot must be OFF; QEMU flow only, 3A6000 real-board USB boot unverified."