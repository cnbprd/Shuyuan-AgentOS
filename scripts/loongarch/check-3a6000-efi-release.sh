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
    if [[ -s "$f" ]]; then
        ok "存在 $(basename "$f")（$(stat -c%s "$f") B）"
    elif [[ -f "$f" ]]; then
        bad "文件为空：$f"
    else
        bad "缺少 $f"
    fi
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
for f in system.img vendor.img eng_system.img; do
    need_file "${REL}/${f}"
done
if [[ -f "${REL}/userdata.img" ]]; then
    need_file "${REL}/userdata.img"
else
    warn "未提供 userdata.img；使用 flash.sh -r 且不加 -u，p7 会保持空 ext4，首启由 init 建目录"
fi
for f in sys_prod.img chip_prod.img; do
    if [[ -s "${REL}/${f}" ]]; then
        ok "存在 ${f}（$(stat -c%s "${REL}/${f}") B）"
    elif [[ -f "${REL}/${f}" ]]; then
        bad "${f} 存在但为空文件；若提供必须是有效镜像"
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
    grep -Eq '^[[:space:]]*linux[[:space:]]+/vmlinux\.efi([[:space:]]|$)' "$GRUB" \
        && ok "使用 linux /vmlinux.efi" \
        || bad "未找到有效的 linux /vmlinux.efi 启动行（注释不算）"
    grep -Eq '^[[:space:]]*initrd[[:space:]]+/ramdisk\.img([[:space:]]|$)' "$GRUB" \
        && ok "加载 /ramdisk.img" \
        || bad "未找到有效的 initrd /ramdisk.img 启动行（注释不算）"
    for item in "system:nvme0n1p2" "vendor:nvme0n1p3" "userdata:nvme0n1p7"; do
        part="${item%%:*}"
        dev="${item#*:}"
        if grep -Eq "ohos\\.required_mount\\.${part}=/dev/block/${dev}@" "$GRUB"; then
            ok "required_mount.${part} 使用 /dev/block/${dev}"
        else
            bad "required_mount.${part} 未指向 /dev/block/${dev}（设备名只出现在注释/其他位置不算）"
        fi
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

    # file(1) 对 ext4 镜像常输出 "ext2 filesystem data (extents)(64bit)"，需按 ext 家族匹配。
    fs_matches() {
        local req="$1" actual="$2"
        if [[ "$req" == "ext4" ]]; then
            printf '%s\n' "$actual" | grep -qiE 'ext[234] filesystem|ext4'
        else
            printf '%s\n' "$actual" | grep -qi "$req"
        fi
    }

    # GRUB 声明的文件系统必须与真实镜像一致：F2FS 镜像 + ext4 cmdline 会让 init 在 required mount abort。
    req_fs=$(grep -o 'ohos\.required_mount\.userdata=[^ ]*' "$GRUB" | head -1 | awk -F@ '{print $3}')
    if [[ -n "$req_fs" && -f "${REL}/userdata.img" ]]; then
        actual_fs=$(file -b "${REL}/userdata.img" 2>/dev/null || true)
        if fs_matches "$req_fs" "$actual_fs"; then
            ok "userdata.img 实际文件系统与 GRUB 一致（$req_fs）"
        else
            bad "userdata.img 实际文件系统与 GRUB 不一致：GRUB=$req_fs，file=$actual_fs"
        fi
    elif [[ ! -f "${REL}/userdata.img" ]]; then
        if [[ "$req_fs" == "ext4" ]]; then
            ok "未提供 userdata.img，GRUB 要求 $req_fs；flash.sh -r 不加 -u 时 p7 为空 ext4"
        else
            warn "未提供 userdata.img，且 GRUB 要求 $req_fs；确认 flash.sh 的 mkfs 分支支持"
        fi
    else
        warn "无法从 GRUB 提取 userdata 文件系统类型"
    fi
    for part in system vendor; do
        req_part_fs=$(grep -o "ohos\.required_mount\.${part}=[^ ]*" "$GRUB" | head -1 | awk -F@ '{print $3}')
        if [[ -n "$req_part_fs" && -f "${REL}/${part}.img" ]]; then
            actual_part_fs=$(file -b "${REL}/${part}.img" 2>/dev/null || true)
            if fs_matches "$req_part_fs" "$actual_part_fs"; then
                ok "${part}.img 实际文件系统与 GRUB 一致（$req_part_fs）"
            else
                bad "${part}.img 实际文件系统与 GRUB 不一致：GRUB=$req_part_fs，file=$actual_part_fs"
            fi
        fi
    done

    if mcopy -i "$EFI" ::/vmlinux.efi "$TMP/efi-vmlinux.efi" >/dev/null 2>&1 && [[ -f "$VMLINUX" ]]; then
        if cmp -s "$TMP/efi-vmlinux.efi" "$VMLINUX"; then
            ok "EFI 内嵌 vmlinux.efi 与包根一致"
        else
            bad "EFI 内嵌 vmlinux.efi 与包根不一致（只换包根内核不会生效）"
        fi
    else
        warn "无法从 EFI 提取 vmlinux.efi 做比对"
    fi
    if mcopy -i "$EFI" ::/ramdisk.img "$TMP/efi-ramdisk.img" >/dev/null 2>&1 \
        && [[ -s "$RAMDISK" ]]; then
        if cmp -s "$TMP/efi-ramdisk.img" "$RAMDISK"; then
            ok "EFI 内嵌 ramdisk.img 与包根一致"
        else
            bad "EFI 内嵌 ramdisk.img 与包根不一致（只换包根 ramdisk/initrd 不会生效，必须重打 efi.img）"
        fi
    else
        bad "无法从 EFI 提取 ramdisk.img 或包根 ramdisk 为空，无法确认 initrd 一致性"
    fi
    if [[ -f "${REL}/grub.cfg" ]]; then
        if cmp -s "$GRUB" "${REL}/grub.cfg"; then
            ok "EFI 内嵌 grub.cfg 与包根一致"
        else
            bad "EFI 内嵌 grub.cfg 与包根不一致（改包根 grub.cfg 必须重打 efi.img）"
        fi
    fi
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
