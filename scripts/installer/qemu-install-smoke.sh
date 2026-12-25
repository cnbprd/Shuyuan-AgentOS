#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# QEMU LoongArch 安装器冒烟：USB(xHCI usb-storage) 安装 + 仅目标 NVMe 盘重启验证。
# 只在普通 raw 镜像文件上操作，不写任何宿主块设备。
# 用法: bash scripts/installer/qemu-install-smoke.sh
# 多盘选择分支: MULTI_NVME=1 bash scripts/installer/qemu-install-smoke.sh
# 取消确认负向回归: CANCEL_CHECK=1 bash scripts/installer/qemu-install-smoke.sh
# 小容量盘预检负向回归: SMALL_DISK_CHECK=1 bash scripts/installer/qemu-install-smoke.sh
# 4Kn 目标盘预检负向回归: FOURKN_CHECK=1 bash scripts/installer/qemu-install-smoke.sh
set -euo pipefail

arg_fail() {
    echo "ERROR: $*" >&2
    exit 2
}
fail() {
    echo "ERROR: $*" >&2
    exit 1
}

if [ "$#" -ne 0 ]; then
    echo "ERROR: no arguments are accepted (set env vars instead; try --help is not supported)" >&2
    exit 2
fi

reject_env() {
    local n=$1
    if declare -p "$n" >/dev/null 2>&1 && [ -z "${!n}" ]; then
        arg_fail "environment variable $n must not be empty"
    fi
}
reject_control_chars() {
    local n=$1 val
    if ! declare -p "$n" >/dev/null 2>&1; then
        return 0
    fi
    val=${!n}
    case "$val" in
        *$'\n'*|*$'\r'*) arg_fail "environment variable $n contains newline or CR" ;;
    esac
}
reject_path_chars() {
    local n=$1 val
    reject_control_chars "$n"
    if ! declare -p "$n" >/dev/null 2>&1; then
        return 0
    fi
    val=${!n}
    case "$val" in
        *,*) arg_fail "environment variable $n path must not contain commas" ;;
    esac
}
for v in OUT_DIR USB WORK_DIR LOG_DIR MULTI_NVME CANCEL_CHECK SMALL_DISK_CHECK FOURKN_CHECK USB_COPY INSTALL_TIMEOUT BOOT_TIMEOUT TARGET_GIB; do
    reject_env "$v"
done
for v in OUT_DIR USB WORK_DIR LOG_DIR; do
    reject_path_chars "$v"
done
for v in MULTI_NVME CANCEL_CHECK SMALL_DISK_CHECK FOURKN_CHECK USB_COPY INSTALL_TIMEOUT BOOT_TIMEOUT TARGET_GIB; do
    reject_control_chars "$v"
done
for cmd in python3 realpath awk mktemp stat sync mv cp mkdir chmod; do
    command -v "$cmd" >/dev/null 2>&1 || fail "required command not found: $cmd"
done
if [ "${MULTI_NVME+x}" != "x" ]; then MULTI_NVME=0; fi
if [ "${CANCEL_CHECK+x}" != "x" ]; then CANCEL_CHECK=0; fi
if [ "${SMALL_DISK_CHECK+x}" != "x" ]; then SMALL_DISK_CHECK=0; fi
if [ "${FOURKN_CHECK+x}" != "x" ]; then FOURKN_CHECK=0; fi
if [ "${USB_COPY+x}" != "x" ]; then USB_COPY=1; fi
if [ "${INSTALL_TIMEOUT+x}" != "x" ]; then INSTALL_TIMEOUT=1800; fi
if [ "${BOOT_TIMEOUT+x}" != "x" ]; then BOOT_TIMEOUT=180; fi
if [ "${TARGET_GIB+x}" != "x" ]; then TARGET_GIB=10; fi

validate_bool() {
    local n=$1 val
    val=${!n}
    case "$val" in
        0|1) ;;
        *) arg_fail "environment variable $n must be 0 or 1 (got: $val)" ;;
    esac
}
for v in MULTI_NVME CANCEL_CHECK SMALL_DISK_CHECK FOURKN_CHECK USB_COPY; do
    validate_bool "$v"
done
if [ $((MULTI_NVME + CANCEL_CHECK + SMALL_DISK_CHECK + FOURKN_CHECK)) -gt 1 ]; then
    arg_fail "MULTI_NVME=1, CANCEL_CHECK=1, SMALL_DISK_CHECK=1 and FOURKN_CHECK=1 are mutually exclusive"
