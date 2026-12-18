#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 构建枢元 OS「营室」（安装器环境，initramfs；文本/串口首版）。
# 系统正常启动用的 ramdisk.img（庐旅/initramfs）保持不动，营室只用于安装 U 盘。
# 复用现有 7a2000 ramdisk 的 toybox/musl 底座，替换 /init，补入：
#   - 同源内核模块 sd_mod.ko / usb-storage.ko / uas.ko（6.6.76，源配置不改）
#   - OH 暂存 system 的 mke2fs / e2fsck 及其 musl 依赖库
#   - 自编译 freestanding GPT 写入工具 sy-gpt
#   - 由 policy/partition_config.json 生成的 /etc/sy-layout
# 用法: bash scripts/installer/build-yingshi-initramfs.sh
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
RELEASE_DIR=${RELEASE_DIR:-$REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix}
OUT_DIR=${OUT_DIR:-$REPO_ROOT/release/installer}
OUT=${OUT:-$OUT_DIR/install-yingshi.img}
OH_ROOT=${OH_ROOT:-/root/oh}
KERNEL_OUT=${KERNEL_OUT:-$OH_ROOT/out/kernel/OBJ-7a2000-boot/linux-6.6}
SYSTEM_DIR=${SYSTEM_DIR:-$OH_ROOT/out/ls3a5000/packages/phone/system}
CROSS_COMPILE=${CROSS_COMPILE:-$OH_ROOT/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-}
KVER=6.6.76

for f in "$RELEASE_DIR/ramdisk.img" "$RELEASE_DIR/flash_tool/partition_config.json" "$SYSTEM_DIR/bin/mke2fs" "$SYSTEM_DIR/bin/e2fsck"; do
    [ -f "$f" ] || { echo "ERROR: missing $f" >&2; exit 1; }
done

