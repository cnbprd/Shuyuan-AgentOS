#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# collect-3a6000-board-facts.sh
#
# 在龙芯 3A6000/7A2000 目标板（Loongnix、Ubuntu Live、或任何能启动的 Linux）上运行，
# 采集板级适配所需的真实事实：固件、PCI、存储、显示、GPU、网络、音频、串口、ACPI。
#
# 用法：
#   sh collect-3a6000-board-facts.sh
#   sh collect-3a6000-board-facts.sh /tmp/3a6000-facts
#
# 建议 root 运行（dmidecode/acpidump/dmesg 需要权限）；普通用户也能跑，缺权限的项会留空。
# 输出：board-facts-YYYYmmdd-HHMMSS.tar.gz

set -u
LC_ALL=C
export LC_ALL

OUT="${1:-board-facts-$(date +%Y%m%d-%H%M%S)}"
SUMMARY="$OUT/SUMMARY.txt"

mkdir -p "$OUT/commands" "$OUT/logs" "$OUT/sys" "$OUT/acpi" \
         "$OUT/storage" "$OUT/display" "$OUT/network" "$OUT/audio"

: > "$SUMMARY"

section() {
    printf '\n===== %s =====\n' "$*" | tee -a "$SUMMARY"
}

have() {
    command -v "$1" >/dev/null 2>&1
}

# cmd <name> <command...>
cmd() {
    name="$1"
    shift
    {
        printf '\n### %s\n' "$*"
        "$@" 2>&1
    } >> "$OUT/commands/$name.txt" || true
}

# shcmd <name> <shell string>
shcmd() {
    name="$1"
    shift
    {
        printf '\n### %s\n' "$*"
        sh -c "$*" 2>&1
    } >> "$OUT/commands/$name.txt" || true
}

section "1. 系统与内核"
cmd uname uname -a
cmd os-release cat /etc/os-release
cmd cmdline cat /proc/cmdline
cmd cpuinfo cat /proc/cpuinfo
cmd lscpu lscpu
cmd free free -h
cmd df df -h
cmd mount mount
cmd modules lsmod
cmd interrupts cat /proc/interrupts
cmd iomem cat /proc/iomem
cmd ioports cat /proc/ioports
shcmd cmdline-efi 'cat /sys/firmware/efi/fw_platform_size 2>/dev/null; ls -l /sys/firmware/efi 2>/dev/null'

section "2. 固件与主板"
if [ -r /sys/firmware/loongson/boardinfo ]; then
    cp /sys/firmware/loongson/boardinfo "$OUT/sys/boardinfo.txt" 2>/dev/null || true
    section "2.1 boardinfo"
    cat /sys/firmware/loongson/boardinfo 2>/dev/null | tee -a "$SUMMARY"
fi

if have dmidecode; then
    cmd dmidecode dmidecode -t 0,1,2,3,4,16,17
fi
if have efibootmgr; then
    cmd efibootmgr efibootmgr -v
fi
if have acpidump; then
    ( cd "$OUT/acpi" && acpidump > acpidump.dat 2>&1 )
    acpi_rc=$?
    if [ "$acpi_rc" -eq 0 ] && [ -s "$OUT/acpi/acpidump.dat" ]; then
        echo "acpidump collected: $OUT/acpi/acpidump.dat" | tee -a "$SUMMARY"
    else
        if [ -f "$OUT/acpi/acpidump.dat" ]; then
            mv "$OUT/acpi/acpidump.dat" "$OUT/acpi/acpidump.failed.txt" 2>/dev/null || true
            detail="见 acpi/acpidump.failed.txt"
        else
            detail="未生成输出文件"
        fi
        if [ "$acpi_rc" -eq 0 ]; then why="输出为空"; else why="rc=$acpi_rc"; fi
        echo "acpidump failed ($why; $detail)" | tee -a "$SUMMARY"
    fi
else
    echo "acpidump not installed: 未采集 ACPI 原始表（真机三证缺一项）" | tee -a "$SUMMARY"
fi
shcmd acpi-tables 'ls -l /sys/firmware/acpi/tables 2>/dev/null; for f in /sys/firmware/acpi/tables/*; do [ -f "$f" ] && echo "$f"; done'
shcmd device-tree 'ls -l /proc/device-tree 2>/dev/null; cat /proc/device-tree/model 2>/dev/null'

section "3. PCI / USB"
cmd lspci lspci -nnvv
cmd lspci-tree lspci -t
cmd lsusb lsusb
cmd lsusb-tree lsusb -t

section "4. 存储与分区"
cmd lsblk lsblk -o NAME,MAJ:MIN,RM,SIZE,RO,TYPE,FSTYPE,FSVER,LABEL,PARTLABEL,UUID,MOUNTPOINT
cmd blkid blkid
cmd partitions cat /proc/partitions
shcmd block-devices 'find /dev/block -maxdepth 3 -ls 2>/dev/null'
shcmd by-name 'for d in /dev/block/platform/*/by-name; do [ -d "$d" ] || continue; echo "== $d"; ls -l "$d"; done'
shcmd disk-by 'ls -l /dev/disk/by-* 2>/dev/null'
shcmd nvme 'command -v nvme >/dev/null 2>&1 && nvme list 2>&1 || echo "nvme-cli not found"'
shcmd smart 'command -v smartctl >/dev/null 2>&1 && smartctl --scan 2>&1 || echo "smartctl not found"'