fi

is_pos_int() {
    case "$1" in
        ''|*[!0-9]*|0*) return 1 ;;
        *) return 0 ;;
    esac
}
for v in INSTALL_TIMEOUT BOOT_TIMEOUT; do
    val=${!v}
    is_pos_int "$val" || arg_fail "environment variable $v must be a positive integer"
done
case "$TARGET_GIB" in
    ''|*[!0-9.]*|.*|*.*.*|*.) arg_fail "TARGET_GIB must be a positive number" ;;
esac
awk -v v="$TARGET_GIB" 'BEGIN { exit !(v + 0 > 0 && v + 0 <= 1024) }' \
    || arg_fail "TARGET_GIB must be in (0, 1024]"

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
if [ "${OUT_DIR+x}" != "x" ]; then
    OUT_DIR=$REPO_ROOT/release/installer
fi
if [ "${USB+x}" != "x" ]; then
    USB=$OUT_DIR/shuyuan-install-usb.img
fi
if [ "${WORK_DIR+x}" != "x" ]; then
    if [ "$SMALL_DISK_CHECK" = "1" ]; then
        WORK_DIR=/tmp/sy-qemu-smoke-small
    elif [ "$FOURKN_CHECK" = "1" ]; then
        WORK_DIR=/tmp/sy-qemu-smoke-4kn
    elif [ "$CANCEL_CHECK" = "1" ]; then
        WORK_DIR=/tmp/sy-qemu-smoke-cancel
    elif [ "$MULTI_NVME" = "1" ]; then
        WORK_DIR=/tmp/sy-qemu-smoke-multidisk
    else
        WORK_DIR=/tmp/sy-qemu-smoke
    fi
fi
if [ "${LOG_DIR+x}" != "x" ]; then
    if [ "$SMALL_DISK_CHECK" = "1" ]; then
        LOG_DIR=$OUT_DIR/qemu-smoke-small
    elif [ "$FOURKN_CHECK" = "1" ]; then
        LOG_DIR=$OUT_DIR/qemu-smoke-4kn
    elif [ "$CANCEL_CHECK" = "1" ]; then
        LOG_DIR=$OUT_DIR/qemu-smoke-cancel
    elif [ "$MULTI_NVME" = "1" ]; then
        LOG_DIR=$OUT_DIR/qemu-smoke-multidisk
    else
        LOG_DIR=$OUT_DIR/qemu-smoke
    fi
fi

validate_dir_path() {
    local label=$1 p=$2 lex phys
    if [ -L "$p" ]; then
        arg_fail "$label is a symbolic link: $p"
    fi
    lex=$(realpath -m -s -- "$p") || arg_fail "$label path is invalid: $p"
    phys=$(realpath -m -- "$p") || arg_fail "$label path is invalid: $p"
    if [ "$lex" != "$phys" ]; then
        arg_fail "$label path contains a symbolic link: $p"
    fi
    if [ -e "$p" ] && [ ! -d "$p" ]; then
        arg_fail "$label exists and is not a directory: $p"
    fi
}

validate_usb_file() {
    local p=$1 size
    if [ -L "$p" ]; then
        arg_fail "USB image is a symbolic link: $p"
    fi
    if [ ! -f "$p" ]; then
        fail "missing or non-regular USB image: $p (run build-install-usb-image.sh first)"
    fi
    if [ ! -s "$p" ]; then
        fail "USB image is empty: $p"
    fi
    size=$(stat -c %s -- "$p") || fail "cannot stat USB image: $p"
    case "$size" in
        ''|*[!0-9]*) fail "cannot determine USB image size: $p" ;;
    esac
    if [ "$size" -le 0 ] || [ $((size % 512)) -ne 0 ]; then
        fail "USB image size must be positive and 512-byte aligned: $p"
    fi
}

validate_dir_path "OUT_DIR" "$OUT_DIR"
validate_dir_path "WORK_DIR" "$WORK_DIR"
validate_dir_path "LOG_DIR" "$LOG_DIR"
validate_usb_file "$USB"
if [ ! -f "$SCRIPT_DIR/qemu_install_smoke.py" ] || [ -L "$SCRIPT_DIR/qemu_install_smoke.py" ]; then
    fail "missing or unsafe driver: $SCRIPT_DIR/qemu_install_smoke.py"
