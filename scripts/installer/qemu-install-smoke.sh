#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# QEMU LoongArch 安装器冒烟：USB(xHCI usb-storage) 安装 + 仅目标 NVMe 盘重启验证。
# 只在普通 raw 镜像文件上操作，不写任何宿主块设备。
# 用法: bash scripts/installer/qemu-install-smoke.sh
# 多盘选择分支: MULTI_NVME=1 bash scripts/installer/qemu-install-smoke.sh
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
OUT_DIR=${OUT_DIR:-$REPO_ROOT/release/installer}
USB=${USB:-$OUT_DIR/shuyuan-install-usb.img}
MULTI_NVME=${MULTI_NVME:-0}
# 目标 NVMe 裸镜像必须放在 WSL ext4（/tmp），不能放 /mnt/f（drvfs）：
# 实测 QEMU NVMe 对 drvfs 稀疏文件的首笔写会 I/O timeout（nvme0 QID 1 timeout -> reset）。
if [ "$MULTI_NVME" = "1" ]; then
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
PY_ARGS=(--usb "$USB" --work-dir "$WORK_DIR" --target-gib "$TARGET_GIB"
         --recreate-target --install-timeout "$INSTALL_TIMEOUT" --boot-timeout "$BOOT_TIMEOUT")
[ "$MULTI_NVME" = "1" ] && PY_ARGS+=(--multi-disk)
set +e
python3 "$SCRIPT_DIR/qemu_install_smoke.py" "${PY_ARGS[@]}"
rc=$?
set -e
for f in install-serial.log target-boot-serial.log; do
    [ -f "$WORK_DIR/$f" ] && cp -f "$WORK_DIR/$f" "$LOG_DIR/$f"
done
exit "$rc"