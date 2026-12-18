#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 枢元 OS「营室」（安装器环境，文本/串口界面，无图形栈）
# 放在 install-yingshi.img 中，由安装器专用 GRUB 引导。
# 流程：校验内核版本 -> 加载同源 USB/SCSI 模块 -> 挂载并校验 U 盘载荷
#       -> 探测目标盘（只选 NVMe 整盘，不选 U 盘自身）-> 人工确认 INSTALL
#       -> sy-gpt 建 GPT（p1 EF00 / p2-p6 8300 / p7 8305）
#       -> dd 写分区镜像 -> 读回 SHA-256 -> 格式化空 userdata -> 提示重启。

PATH=/bin:/sbin:/usr/bin:/usr/sbin
export PATH

PROMPT_TAG="[sy-install]"
PAYLOAD=/mnt/payload
TARGET=""
PAYLOAD_OK=0
AUTO_CONFIRM=0
KVER_EXPECT=6.6.76

log() {
    echo "$PROMPT_TAG $*"
}

fail() {
    echo "$PROMPT_TAG FAIL: $*"
    echo "SY_INSTALL_FAIL reason=$*"
    umount "$PAYLOAD" 2>/dev/null
    sync
    poweroff -f
    exit 1
}

log "=== Shuyuan OS installer (text/serial, unsigned P1) ==="

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null

KVER=$(uname -r)
log "kernel=$KVER"
[ "$KVER" = "$KVER_EXPECT" ] || fail "kernel version $KVER != $KVER_EXPECT; modules are built for $KVER_EXPECT"

MODDIR="/lib/modules/$KVER"
[ -d "$MODDIR" ] || fail "missing module directory $MODDIR"

for mod in sd_mod usb-storage uas; do
    [ -f "$MODDIR/$mod.ko" ] || fail "missing module $MODDIR/$mod.ko"
    log "insmod $mod.ko"
    insmod "$MODDIR/$mod.ko" || fail "insmod $mod.ko failed"
done

# 内核在 kernel.config 中 USB_STORAGE=m / BLK_DEV_SD=m；模块加载后 USB 盘才出现。
log "probing USB payload (ext4, label SHUYUAN_PAYLOAD)"
mkdir -p "$PAYLOAD" /mnt/esp
i=0
while [ "$i" -lt 25 ]; do
    for d in /sys/class/block/sd*; do
        [ -e "$d" ] || continue
        sd=$(basename "$d")
        # 只尝试分区节点（如 sda1/sda2）；跳过整盘 sda，避免对无分区表/整盘挂载做无效尝试。
        [ -e "$d/partition" ] || continue
        [ -b "/dev/$sd" ] || continue
        mount_err=$(mount -t ext4 -o ro "/dev/$sd" "$PAYLOAD" 2>&1)
        mount_rc=$?
        if [ "$mount_rc" -eq 0 ]; then
            if [ -f "$PAYLOAD/SHA256SUMS" ] && [ -f "$PAYLOAD/images/system.img" ]; then
                PAYLOAD_OK=1
                PAYLOAD_DEV="/dev/$sd"
                break
            fi
            umount "$PAYLOAD" 2>/dev/null
        else
            log "mount /dev/$sd ro ext4 failed rc=$mount_rc: $mount_err"
        fi
    done
    [ "$PAYLOAD_OK" = "1" ] && break
    sleep 1
    i=$((i + 1))
done
[ "$PAYLOAD_OK" = "1" ] || fail "cannot find/ext4-mount payload partition (USB_STORAGE/UAS/SD modules or payload label problem)"
log "payload mounted: $PAYLOAD_DEV -> $PAYLOAD"

# 写盘前先校验载荷清单，避免半截 U 盘或坏块被写进目标盘。
cd "$PAYLOAD" || fail "cd payload"
while read sum file; do
    [ -n "$sum" ] || continue
    [ -f "$PAYLOAD/$file" ] || fail "payload file missing: $file"
    got=$(sha256sum "$PAYLOAD/$file" | cut -d' ' -f1)
    [ "$got" = "$sum" ] || fail "payload sha256 mismatch: $file"
    log "payload file ok: $file"
done < "$PAYLOAD/SHA256SUMS"

