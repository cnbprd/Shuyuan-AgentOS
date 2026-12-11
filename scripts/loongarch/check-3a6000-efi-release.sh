#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 只读检查 3A6000/7A2000 首启 EFI 发布包，不修改任何磁盘或镜像。
# 用法：
#   bash scripts/loongarch/check-3a6000-efi-release.sh [release目录]
# 默认目录：
#   release/7a2000-stage1-boot-20261209
#
# 依赖：file、strings、sha256sum、mtools（mdir/mcopy）。
# 在 WSL 中运行：
#   cd "/mnt/f/ShuyuanAgent OS"
#   bash scripts/loongarch/check-3a6000-efi-release.sh

set -uo pipefail

REL="${1:-release/7a2000-stage1-boot-20261209}"
EFI="${2:-${REL}/efi-7a2000-nvme.img}"
VMLINUX="${REL}/vmlinux.efi"
RAMDISK="${REL}/ramdisk.img"
KCONFIG="${REL}/kernel.config"

FAIL=0
WARN=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

ok()   { printf '  [OK]   %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN + 1)); }

need_file() {
    local f="$1"
    if [[ -f "$f" ]]; then ok "存在 $(basename "$f")"; else bad "缺少 $f"; fi
}

need_mdir() {
    local p="$1"
    if command -v mdir >/dev/null 2>&1 && mdir -i "$EFI" "::/$p" >/dev/null 2>&1; then
        ok "EFI 镜像内存在 /$p"
    else
        bad "EFI 镜像内缺少 /$p（或 mdir 不可用）"
    fi
}

echo "== 3A6000/7A2000 EFI 发布包检查 =="
echo "release: $REL"
echo "efi    : $EFI"
echo

echo "-- 1. 文件存在性 --"
need_file "$VMLINUX"
need_file "$RAMDISK"
need_file "$EFI"
for f in system.img vendor.img userdata.img eng_system.img; do
    need_file "${REL}/${f}"
done
for f in sys_prod.img chip_prod.img; do
    if [[ -f "${REL}/${f}" ]]; then
        ok "存在 ${f}"
    else
        warn "缺少 ${f}；p4/p5 会被格式化成空 ext4，首启需观察 init 是否报错"
    fi
done

echo
echo "-- 2. vmlinux.efi 格式 --"
if [[ -f "$VMLINUX" ]]; then
    if file "$VMLINUX" | grep -q 'EFI application'; then
        ok "file: EFI application"
    else
        bad "file 不是 EFI application：$(file "$VMLINUX")"
    fi
    # 先落临时文件再用 grep：避免 pipefail 把 strings 的 SIGPIPE 当成失败。
    strings -a "$VMLINUX" > "${TMP:-/tmp}/vmlinux.strings" 2>/dev/null || true
    if grep -q 'Linux version 6.6.76' "${TMP:-/tmp}/vmlinux.strings"; then
        ok "strings: Linux version 6.6.76"
    else
        bad "strings 未找到 Linux version 6.6.76"
    fi
    size=$(stat -c%s "$VMLINUX")
    if [[ "$size" -eq 28707328 ]]; then
        ok "大小: ${size} B（与 Stage 1.2 构建记录一致）"
    else
        warn "大小: ${size} B，与记录 28,707,328 B 不一致"
    fi
    sha256sum "$VMLINUX"
fi

echo
echo "-- 2b. 内核关键配置（GPT/NVMe/ext4/显示）--"
if [[ -f "$KCONFIG" ]]; then
    for item in \
        "CONFIG_EFI_PARTITION=y:GPT 分区解析" \
        "CONFIG_BLK_DEV_NVME=y:NVMe 块设备" \
        "CONFIG_NVME_CORE=y:NVMe 核心" \
        "CONFIG_EXT4_FS=y:ext4 根/系统分区" \
        "CONFIG_DEVTMPFS=y:/dev 自动创建" \
        "CONFIG_FB_EFI=y:UEFI 帧缓冲控制台" \
        "CONFIG_DRM_LOONGSON=y:龙芯显示驱动"; do
        key="${item%%:*}"
        desc="${item#*:}"
        grep -qx "$key" "$KCONFIG" \
            && ok "$key（$desc）" \
            || bad "缺少 $key（$desc）"
    done
else
    warn "缺少 kernel.config，无法核对 GPT/NVMe 配置"
fi

echo
echo "-- 3. EFI 镜像内容 --"
if [[ -f "$EFI" ]]; then
    size=$(stat -c%s "$EFI")
    if [[ "$size" -eq 67108864 ]]; then
        ok "大小: ${size} B（64 MiB）"
    else
        warn "大小: ${size} B，不是 64 MiB"
    fi
    need_mdir "vmlinux.efi"
    need_mdir "ramdisk.img"
    need_mdir "boot/grub/grub.cfg"
    need_mdir "EFI/BOOT/BOOTLOONGARCH64.EFI"
    sha256sum "$EFI"
fi

echo
echo "-- 4. GRUB 配置 --"
if [[ -f "$EFI" ]] && mcopy -i "$EFI" ::/boot/grub/grub.cfg "$TMP/grub.cfg" >/dev/null 2>&1; then
    GRUB="$TMP/grub.cfg"
    echo "  --- grub.cfg 关键行 ---"
    grep -nE 'linux |initrd |required_mount|hardware=|console=' "$GRUB" | sed 's/^/  /'
    echo "  ----------------------"
    grep -q 'linux /vmlinux.efi' "$GRUB" \
        && ok "使用 linux /vmlinux.efi" \
        || bad "未找到 linux /vmlinux.efi"
    grep -q 'initrd[[:space:]]*/ramdisk.img' "$GRUB" \
        && ok "加载 /ramdisk.img" \
        || bad "未找到 initrd /ramdisk.img"
    for p in nvme0n1p2 nvme0n1p3 nvme0n1p7; do
        grep -q "$p" "$GRUB" \
            && ok "挂载参数包含 $p" \
            || bad "挂载参数缺少 $p"
    done
    grep -q 'sda2\|sda3\|sda7' "$GRUB" \
        && bad "仍含 sda2/3/7，和 Ti600 的 nvme0n1 不匹配" \
        || ok "未发现 sda2/3/7 残留"
    grep -q 'hardware=ls3a5000' "$GRUB" \
        && ok "hardware=ls3a5000（匹配当前 ls3a5000 用户态）" \
        || warn "未找到 hardware=ls3a5000，确认是否有意切换产品"
    grep -q 'console=ttyS0,115200' "$GRUB" \
        && ok "串口 console=ttyS0,115200" \
        || warn "未找到串口 console，首启抓日志会困难"
    if grep -q '^[[:space:]]*set[[:space:]]\+timeout=' "$GRUB"; then
        ok "已设置 GRUB timeout"
    else
        warn "GRUB 未设置 timeout，真机首启会停在菜单等待回车"
    fi
else
    bad "无法从 EFI 镜像提取 grub.cfg"
fi

echo
echo "-- 5. 结论 --"
if [[ "$FAIL" -eq 0 ]]; then
    echo "  通过：EFI 包结构、vmlinux.efi 格式、GRUB 设备名均符合当前 Stage 1 设计。"
    echo "  注意：这只证明包内容正确，不证明真机可启动；下一步必须上机抓串口。"
else
    echo "  失败项：${FAIL}；警告项：${WARN}。先修复 FAIL，再刷机。"
fi

exit "$FAIL"
