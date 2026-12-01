#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch64 QEMU 五层 SA 冒烟测试。
# 在 WSL 内运行，验证 Publish SA 9901-9905、shuyuan_status 与跨 SA demo。
# 用法：
#   bash scripts/qemu-smoke-test-loongarch.sh
# 可覆盖环境变量：
#   OHOS_ROOT=/root/oh OUT_DIR=$OHOS_ROOT/out/qemu-loongarch64-linux
#   BOOT_TIMEOUT=75 QEMU_BIN=/opt/qemu-8.1/bin/qemu-system-loongarch64
#   EFI_FW=/usr/share/edk2/loongarch64/QEMU_EFI.fd

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")/.." && pwd)
OHOS_ROOT=${OHOS_ROOT:-/root/oh}
OUT_DIR=${OUT_DIR:-$OHOS_ROOT/out/qemu-loongarch64-linux}
IMG_DIR=$OUT_DIR/packages/phone/images
BOOT_TIMEOUT=${BOOT_TIMEOUT:-150}
QEMU_BIN=${QEMU_BIN:-/opt/qemu-8.1/bin/qemu-system-loongarch64}
EFI_FW=${EFI_FW:-/usr/share/edk2/loongarch64/QEMU_EFI.fd}
VERIFY_CFG=$SCRIPT_DIR/scripts/loongarch/shuyuan_verify.cfg
VERIFY_SH=$SCRIPT_DIR/scripts/loongarch/shuyuan_verify.sh
RUST_STD=$OHOS_ROOT/prebuilts/rustc/linux-x86_64/current/lib/rustlib/loongarch64-unknown-linux-ohos/lib/libstd-f1636c2f209c4a8e.so

if [ ! -x "$QEMU_BIN" ]; then
    QEMU_BIN=$(command -v qemu-system-loongarch64 || true)
fi
for f in "$QEMU_BIN" "$EFI_FW" "$VERIFY_CFG" "$VERIFY_SH"; do
    if [ ! -e "$f" ]; then
        echo "ERROR: missing $f" >&2
        exit 1
    fi
done
for f in system.img vendor.img userdata.img updater.img ramdisk.img vmlinuz.efi; do
    if [ ! -f "$IMG_DIR/$f" ]; then
        echo "ERROR: missing $IMG_DIR/$f" >&2
        exit 1
    fi
done

WORK_DIR=$(mktemp -d "$OHOS_ROOT/out/loong-smoke.XXXXXX")
LOG=$WORK_DIR/qemu.log
SYS_IMG=$WORK_DIR/system.img
USERDATA_IMG=$WORK_DIR/userdata.img
cp "$IMG_DIR/system.img" "$SYS_IMG"
cp "$IMG_DIR/userdata.img" "$USERDATA_IMG"
cp "$VERIFY_CFG" "$WORK_DIR/verify.cfg"
cp "$VERIFY_SH" "$WORK_DIR/verify.sh"
VERIFY_CFG=$WORK_DIR/verify.cfg
VERIFY_SH=$WORK_DIR/verify.sh

# 构建早期版本未自动安装 Rust std 的哈希文件名，测试脚本做一次兜底注入。
# SKIP_INJECT=1：镜像里已预置 shuyuan_verify（用于 enforcing 等不允许临时改镜像的场景）
if [ "${SKIP_INJECT:-0}" != "1" ]; then
if ! debugfs -R "stat /system/lib64/libstd-f1636c2f209c4a8e.so" "$SYS_IMG" >/dev/null 2>&1; then
    if [ -f "$RUST_STD" ]; then
        echo "WARN: hash-named Rust std missing, injecting $RUST_STD" >&2
        debugfs -w -R "write $RUST_STD /system/lib64/libstd-f1636c2f209c4a8e.so" "$SYS_IMG" >/dev/null 2>&1
    fi
fi
if ! debugfs -w -R "write $VERIFY_CFG /etc/init/shuyuan_verify.cfg" "$SYS_IMG" >/dev/null 2>&1; then
    echo "ERROR: failed to inject $VERIFY_CFG" >&2
    exit 1
fi
if ! debugfs -w -R "write $VERIFY_SH /system/bin/shuyuan_verify.sh" "$SYS_IMG" >/dev/null 2>&1; then
    echo "ERROR: failed to inject $VERIFY_SH" >&2
    exit 1
fi
fi

# 清掉 userdata 里上一次运行可能残留的日志，避免 QEMU 没跑起来时旧日志造成假通过。
for f in /shuyuan_status.log /shuyuan_demo.log /shuyuan_selinux.log; do
    debugfs -w -R "rm $f" "$USERDATA_IMG" >/dev/null 2>&1 || true
done