# 目标盘探测：只接受 NVMe 整盘（nvmeXnY，排除 nvmeXnYpZ 分区），
# 不接受 sd*（那是安装 U 盘自身），也不写死 /dev/nvme0n1。
# 单盘自动选中；多盘列出候选并要求按编号选择，避免猜盘误写。
log "probing target NVMe disks (excluding installation media)"
COUNT=0
CANDS=""
for d in /sys/class/block/nvme*n*; do
    [ -e "$d" ] || continue
    dev=$(basename "$d")
    [ -e "$d/partition" ] && continue
    case "$dev" in
        *p[0-9]*) continue ;;
    esac
    [ -b "/dev/$dev" ] || continue
    sz=$(cat "$d/size" 2>/dev/null)
    [ -n "$sz" ] || sz=0
    mib=$((sz / 2048))
    log "candidate target: /dev/$dev sectors=$sz (${mib}MiB)"
    if [ -z "$CANDS" ]; then CANDS="$dev"; else CANDS="$CANDS $dev"; fi
    COUNT=$((COUNT + 1))
done
[ "$COUNT" -gt 0 ] || fail "no target NVMe whole disk found"
if [ "$COUNT" = "1" ]; then
    TARGET="$CANDS"
else
    log "multiple NVMe disks found; refusing to guess target"
    i=0
    for dev in $CANDS; do
        i=$((i + 1))
        log "  [$i] /dev/$dev"
    done
    printf "Select target NVMe disk [1-%d]: " "$COUNT"
    read sel
    case "$sel" in
        ''|*[!0-9]*) fail "invalid target disk selection: $sel" ;;
    esac
    [ "$sel" -ge 1 ] && [ "$sel" -le "$COUNT" ] || fail "target disk selection out of range: $sel"
    i=0
    for dev in $CANDS; do
        i=$((i + 1))
        [ "$i" = "$sel" ] && TARGET="$dev"
    done
    [ -n "$TARGET" ] || fail "target disk selection failed"
fi
log "selected target: /dev/$TARGET"

# 预检目标盘容量（在请求 INSTALL 确认之前失败，避免用户确认后才发现盘太小）。
[ -f /etc/sy-layout ] || fail "missing /etc/sy-layout"
REQ_FIXED_MIB=0
while read -r _name _type mib; do
    case "${mib:-}" in
        ''|*[!0-9]*) continue ;;
    esac
    if [ "$mib" -gt 0 ]; then
        REQ_FIXED_MIB=$((REQ_FIXED_MIB + mib))
    fi
done < /etc/sy-layout
TARGET_SECTORS=$(cat "/sys/class/block/$TARGET/size" 2>/dev/null || echo 0)
case "$TARGET_SECTORS" in
    ''|*[!0-9]*) TARGET_SECTORS=0 ;;
esac
TARGET_MIB=$((TARGET_SECTORS / 2048))
# 固定分区之外至少预留 64 MiB 给 p7（userdata）与 GPT 对齐/备份头开销。
MIN_TARGET_MIB=$((REQ_FIXED_MIB + 64))
if [ "$TARGET_MIB" -lt "$MIN_TARGET_MIB" ]; then
    fail "target too small: /dev/$TARGET has ${TARGET_MIB} MiB, need at least ${MIN_TARGET_MIB} MiB"
fi
log "target capacity ok: ${TARGET_MIB} MiB >= required ${MIN_TARGET_MIB} MiB (fixed ${REQ_FIXED_MIB} MiB + 64 MiB for p7/userdata)"

# 可选无人值守参数（仅 QEMU 冒烟/批量测试使用；最终 U 盘 grub.cfg 默认不带）。
case " $(cat /proc/cmdline) " in
    *" sy.auto=1 "*) AUTO_CONFIRM=1; log "sy.auto=1: skip interactive INSTALL prompt" ;;
esac

if [ "$AUTO_CONFIRM" != "1" ]; then
    printf "Type INSTALL to erase /dev/%s and write Shuyuan OS: " "$TARGET"
    read answer
    [ "$answer" = "INSTALL" ] || fail "user did not type INSTALL (cancelled)"
fi

log "partitioning /dev/$TARGET from /etc/sy-layout"
sy-gpt "/dev/$TARGET" /etc/sy-layout || fail "sy-gpt failed"

