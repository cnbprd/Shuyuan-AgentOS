#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# QEMU 五层 SA 冒烟测试：启动 qemu-x86_64-linux-min，检查五层 Publish、param_watcher、
# 无 kernel panic；--demo 模式额外检查跨 SA demo 输出。
#
# 用法：
#   bash scripts/qemu-smoke-test.sh
#   bash scripts/qemu-smoke-test.sh --demo
# 退出码：0 通过；1 运行/校验失败；2 参数或环境配置非法。

set -euo pipefail
export LC_ALL=C

DEFAULT_IMG_DIR=/root/oh/out/qemu-x86_64-linux/packages/phone/images
DEFAULT_LOG_DIR="/mnt/f/ShuyuanAgent OS/wsl/validation/logs"
DEFAULT_BOOT_TIMEOUT=120

usage() {
    printf '%s\n' \
'用法: qemu-smoke-test.sh [boot|--demo]' \
'' \
'环境变量:' \
"  IMG_DIR        镜像目录（默认 ${DEFAULT_IMG_DIR}）" \
"  LOG_DIR        日志目录（默认 ${DEFAULT_LOG_DIR}；相对路径相对调用目录解析）" \
'  BOOT_TIMEOUT   启动超时秒数（1-86400，默认 120）' \
'' \
'选项:' \
'  boot           普通启动冒烟（默认）' \
'  --demo         额外校验跨 SA demo 日志（需要 mount/umount）' \
'  -h, --help     显示本帮助'
}

err() { printf 'ERROR: %s\n' "$*" >&2; }
die_config() { err "$*"; exit 2; }
die_runtime() { err "$*"; exit 1; }