section "5. 显示与 GPU"
shcmd drm-status 'for f in /sys/class/drm/*/status; do [ -e "$f" ] || continue; echo "== $f"; cat "$f" 2>/dev/null; done'
shcmd drm-modes 'for f in /sys/class/drm/*/modes; do [ -e "$f" ] || continue; echo "== $f"; cat "$f" 2>/dev/null; done'
shcmd drm-uevent 'for f in /sys/class/drm/card*/device/uevent; do [ -e "$f" ] || continue; echo "== $f"; cat "$f" 2>/dev/null; done'
shcmd dri 'ls -l /dev/dri 2>/dev/null; ls -l /dev/fb* 2>/dev/null'
shcmd modetest 'command -v modetest >/dev/null 2>&1 && modetest -c 2>&1 || echo "modetest not found"'
shcmd glxinfo 'command -v glxinfo >/dev/null 2>&1 && glxinfo -B 2>&1 || echo "glxinfo not found"'
shcmd es2info 'command -v es2_info >/dev/null 2>&1 && es2_info 2>&1 || echo "es2_info not found"'
shcmd vulkaninfo 'command -v vulkaninfo >/dev/null 2>&1 && vulkaninfo --summary 2>&1 || echo "vulkaninfo not found"'

section "6. 网络"
shcmd ip-addr 'ip addr 2>/dev/null || ifconfig -a 2>/dev/null'
shcmd ip-route 'ip route 2>/dev/null || route -n 2>/dev/null'
shcmd ethtool 'command -v ethtool >/dev/null 2>&1 || exit 0; for i in $(ls /sys/class/net 2>/dev/null); do echo "== $i"; ethtool -i "$i" 2>&1; done'

section "7. 音频"
cmd asound cat /proc/asound/cards
cmd aplay aplay -l

section "8. CPU 拓扑与温度"
shcmd cpu-topology 'for f in /sys/devices/system/cpu/cpu*/topology/thread_siblings_list; do [ -e "$f" ] || continue; echo "== $f"; cat "$f" 2>/dev/null; done'
shcmd thermal 'for z in /sys/class/thermal/thermal_zone*; do [ -d "$z" ] || continue; echo "== $z"; cat "$z/type" 2>/dev/null; cat "$z/temp" 2>/dev/null; done'

section "9. 内核日志"
if dmesg > "$OUT/logs/dmesg.txt" 2>&1; then
    echo "dmesg collected" | tee -a "$SUMMARY"
else
    echo "dmesg permission denied (run as root for full log)" | tee -a "$SUMMARY"
fi
grep -Ei 'loongson|lsdc|loonggpu|drm|nvme|ahci|sata|r8169|hda|xhci|usb|i2c|gpio|serial|ttyS|ttyAMA|efi|acpi' \
    "$OUT/logs/dmesg.txt" > "$OUT/logs/dmesg-filtered.txt" 2>&1 || true

section "10. 汇总"
{
    echo "3A6000 / 7A2000 board facts"
    echo "date: $(date -Is 2>/dev/null || date)"
    echo "host: $(hostname 2>/dev/null)"
    echo "kernel: $(uname -r)"
    echo "machine: $(uname -m)"
    echo
    echo "== boardinfo =="
    cat /sys/firmware/loongson/boardinfo 2>/dev/null
    echo
    echo "== cpu =="
    grep -m1 -Ei '^(Model Name|model name)[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true
    grep -m1 -Ei '^CPU Family[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true
    echo "processors: $(grep -c '^processor' /proc/cpuinfo 2>/dev/null || true)"
    echo
    echo "== storage =="
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,MOUNTPOINT 2>/dev/null
    echo
    echo "== display =="
    for f in /sys/class/drm/*/status; do
        [ -e "$f" ] || continue
        echo "$f: $(cat "$f" 2>/dev/null)"
    done
    echo
    echo "== network =="
    ip -brief addr 2>/dev/null || ip addr 2>/dev/null || ifconfig -a 2>/dev/null
    echo
    echo "== audio =="
    cat /proc/asound/cards 2>/dev/null
} >> "$SUMMARY" 2>&1

TARBALL="${OUT}.tar.gz"
if tar -czf "$TARBALL" "$OUT" 2>/dev/null; then
    echo
    echo "done: $TARBALL"
else
    TAR_FALLBACK="${OUT}.tar"
    if tar -cf "$TAR_FALLBACK" "$OUT" 2>/dev/null; then
        echo
        echo "done: $TAR_FALLBACK"
    else
        echo "[ERROR] 打包失败（gzip 与 tar 均失败）；请直接取目录：$OUT" >&2
        echo "summary: $SUMMARY" >&2
        exit 1
    fi
fi
echo "summary: $SUMMARY"