set +e
timeout "${BOOT_TIMEOUT}s" "$QEMU_BIN" -M virt -smp 4 -m 1024 -nographic -no-reboot \
    -cpu la464-loongarch-cpu \
    -drive if=none,file="$IMG_DIR/updater.img",format=raw,id=updater \
    -device virtio-blk-pci,drive=updater \
    -drive if=none,file="$SYS_IMG",format=raw,id=system \
    -device virtio-blk-pci,drive=system \
    -drive if=none,file="$IMG_DIR/vendor.img",format=raw,id=vendor \
    -device virtio-blk-pci,drive=vendor \
    -drive if=none,file="$USERDATA_IMG",format=raw,id=userdata \
    -device virtio-blk-pci,drive=userdata \
    -kernel "$IMG_DIR/vmlinuz.efi" -initrd "$IMG_DIR/ramdisk.img" \
    -bios "$EFI_FW" \
    -chardev stdio,id=char0,mux=on,signal=off \
    -serial chardev:char0 -mon chardev=char0 \
    -append "console=ttyS0,115200 init=/bin/init hardware=qemu.loongarch64.linux default_boot_device=a003e00.virtio_mmio root=/dev/ram0 rw ohos.required_mount.system=/dev/block/vdb@/usr@ext4@ro,barrier=1@wait,required ohos.required_mount.vendor=/dev/block/vdc@/vendor@ext4@ro,barrier=1@wait,required sn=0023456789" \
    > "$LOG" 2>&1
RC=$?
set -e

debugfs -R "cat /shuyuan_status.log" "$USERDATA_IMG" > "$WORK_DIR/status.log" 2>/dev/null || true
debugfs -R "cat /shuyuan_demo.log" "$USERDATA_IMG" > "$WORK_DIR/demo.log" 2>/dev/null || true
debugfs -R "cat /shuyuan_selinux.log" "$USERDATA_IMG" > "$WORK_DIR/selinux.log" 2>/dev/null || true

if [ -s "$WORK_DIR/selinux.log" ]; then
    echo "--- SELinux 观测（不参与通过/失败判定）"
    sed 's/^/     /' "$WORK_DIR/selinux.log"
fi

fail=0
if [ "${SKIP_INJECT:-0}" = "1" ]; then
    # enforcing 判定模式：镜像里预置了原生验证客户端，没有 shell 也没有 /data 日志，
    # 判定改看内核日志——策略加载、五层注册、两个客户端的退出码。
    echo "--- enforcing 判定（按内核日志，不读 /data 日志）"
    if grep -q "load_policy success" "$LOG"; then
        echo "OK   policy load_policy success"
    else
        echo "FAIL policy 未加载"
        fail=1
    fi
    # 判据只取两条硬信号：策略加载成功 + 两个原生客户端退出码为 0。
    # `insert SA` 只作参考——SAMGR 的串口打点通道偶发整体静默（同一镜像换轮次就没了），
    # 拿它当判据会出假失败；客户端 exit 0 本身已证明五层可查、跨 SA 可调。
    for id in 9901 9902 9903 9904 9905; do
        if grep -q "insert SA:$id" "$LOG"; then
            echo "INFO SAMgr insert SA:$id"
        else
            echo "INFO SAMgr insert SA:$id 未打点（通道静默，不影响判定）"
        fi
    done
    for svc in shuyuan_status_native shuyuan_demo_native shuyuan_guard_native; do
        if grep -qE "Child process $svc\(pid [0-9]+\) exit with code : 0" "$LOG"; then
            echo "OK   $svc exit code 0"
        else
            echo "FAIL $svc exit code（期望 0）"
            fail=1
        fi
    done
    echo "avc 条数: $(grep -ac 'avc:' "$LOG" || true)"
    echo "QEMU exit: $RC (124 = timeout, expected)"
    echo "Evidence: $WORK_DIR"
    if [ "$fail" -ne 0 ]; then
        echo "SMOKE FAILED"
        exit 1
    fi
    echo "SMOKE OK (enforcing)"
    exit 0
fi
for id in 9901 9902 9903 9904 9905; do
    if grep -q "Publish SA:$id result:0" "$LOG"; then
        echo "OK   Publish SA:$id result:0"
    elif grep -q "sa=$id .*present=1 ready=1 ret=0" "$WORK_DIR/status.log"; then
        # 启用 SELinux 后 SA 的 stdout 不再进内核日志；SAMgr 查询 present=1 才是发布成功的硬证据
        echo "OK   Publish SA:$id（日志缺失，SAMgr 查询 present=1）"
    else
        echo "FAIL Publish SA:$id"
        fail=1
    fi
    if grep -q "sa=$id .*present=1 ready=1 ret=0" "$WORK_DIR/status.log"; then
        echo "OK   status SA:$id present=1 ready=1 ret=0"
    else
        echo "FAIL status SA:$id"
        fail=1
    fi
done
if grep -q "summary=5/5 ready" "$WORK_DIR/status.log" &&
   grep -q "status_rc=0" "$WORK_DIR/status.log"; then
    echo "OK   shuyuan_status summary=5/5 ready"
else
    echo "FAIL shuyuan_status"
    fail=1
fi

for marker in "authorize verdict=0" "collab dispatched: C-" "task closed, final=done" "status=done final=done" "demo_rc=0"; do
    if grep -q "$marker" "$WORK_DIR/demo.log"; then
        echo "OK   demo $marker"
    else
        echo "FAIL demo $marker"
        fail=1
    fi
done

echo "QEMU exit: $RC (124 = timeout, expected)"
echo "Evidence: $WORK_DIR"
if [ "$fail" -ne 0 ]; then
    echo "SMOKE FAILED"
    exit 1
fi
echo "SMOKE OK"
