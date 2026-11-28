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

set -u

IMG_DIR="${IMG_DIR:-/root/oh/out/qemu-x86_64-linux/packages/phone/images}"
LOG_DIR="${LOG_DIR:-/mnt/f/ShuyuanAgent OS/wsl/validation/logs}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-120}"

MODE="${1:-boot}"
if [[ "${MODE}" == "--demo" ]]; then
    SYSTEM_IMG="system_test3.img"
    USERDATA_IMG="userdata_test3.img"
    LOG_NAME="qemu-smoke-demo-$(date +%Y%m%d-%H%M%S).log"
else
    SYSTEM_IMG="system.img"
    USERDATA_IMG="userdata.img"
    LOG_NAME="qemu-smoke-$(date +%Y%m%d-%H%M%S).log"
fi

for f in bzImage ramdisk.img updater.img vendor.img "${SYSTEM_IMG}" "${USERDATA_IMG}"; do
    if [[ ! -f "${IMG_DIR}/${f}" ]]; then
        echo "FAIL: missing ${IMG_DIR}/${f}; run the full build first." >&2
        exit 1
    fi
done

mkdir -p "${LOG_DIR}"
LOG_PATH="${LOG_DIR}/${LOG_NAME}"

cd "${IMG_DIR}" || exit 1
timeout "${BOOT_TIMEOUT}s" qemu-system-x86_64 \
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
    -append "console=ttyS0,115200 init=/bin/init hardware=qemu.x86_64.linux default_boot_device=a003e00.virtio_mmio root=/dev/ram0 rw ohos.required_mount.system=/dev/block/vdb@/usr@ext4@ro,barrier=1@wait,required ohos.required_mount.vendor=/dev/block/vdc@/vendor@ext4@ro,barrier=1@wait,required sn=0023456789" \
    > "${LOG_PATH}" 2>&1
QEMU_RC=$?

if [[ ${QEMU_RC} -ne 0 && ${QEMU_RC} -ne 124 ]]; then
    echo "FAIL: qemu exited with ${QEMU_RC}; log: ${LOG_PATH}" >&2
    tail -30 "${LOG_PATH}" >&2
    exit 1
fi

FAILED=0
for id in 9901 9902 9903 9904 9905; do
    if grep -q "Publish SA:${id} result:0" "${LOG_PATH}"; then
        echo "OK  SA ${id} published"
    else
        echo "FAIL SA ${id} not published" >&2
        FAILED=1
    fi
done

if grep -q "Kernel panic" "${LOG_PATH}"; then
    echo "FAIL kernel panic" >&2
    FAILED=1
else
    echo "OK  no kernel panic"
fi

if grep -q "ServiceStart started info param_watcher" "${LOG_PATH}"; then
    echo "OK  param_watcher started"
else
    echo "FAIL param_watcher not started" >&2
    FAILED=1
fi

if [[ "${MODE}" == "--demo" ]]; then
    UD_MOUNT="$(mktemp -d)"
    if mount -o loop,rw "${IMG_DIR}/${USERDATA_IMG}" "${UD_MOUNT}" 2>/dev/null; then
        if grep -q "task closed, final=done" "${UD_MOUNT}/shuyuan_demo.log" 2>/dev/null &&
            grep -q "lingtai ready=1" "${UD_MOUNT}/shuyuan_demo.log" 2>/dev/null; then
            echo "OK  cross-SA demo completed"
        else
            echo "FAIL cross-SA demo log missing or incomplete" >&2
            FAILED=1
        fi
        umount "${UD_MOUNT}" 2>/dev/null || true
    else
        echo "FAIL cannot mount ${USERDATA_IMG}" >&2
        FAILED=1
    fi
    rmdir "${UD_MOUNT}" 2>/dev/null || true
fi

if [[ ${FAILED} -ne 0 ]]; then
    echo "SMOKE FAILED; log: ${LOG_PATH}" >&2
    exit 1
fi

echo "SMOKE OK; log: ${LOG_PATH}"
