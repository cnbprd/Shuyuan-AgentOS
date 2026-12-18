#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# QEMU LoongArch 安装器冒烟：USB(xHCI usb-storage) 安装 + 仅目标 NVMe 盘重启验证。
# 只在普通 raw 镜像文件上操作，不写任何宿主块设备。
# 用法: bash scripts/installer/qemu-install-smoke.sh
# 多盘选择分支: MULTI_NVME=1 bash scripts/installer/qemu-install-smoke.sh
# 取消确认负向回归: CANCEL_CHECK=1 bash scripts/installer/qemu-install-smoke.sh
# 小容量盘预检负向回归: SMALL_DISK_CHECK=1 bash scripts/installer/qemu-install-smoke.sh
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
OUT_DIR=${OUT_DIR:-$REPO_ROOT/release/installer}
USB=${USB:-$OUT_DIR/shuyuan-install-usb.img}
MULTI_NVME=${MULTI_NVME:-0}
CANCEL_CHECK=${CANCEL_CHECK:-0}
SMALL_DISK_CHECK=${SMALL_DISK_CHECK:-0}
if [ $((MULTI_NVME + CANCEL_CHECK + SMALL_DISK_CHECK)) -gt 1 ]; then
    echo "ERROR: MULTI_NVME=1, CANCEL_CHECK=1 and SMALL_DISK_CHECK=1 are mutually exclusive" >&2
    exit 1
fi
# 目标 NVMe 裸镜像必须放在 WSL ext4（/tmp），不能放 /mnt/f（drvfs）：
# 实测 QEMU NVMe 对 drvfs 稀疏文件的首笔写会 I/O timeout（nvme0 QID 1 timeout -> reset）。
if [ "$SMALL_DISK_CHECK" = "1" ]; then
    WORK_DIR=${WORK_DIR:-/tmp/sy-qemu-smoke-small}
    LOG_DIR=${LOG_DIR:-$OUT_DIR/qemu-smoke-small}
elif [ "$CANCEL_CHECK" = "1" ]; then
    WORK_DIR=${WORK_DIR:-/tmp/sy-qemu-smoke-cancel}
    LOG_DIR=${LOG_DIR:-$OUT_DIR/qemu-smoke-cancel}
elif [ "$MULTI_NVME" = "1" ]; then
    WORK_DIR=${WORK_DIR:-/tmp/sy-qemu-smoke-multidisk}
    LOG_DIR=${LOG_DIR:-$OUT_DIR/qemu-smoke-multidisk}
else
    WORK_DIR=${WORK_DIR:-/tmp/sy-qemu-smoke}
    LOG_DIR=${LOG_DIR:-$OUT_DIR/qemu-smoke}
fi
INSTALL_TIMEOUT=${INSTALL_TIMEOUT:-1800}
BOOT_TIMEOUT=${BOOT_TIMEOUT:-180}
TARGET_GIB=${TARGET_GIB:-10}

[ -f "$USB" ] || { echo "ERROR: missing $USB (run build-install-usb-image.sh first)" >&2; exit 1; }
mkdir -p "$WORK_DIR" "$LOG_DIR"

# 安装器失败时会把报告包写进 U 盘 ESP。QEMU 直接用 release 镜像会被写脏、哈希漂移，
# 所以默认复制一份到 WORK_DIR 再挂载；USB_COPY=0 可关闭（只用于临时排查）。
USB_COPY=${USB_COPY:-1}
USB_RUN="$USB"
if [ "$USB_COPY" = "1" ]; then
    USB_RUN="$WORK_DIR/install-usb.img"
    echo "[smoke] copying USB image -> $USB_RUN (release image stays pristine)"
    cp -f "$USB" "$USB_RUN"
fi

PY_ARGS=(--usb "$USB_RUN" --work-dir "$WORK_DIR" --target-gib "$TARGET_GIB"
         --recreate-target --install-timeout "$INSTALL_TIMEOUT" --boot-timeout "$BOOT_TIMEOUT")
[ "$MULTI_NVME" = "1" ] && PY_ARGS+=(--multi-disk)
[ "$CANCEL_CHECK" = "1" ] && PY_ARGS+=(--cancel-check)
[ "$SMALL_DISK_CHECK" = "1" ] && PY_ARGS+=(--small-disk-check)
set +e
python3 "$SCRIPT_DIR/qemu_install_smoke.py" "${PY_ARGS[@]}"
rc=$?
set -e
for f in install-serial.log target-boot-serial.log; do
    [ -f "$WORK_DIR/$f" ] && cp -f "$WORK_DIR/$f" "$LOG_DIR/$f"
done
exit "$rc"