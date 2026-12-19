#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 构建可启动安装 U 盘 raw 镜像 shuyuan-install-usb.img（只操作普通文件，不写物理 U 盘）：
#   p1 ESP (512MiB, FAT32 模板来自候选发布 efi.img)
#       - /vmlinux.efi（同源 6.6.76 内核）
#       - /install-yingshi.img（营室：安装器最小根环境 initramfs）
#       - /boot/grub/grub.cfg（安装器专用，引导 install-yingshi.img）
#   p2 ext4 载荷分区（LABEL=SHUYUAN_PAYLOAD）
#       - images/*.img + SHA256SUMS + policy/partition.json
# 只在普通文件上操作，不写任何宿主块设备；写物理 U 盘用 make-install-usb.sh（DD 模式）。
# 用法: bash scripts/installer/build-install-usb-image.sh
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
RELEASE_DIR=${RELEASE_DIR:-$REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix}
OUT_DIR=${OUT_DIR:-$REPO_ROOT/release/installer}
INITRAMFS=${INITRAMFS:-$OUT_DIR/install-yingshi.img}
OUT=${OUT:-$OUT_DIR/shuyuan-install-usb.img}
PAYLOAD_MIB=${PAYLOAD_MIB:-2300}
ESP_MIB=${ESP_MIB:-512}
VOLUME_ICON=${VOLUME_ICON:-$SCRIPT_DIR/common/shuyuan-volume-icon.ico}
VOLUME_LABEL=${VOLUME_LABEL:-SHUYUAN_OS}

for f in "$RELEASE_DIR/efi.img" "$RELEASE_DIR/system.img" "$RELEASE_DIR/vendor.img" "$RELEASE_DIR/eng_system.img" "$RELEASE_DIR/vmlinux.efi" "$RELEASE_DIR/ramdisk.img" "$RELEASE_DIR/flash_tool/partition_config.json" "$INITRAMFS" "$SCRIPT_DIR/grub-installer.cfg" "$VOLUME_ICON"; do
    [ -f "$f" ] || { echo "ERROR: missing $f" >&2; exit 1; }
done
for tool in mcopy mdel mdir mlabel mke2fs python3; do
    command -v "$tool" >/dev/null || { echo "ERROR: missing host tool $tool" >&2; exit 1; }
done

WORK=$(mktemp -d /tmp/sy-usb-build.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/payload/images" "$WORK/payload/policy" "$OUT_DIR"

echo "[1/5] stage payload files"
cp "$RELEASE_DIR/efi.img"        "$WORK/payload/images/efi.img"
cp "$RELEASE_DIR/system.img"     "$WORK/payload/images/system.img"
cp "$RELEASE_DIR/vendor.img"     "$WORK/payload/images/vendor.img"
cp "$RELEASE_DIR/eng_system.img" "$WORK/payload/images/eng_system.img"
cp "$RELEASE_DIR/vmlinux.efi"    "$WORK/payload/images/vmlinux.efi"
cp "$RELEASE_DIR/ramdisk.img"    "$WORK/payload/images/ramdisk.img"
cp "$RELEASE_DIR/flash_tool/partition_config.json" "$WORK/payload/policy/partition.json"
( cd "$WORK/payload" && sha256sum images/* > SHA256SUMS )
cat "$WORK/payload/SHA256SUMS"

echo "[2/5] build installer ESP from efi.img template"
cp "$RELEASE_DIR/efi.img" "$WORK/esp.img"
mdel -i "$WORK/esp.img" ::/ramdisk.img >/dev/null 2>&1 || true
mcopy -o -i "$WORK/esp.img" "$INITRAMFS" ::/install-yingshi.img
mcopy -o -i "$WORK/esp.img" "$SCRIPT_DIR/grub-installer.cfg" ::/boot/grub/grub.cfg
# 标记文件：安装器失败时用它识别“这是枢元安装 U 盘的 ESP”，Windows 收集脚本也用它定位。
printf 'shuyuan-install-usb\nlog_dir=SY-LOGS\n' > "$WORK/SY-INSTALL-TAG"
mcopy -o -i "$WORK/esp.img" "$WORK/SY-INSTALL-TAG" ::/SY-INSTALL-TAG
# 卷标与盘符图标：Windows 资源管理器读取 FAT 根目录 autorun.inf 的 icon= 显示枢元 logo。
mlabel -i "$WORK/esp.img" ::SHUYUAN_OS >/dev/null
printf '[autorun]\r\nicon=.VolumeIcon.ico,0\r\nlabel=%s\r\n' "$VOLUME_LABEL" > "$WORK/autorun.inf"
mcopy -o -i "$WORK/esp.img" "$VOLUME_ICON" ::/.VolumeIcon.ico
mcopy -o -i "$WORK/esp.img" "$WORK/autorun.inf" ::/autorun.inf
mdir -i "$WORK/esp.img" ::/ | sed 's/^/  /'

echo "[3/5] build p2 ext4 payload partition image (${PAYLOAD_MIB} MiB, LABEL=SHUYUAN_PAYLOAD)"
truncate -s "${PAYLOAD_MIB}M" "$WORK/payload.ext4"
MKE2FS_BIN=$(command -v mke2fs || command -v mkfs.ext4 || true)
"$MKE2FS_BIN" -q -t ext4 -F -L SHUYUAN_PAYLOAD -d "$WORK/payload" "$WORK/payload.ext4"

echo "[4/5] assemble GPT raw image (p1 ESP + p2 payload)"
python3 "$SCRIPT_DIR/mkusb_gpt.py" --out "$OUT" --esp "$WORK/esp.img" --payload "$WORK/payload.ext4" --esp-mib "$ESP_MIB"

echo "[5/5] checksum"
sha256sum "$OUT" | awk '{print $1}' > "$OUT.sha256"
ls -l "$OUT"
echo "SHA256=$(cat "$OUT.sha256")"
echo "Note: unsigned P1 installer image; Secure Boot must be OFF; QEMU flow only, 3A6000 real-board USB boot unverified."