fi

mkdir -p -- "$WORK_DIR" "$LOG_DIR" || fail "cannot create WORK_DIR/LOG_DIR"
if [ -L "$WORK_DIR" ] || [ ! -d "$WORK_DIR" ]; then
    fail "WORK_DIR is not a real directory: $WORK_DIR"
fi
if [ -L "$LOG_DIR" ] || [ ! -d "$LOG_DIR" ]; then
    fail "LOG_DIR is not a real directory: $LOG_DIR"
fi

copy_atomic_file() {
    local src=$1 dst=$2 label=$3 dir tmp mode=
    if [ -L "$src" ]; then
        fail "$label source is a symbolic link: $src"
    fi
    if [ ! -f "$src" ]; then
        fail "$label source is not a regular file: $src"
    fi
    if [ -L "$dst" ]; then
        fail "$label destination is a symbolic link: $dst"
    fi
    if [ -e "$dst" ] && [ ! -f "$dst" ]; then
        fail "$label destination exists and is not a regular file: $dst"
    fi
    if [ -e "$dst" ] && [ "$src" -ef "$dst" ]; then
        fail "$label source and destination are the same file: $dst"
    fi
    dir=$(dirname -- "$dst")
    tmp=$(mktemp "$dir/.sy-smoke-copy.XXXXXX") || fail "cannot create temporary file for $label"
    if [ -e "$dst" ]; then
        mode=$(stat -c %a -- "$dst") || { rm -f -- "$tmp"; fail "cannot stat existing $label: $dst"; }
    fi
    if ! cp -f -- "$src" "$tmp"; then
        rm -f -- "$tmp"
        fail "failed to copy $label"
    fi
    if [ -n "$mode" ]; then
        chmod "$mode" "$tmp" || { rm -f -- "$tmp"; fail "cannot preserve mode for $label"; }
    else
        chmod 0644 "$tmp" || { rm -f -- "$tmp"; fail "cannot set mode for $label"; }
    fi
    sync -- "$tmp" || { rm -f -- "$tmp"; fail "cannot sync $label"; }
    mv -f -T -- "$tmp" "$dst" || { rm -f -- "$tmp"; fail "cannot install $label"; }
}

# 安装器失败时会把报告包写进 U 盘 ESP。QEMU 直接用 release 镜像会被写脏、哈希漂移，
# 所以默认复制一份到 WORK_DIR 再挂载；USB_COPY=0 可关闭（只用于临时排查）。
USB_RUN=$USB
if [ "$USB_COPY" = "1" ]; then
    USB_RUN=$WORK_DIR/install-usb.img
    if [ -L "$USB_RUN" ]; then
        fail "copied USB image destination is a symbolic link: $USB_RUN"
    fi
    if [ -e "$USB_RUN" ] && [ ! -f "$USB_RUN" ]; then
        fail "copied USB image destination exists and is not a regular file: $USB_RUN"
    fi
    if [ -e "$USB_RUN" ] && [ "$USB" -ef "$USB_RUN" ]; then
        fail "USB image and destination are the same file: $USB_RUN"
    fi
    echo "[smoke] copying USB image -> $USB_RUN (release image stays pristine)"
    copy_atomic_file "$USB" "$USB_RUN" "USB image"
fi

PY_ARGS=(--usb "$USB_RUN" --work-dir "$WORK_DIR" --target-gib "$TARGET_GIB"
         --recreate-target --install-timeout "$INSTALL_TIMEOUT" --boot-timeout "$BOOT_TIMEOUT")
[ "$MULTI_NVME" = "1" ] && PY_ARGS+=(--multi-disk)
[ "$CANCEL_CHECK" = "1" ] && PY_ARGS+=(--cancel-check)
[ "$SMALL_DISK_CHECK" = "1" ] && PY_ARGS+=(--small-disk-check)
[ "$FOURKN_CHECK" = "1" ] && PY_ARGS+=(--4kn-check)
set +e
python3 "$SCRIPT_DIR/qemu_install_smoke.py" "${PY_ARGS[@]}"
rc=$?
set -e
for f in install-serial.log target-boot-serial.log; do
    src=$WORK_DIR/$f
    dst=$LOG_DIR/$f
    if [ -e "$src" ] || [ -L "$src" ]; then
        copy_atomic_file "$src" "$dst" "serial log $f"
    fi
done
exit "$rc"