WORK=$(mktemp -d /tmp/sy-install-initramfs.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
ROOTFS=$WORK/rootfs
mkdir -p "$ROOTFS" "$OUT_DIR"

echo "[1/7] extract base ramdisk"
gzip -dc "$RELEASE_DIR/ramdisk.img" | (cd "$ROOTFS" && cpio -idmu --quiet)

echo "[2/7] replace /init"
rm -f "$ROOTFS/init"
cp "$SCRIPT_DIR/init.sh" "$ROOTFS/init"
chmod 0755 "$ROOTFS/init"

echo "[3/7] modules (same 6.6.76 build tree/config)"
MODDIR=$ROOTFS/lib/modules/$KVER
mkdir -p "$MODDIR"
# fs/fat 仅用于把安装失败日志写进 U 盘 ESP（FAT32，Windows 可直接读取）。
# NLS 在本内核是内建（CONFIG_NLS_CODEPAGE_437=y / CONFIG_NLS_UTF8=y），不需要额外模块。
for spec in "drivers/scsi/sd_mod.ko" "drivers/usb/storage/usb-storage.ko" "drivers/usb/storage/uas.ko" "fs/fat/fat.ko" "fs/fat/vfat.ko"; do
    ko="$KERNEL_OUT/$spec"
    if [ ! -f "$ko" ]; then
        rel=${spec#drivers/}
        echo "  building $rel ..."
        case "$spec" in
            drivers/scsi/sd_mod.ko)
                make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="$CROSS_COMPILE" M=drivers/scsi sd_mod.ko >/dev/null ;;
            drivers/usb/storage/*)
                make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="$CROSS_COMPILE" M=drivers/usb/storage modules >/dev/null ;;
            fs/fat/*)
                make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="$CROSS_COMPILE" M=fs/fat modules >/dev/null ;;
        esac
        [ -f "$ko" ] || { echo "ERROR: failed to build $ko" >&2; exit 1; }
    fi
    cp "$ko" "$MODDIR/"
done
ls -l "$MODDIR"

echo "[4/7] sy-gpt (freestanding LoongArch64)"
"${CROSS_COMPILE}gcc" -O2 -fno-builtin -ffreestanding -fno-stack-protector -fno-pie -no-pie \
    -nostdlib -static -Wl,-e,_start -o "$ROOTFS/bin/sy-gpt" "$SCRIPT_DIR/sy-gpt.c"
chmod 0755 "$ROOTFS/bin/sy-gpt"

echo "[5/7] e2fsprogs from OH staging + musl libs"
cp "$SYSTEM_DIR/bin/mke2fs" "$ROOTFS/bin/mke2fs"
cp "$SYSTEM_DIR/bin/e2fsck" "$ROOTFS/bin/e2fsck"
chmod 0755 "$ROOTFS/bin/mke2fs" "$ROOTFS/bin/e2fsck"
ln -sf mke2fs "$ROOTFS/bin/mkfs.ext4"
ln -sf e2fsck "$ROOTFS/bin/e2fsck.ext4"
mkdir -p "$ROOTFS/lib64" "$ROOTFS/system/lib64"
for lib in libext2_com_err.z.so libext2_e2p.z.so libext2_misc.z.so libext2_quota.z.so libext2_uuid.z.so libext2fs.z.so libext2_blkid.z.so; do
    src="$SYSTEM_DIR/lib64/$lib"
    [ -f "$src" ] || src="$SYSTEM_DIR/lib64/platformsdk/$lib"
    [ -f "$src" ] || { echo "ERROR: missing $lib in $SYSTEM_DIR/lib64" >&2; exit 1; }
    cp -a "$src" "$ROOTFS/lib64/$lib"
    cp -a "$src" "$ROOTFS/system/lib64/$lib"
done
# 现有 toybox 是整体链接 OH 的 libselinux/libcrypto；ramdisk 里缺 libcrypto_openssl.z.so，
# 直接拉进 /lib64 以免 uname/head/sha256sum/poweroff 等 applet 在安装器里全部起不来。
for lib in libcrypto_openssl.z.so libselinux.z.so libpcre2.z.so; do
    src="$SYSTEM_DIR/lib64/chipset-pub-sdk/$lib"
    [ -f "$src" ] || { echo "ERROR: missing $lib in $SYSTEM_DIR/lib64/chipset-pub-sdk" >&2; exit 1; }
    cp -a "$src" "$ROOTFS/lib64/$lib"
    cp -a "$src" "$ROOTFS/system/lib64/$lib"
done
# 现有 ramdisk 的 libc 是 OH musl；e2fsprogs 需要 libc.so，若 lib64 缺失则从 system 补入（不覆盖已有文件）
if [ ! -f "$ROOTFS/lib64/libc.so" ] && [ -f "$SYSTEM_DIR/lib64/libc.so" ]; then
    cp -a "$SYSTEM_DIR/lib64/libc.so" "$ROOTFS/lib64/libc.so"
fi
PATHCONF=$ROOTFS/etc/ld-musl-loongarch64.path
if [ -f "$PATHCONF" ]; then
    OLD=$(cat "$PATHCONF")
    printf '/lib64:/system/lib64:%s' "$OLD" > "$PATHCONF.new"
    mv "$PATHCONF.new" "$PATHCONF"
else
    mkdir -p "$ROOTFS/etc"
    printf '/system/lib64:/vendor/lib64:/lib64' > "$PATHCONF"
fi

cat > "$ROOTFS/etc/mke2fs.conf" <<'EOF'
[defaults]
	base_features = sparse_super,large_file,filetype,resize_inode,dir_index,ext_attr
	default_mntopts = acl,user_xattr
	enable_periodic_fsck = 0
	blocksize = 4096
	inode_size = 256
	inode_ratio = 16384
[fs_types]
	ext4 = {
		features = has_journal,extent,huge_file,flex_bg,metadata_csum,64bit,dir_nlink,extra_isize
	}
EOF

echo "[6/7] generate /etc/sy-layout from partition_config.json"
python3 - "$RELEASE_DIR/flash_tool/partition_config.json" > "$ROOTFS/etc/sy-layout" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
for p in cfg["partitions"]:
    name = p["name"]
    # OH init 的 ueventd 只给 required 分区建 /dev/block 节点，条件是 GPT PARTNAME
    # 是 required 设备路径的子串，或名字含 vendor/system/chipset/boot 等白名单词。
    # p7 逻辑名 userdata 不满足白名单，名字改成路径子串 p7，raw 路径 /dev/block/nvme0n1p7 不变。
    if name == "userdata":
        name = "p7"
    s = str(p["size"]).strip().upper()
    if s == "0":
        mib = 0
    elif s.endswith("M"):
        mib = int(s[:-1])
    elif s.endswith("G"):
        mib = int(s[:-1]) * 1024
    else:
        raise SystemExit("unsupported size: " + s)
    print("%s %s %d" % (name, p["type"], mib))
PY
cat "$ROOTFS/etc/sy-layout"

echo "[7/7] pack gzip cpio"
chmod 0644 "$ROOTFS/etc/sy-layout" "$ROOTFS/etc/mke2fs.conf"
(cd "$ROOTFS" && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9) > "$OUT"
sha256sum "$OUT" | awk '{print $1}' > "$OUT.sha256"
echo "OUT=$(ls -l "$OUT" | awk '{print $5}') bytes  $OUT"
echo "SHA256=$(cat "$OUT.sha256")"