# 等内核/设备节点出现（sy-gpt 已发 BLKRRPART）；等待全部 7 个分区节点，避免只等部分节点导致写盘竞争。
i=0
MISSING=""
while [ "$i" -lt 20 ]; do
    MISSING=""
    for pn in 1 2 3 4 5 6 7; do
        [ -b "/dev/${TARGET}p${pn}" ] || MISSING="$MISSING p${pn}"
    done
    [ -z "$MISSING" ] && break
    sleep 1
    i=$((i + 1))
done
[ -z "$MISSING" ] || fail "partition nodes did not appear after sy-gpt:$MISSING"

write_part() {
    W_PN=$1
    W_IMG=$2
    W_DEV="/dev/${TARGET}p${W_PN}"
    if [ ! -f "$PAYLOAD/images/$W_IMG" ]; then
        log "p$W_PN: images/$W_IMG absent -> skip (partition stays empty)"
        return 0
    fi
    [ -b "$W_DEV" ] || fail "missing partition device $W_DEV"
    set -- $(wc -c < "$PAYLOAD/images/$W_IMG")
    W_SIZE=$1
    [ -n "$W_SIZE" ] || fail "cannot get size of $W_IMG"
    log "p$W_PN: writing $W_IMG ($W_SIZE bytes) -> $W_DEV"
    dd if="$PAYLOAD/images/$W_IMG" of="$W_DEV" bs=4194304 2>/dev/null || fail "dd $W_IMG failed"
    sync
    W_SRC=$(sha256sum "$PAYLOAD/images/$W_IMG" | cut -d' ' -f1)
    W_GOT=$(head -c "$W_SIZE" "$W_DEV" | sha256sum | cut -d' ' -f1)
    [ "$W_SRC" = "$W_GOT" ] || fail "readback sha256 mismatch p$W_PN ($W_IMG)"
    log "p$W_PN: readback sha256 ok $W_SRC"
}

# 分区与镜像对应关系来自 policy/partition.json（构建 build-install-usb-image.sh 时写入）。
# p1=efi.img p2=system.img p3=vendor.img p4=sys_prod(img 缺) p5=chip_prod(img 缺) p6=eng_system.img p7=userdata(img 缺)
write_part 1 efi.img
write_part 2 system.img
write_part 3 vendor.img
write_part 4 sys_prod.img
write_part 5 chip_prod.img
write_part 6 eng_system.img
write_part 7 userdata.img

# 目标盘 p1 已写入的是目标系统专用 efi.img（内含 grub.cfg 指向 nvme0n1p2/3/7 与 vmlinux.efi/ramdisk.img），
# 不是安装 U 盘的安装器 GRUB；所以重启不会再次进入安装器。
log "target GRUB: p1 contains target efi.img (grub.cfg -> ${TARGET}p2/p3/p7, vmlinux.efi + ramdisk.img)"

# 首版载荷没有 userdata.img（与 flash.sh 不加 -u 一致）；空盘首次安装时格式化一个干净 ext4，
# 保证目标系统启动时 /data 可挂载。若将来提供 userdata.img，上面的 write_part 会覆盖写入。
if [ ! -f "$PAYLOAD/images/userdata.img" ]; then
    log "p7: no userdata.img -> mkfs.ext4 fresh userdata on /dev/${TARGET}p7"
    mke2fs -t ext4 -F -L userdata "/dev/${TARGET}p7" >/dev/null 2>&1 || fail "mke2fs userdata failed"
    e2fsck -fn "/dev/${TARGET}p7" >/dev/null 2>&1 || fail "e2fsck userdata failed"
    log "p7: userdata ext4 formatted and fsck clean"
fi

sync
log "SY_INSTALL_OK device=/dev/$TARGET verified=sha256 partitions=7"
log "remove installation USB disk, then power off/reboot"

umount "$PAYLOAD" 2>/dev/null
sync
sleep 3
# 底座 toybox 只提供了 poweroff 符号链接，没有 reboot；用 poweroff -f 结束安装器，
# 用户拔掉 U 盘后按电源键重新上电即从目标盘启动。
poweroff -f
sleep 5
exit 0