MODE=boot
if (($# > 1)); then
    die_config "too many arguments (expected at most one of: boot, --demo, --help)"
fi
if (($# == 1)); then
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        boot)
            MODE=boot
            ;;
        --demo)
            MODE=demo
            ;;
        *)
            die_config "unknown argument: $1"
            ;;
    esac
fi

env_or_default() {
    local name=$1 default=$2 value
    if [[ -v $name ]]; then
        value=${!name}
        if [[ -z $value ]]; then
            die_config "$name must not be empty"
        fi
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

validate_timeout() {
    local value=$1
    [[ $value =~ ^[1-9][0-9]{0,5}$ ]] || die_config "BOOT_TIMEOUT must be an integer in 1..86400"
    if ((value > 86400)); then
        die_config "BOOT_TIMEOUT must be an integer in 1..86400"
    fi
}

validate_path_text() {
    local label=$1 value=$2
    [[ -n $value ]] || die_config "$label must not be empty"
    if [[ $value =~ [[:cntrl:]] ]]; then
        die_config "$label contains control characters"
    fi
    if [[ $value == -* ]]; then
        die_config "$label must not start with '-'"
    fi
}

check_components() {
    local label=$1 path=$2 allow_missing=$3
    local prefix="" part
    local -a parts=()
    IFS='/' read -r -a parts <<< "${path#/}"
    for part in "${parts[@]}"; do
        [[ -n $part ]] || continue
        prefix+="/$part"
        if [[ -L $prefix ]]; then
            die_config "$label contains a symlink component: $prefix"
        fi
        if [[ ! -e $prefix ]]; then
            if [[ $allow_missing -eq 1 ]]; then
                return 0
            fi
            die_config "$label does not exist: $prefix"
        fi
        if [[ ! -d $prefix ]]; then
            die_config "$label component is not a directory: $prefix"
        fi
    done
}

resolve_existing_dir() {
    local label=$1 raw=$2 lexical physical
    validate_path_text "$label" "$raw"
    lexical=$(realpath -m -s -- "$raw") || die_runtime "cannot resolve $label: $raw"
    if [[ $lexical == "/" ]]; then
        die_config "$label must not be /"
    fi
    check_components "$label" "$lexical" 0
    physical=$(cd -P -- "$lexical" && pwd) || die_runtime "cannot enter $label: $lexical"
    RESOLVED_PATH=$physical
}

prepare_log_dir() {
    local raw=$1 lexical physical
    validate_path_text "LOG_DIR" "$raw"
    lexical=$(realpath -m -s -- "$raw") || die_runtime "cannot resolve LOG_DIR: $raw"
    if [[ $lexical == "/" ]]; then
        die_config "LOG_DIR must not be /"
    fi
    check_components "LOG_DIR" "$lexical" 1
    if [[ ! -e $lexical && ! -L $lexical ]]; then
        mkdir -p -- "$lexical" || die_runtime "cannot create LOG_DIR: $lexical"
    fi
    check_components "LOG_DIR" "$lexical" 0
    physical=$(cd -P -- "$lexical" && pwd) || die_runtime "cannot enter LOG_DIR: $lexical"
    [[ -w $physical && -x $physical ]] || die_runtime "LOG_DIR is not writable: $physical"
    RESOLVED_PATH=$physical
}

require_cmd() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die_runtime "missing host tool: $tool"
    done
}

validate_image() {
    local path=$1 links
    if [[ -L $path ]]; then
        die_runtime "refusing symlink image: $path"
    fi
    if [[ ! -e $path ]]; then
        printf 'FAIL: missing %s; run the full build first.\n' "$path" >&2
        exit 1
    fi
    if [[ ! -f $path || ! -s $path || ! -r $path ]]; then
        die_runtime "image must be a non-empty readable regular file: $path"
    fi
    links=$(stat -c %h -- "$path" 2>/dev/null) || die_runtime "cannot stat image: $path"
    if [[ $links != 1 ]]; then
        die_runtime "refusing hard-linked image: $path"
    fi
}

open_log_file() {
    local base="$LOG_DIR/$LOG_NAME" candidate n=1 fd
    candidate=$base
    set -C
    while true; do
        if { exec {fd}>"$candidate"; } 2>/dev/null; then
            set +C
            LOG_FD=$fd
            LOG_PATH=$candidate
            return 0
        fi
        set +C
        if [[ ! -e $candidate && ! -L $candidate ]]; then
            die_runtime "cannot create log file: $candidate"
        fi
        n=$((n + 1))
        if ((n > 99)); then
            die_runtime "cannot allocate a unique log filename under: $LOG_DIR"
        fi
        candidate="${base%.log}-${n}.log"
        set -C
    done
}

verify_log_file() {
    local now
    if [[ -L $LOG_PATH || ! -f $LOG_PATH ]]; then
        die_runtime "log file missing or replaced: $LOG_PATH"
    fi
    now=$(stat -c '%d:%i' -- "$LOG_PATH" 2>/dev/null) || die_runtime "cannot stat log file: $LOG_PATH"
    if [[ $now != "$LOG_ID" ]]; then
        die_runtime "log file changed unexpectedly: $LOG_PATH"
    fi
}

verify_demo() {
    UD_MOUNT=$(mktemp -d) || {
        printf 'FAIL: cannot create demo mount point\n' >&2
        FAILED=1
        return 0
    }
    if mount -o loop,rw -- "$IMG_DIR/$USERDATA_IMG" "$UD_MOUNT" 2>/dev/null; then
        MOUNTED=1
        if [[ -L "$UD_MOUNT/shuyuan_demo.log" || ! -f "$UD_MOUNT/shuyuan_demo.log" || ! -s "$UD_MOUNT/shuyuan_demo.log" ]]; then
            printf 'FAIL cross-SA demo log missing or incomplete\n' >&2
            FAILED=1
        elif grep -q "task closed, final=done" "$UD_MOUNT/shuyuan_demo.log" &&
            grep -q "lingtai ready=1" "$UD_MOUNT/shuyuan_demo.log"; then
            printf 'OK  cross-SA demo completed\n'
        else
            printf 'FAIL cross-SA demo log missing or incomplete\n' >&2
            FAILED=1
        fi
        if umount -- "$UD_MOUNT" 2>/dev/null; then
            MOUNTED=0
            if ! rmdir -- "$UD_MOUNT" 2>/dev/null; then
                err "cannot remove demo mount point: $UD_MOUNT"
                FAILED=1
            fi
        else
            err "cannot unmount demo image from: $UD_MOUNT"
            FAILED=1
        fi
    else
        printf 'FAIL cannot mount %s\n' "$IMG_DIR/$USERDATA_IMG" >&2
        FAILED=1
        if ! rmdir -- "$UD_MOUNT" 2>/dev/null; then
            err "cannot remove demo mount point: $UD_MOUNT"
            FAILED=1
        fi
    fi
}

cleanup_mount() {
    local rc=$?
    if [[ ${MOUNTED:-0} -eq 1 && -n ${UD_MOUNT:-} ]]; then
        umount -- "$UD_MOUNT" 2>/dev/null || true
        rmdir -- "$UD_MOUNT" 2>/dev/null || true
    fi
    exit "$rc"
}

umask 077

IMG_DIR_RAW=$(env_or_default IMG_DIR "$DEFAULT_IMG_DIR")
LOG_DIR_RAW=$(env_or_default LOG_DIR "$DEFAULT_LOG_DIR")
BOOT_TIMEOUT=$(env_or_default BOOT_TIMEOUT "$DEFAULT_BOOT_TIMEOUT")
validate_timeout "$BOOT_TIMEOUT"

if [[ $MODE == demo ]]; then
    require_cmd timeout grep date mkdir mktemp realpath stat tail mount umount rmdir
else
    require_cmd timeout grep date mkdir mktemp realpath stat tail
fi

QEMU_BIN=$(type -P qemu-system-x86_64 || true)
if [[ -z $QEMU_BIN ]]; then
    die_runtime "missing host tool: qemu-system-x86_64"
fi
if [[ ! -f $QEMU_BIN || ! -x $QEMU_BIN ]]; then
    die_runtime "qemu-system-x86_64 is not executable: $QEMU_BIN"
fi

resolve_existing_dir IMG_DIR "$IMG_DIR_RAW"
IMG_DIR=$RESOLVED_PATH
if [[ ! -r $IMG_DIR || ! -x $IMG_DIR ]]; then
    die_runtime "IMG_DIR is not readable: $IMG_DIR"
fi

if [[ $MODE == demo ]]; then
    SYSTEM_IMG=system_test3.img
    USERDATA_IMG=userdata_test3.img
else
    SYSTEM_IMG=system.img
    USERDATA_IMG=userdata.img
fi

for f in bzImage ramdisk.img updater.img vendor.img "$SYSTEM_IMG" "$USERDATA_IMG"; do
    validate_image "$IMG_DIR/$f"
done

prepare_log_dir "$LOG_DIR_RAW"
LOG_DIR=$RESOLVED_PATH

if [[ $MODE == demo ]]; then
    LOG_NAME="qemu-smoke-demo-$(date +%Y%m%d-%H%M%S).log"
else
    LOG_NAME="qemu-smoke-$(date +%Y%m%d-%H%M%S).log"
fi
open_log_file
LOG_ID=$(stat -Lc '%d:%i' "/proc/self/fd/$LOG_FD" 2>/dev/null) || die_runtime "cannot identify log file: $LOG_PATH"

set +e
(
    cd -- "$IMG_DIR" || exit 125
    exec timeout "${BOOT_TIMEOUT}s" "$QEMU_BIN" \
        -machine q35 -smp 2 -m 1024 -nographic -no-reboot \
        -kernel bzImage -initrd ramdisk.img \
        -drive file=updater.img,format=raw,if=none,id=d0 \
        -device virtio-blk-pci,drive=d0 \
        -drive file="${SYSTEM_IMG}",format=raw,if=none,id=d1 \
        -device virtio-blk-pci,drive=d1 \
        -drive file=vendor.img,format=raw,if=none,id=d2 \
        -device virtio-blk-pci,drive=d2 \
        -drive file="${USERDATA_IMG}",format=raw,if=none,id=d3 \
        -device virtio-blk-pci,drive=d3 \
        -append "console=ttyS0,115200 init=/bin/init hardware=qemu.x86_64.linux default_boot_device=a003e00.virtio_mmio root=/dev/ram0 rw ohos.required_mount.system=/dev/block/vdb@/usr@ext4@ro,barrier=1@wait,required ohos.required_mount.vendor=/dev/block/vdc@/vendor@ext4@ro,barrier=1@wait,required sn=0023456789"
) >&"$LOG_FD" 2>&1
QEMU_RC=$?
set -e

verify_log_file

if [[ $QEMU_RC -ne 0 && $QEMU_RC -ne 124 ]]; then
    printf 'FAIL: qemu exited with %s; log: %s\n' "$QEMU_RC" "$LOG_PATH" >&2
    tail -30 "$LOG_PATH" >&2
    exit 1
fi

FAILED=0
for id in 9901 9902 9903 9904 9905; do
    if grep -Eq "Publish SA:${id} result:0([^0-9]|$)" "$LOG_PATH"; then
        printf 'OK  SA %s published\n' "$id"
    else
        printf 'FAIL SA %s not published\n' "$id" >&2
        FAILED=1
    fi
done

if grep -q "Kernel panic" "$LOG_PATH"; then
    printf 'FAIL kernel panic\n' >&2
    FAILED=1
else
    printf 'OK  no kernel panic\n'
fi

if grep -q "ServiceStart started info param_watcher" "$LOG_PATH"; then
    printf 'OK  param_watcher started\n'
else
    printf 'FAIL param_watcher not started\n' >&2
    FAILED=1
fi

UD_MOUNT=""
MOUNTED=0
trap cleanup_mount EXIT
if [[ $MODE == demo ]]; then
    verify_demo
fi

if [[ $FAILED -ne 0 ]]; then
    printf 'SMOKE FAILED; log: %s\n' "$LOG_PATH" >&2
    exit 1
fi

printf 'SMOKE OK; log: %s\n' "$LOG_PATH"