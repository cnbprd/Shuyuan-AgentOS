#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# check-install-usb-image.sh — 核对「正式安装 U 盘镜像」与本机最新安装输入是否一致（新鲜度校验，只读）。
#
# 为什么要有它：安装 U 盘镜像 p1（ESP）内嵌一份营室 initramfs（install-yingshi.img）、安装器专用
# grub.cfg、SY-INSTALL-TAG、autorun.inf/.VolumeIcon.ico；p2（ext4 载荷）内嵌 release 源 6 个镜像、
# /SHA256SUMS 与 /policy/partition.json。共享校验器 common/shuyuan-verify-image.py 只查 GPT 结构与
# .sha256 自洽，查不出「镜像内容比本机输入旧」（D1077 就出过正式镜像内嵌旧 initramfs、sidecar 还是
# 更早版本的事故）。本脚本把「镜像里的内容 == 本机当前输入」逐项钉死：过期即 [FAIL]、rc=1，并打印
# 镜像内与本机两边的大小/SHA-256，提示用 build-install-usb-image.sh 重建。只读镜像，不写任何输入。
# D1110 起 p2 /images/* 不只核对 /SHA256SUMS 的清单行（那只是「声明」），还会用 debugfs 把 ext4 里
# 的实际文件字节抽出来复算 SHA-256（那才是「事实」，大小另经 debugfs stat 报出供定位）：清单行
# 全新而实际内容过期/损坏的镜像旧版会放行，本版必 [FAIL]。
# D1111 起还核对 ESP 的「模板基线」：ESP 以 release 源 efi.img 为模板构建，构建只显式改写
# install-yingshi.img / boot/grub/grub.cfg、删 ramdisk.img、新增 SY-INSTALL-TAG / .VolumeIcon.ico /
# autorun.inf；模板里其余文件（引导程序、grub 模块、字体、主题…）若镜像内仍是旧版而 efi.img 已更新，
# 旧版只认被点名的那几个路径不会报错——本版把 efi.img 与 ESP 两棵树整树解出逐路径对比（缺失/多余/
# 类型/字节），模板文件除被覆盖的 grub.cfg 与删掉的 ramdisk.img 外必须与 efi.img 同字节。
# D1112 起再核对 p2 的「目录树基线」：p2 由 build-install-usb-image.sh 第 [1/5] 步只产出 /images/ 6 个
# 镜像、/policy/partition.json、/SHA256SUMS（外加 mke2fs 自动建的 /lost+found）；旧版只按点名路径读内容，
# p2 里多出来的旧构建残留/备份/额外目录（如 /images/efi.img.old、/backup/）不会被发现——本版用 debugfs
# 递归枚举 p2 全树，逐路径核对缺失、多余、类型（file/dir/symlink）。
# D1113 起再核对「GPT 布局基线」：共享校验器只验证 GPT 结构性自洽（CRC、主备一致、范围合法），
# 不验证 GPT 是否等于当前 mkusb_gpt.py 的确定性产物：磁盘 GUID（"SHUYUANOSDISK001"）、分区唯一
# GUID（…0001/…0002）、分区名（EFI / SHUYUAN_PAYLOAD）、属性 0、p1 首 LBA 2048（1 MiB 对齐）、
# p1/p2 相邻、p2 末 LBA = 总扇区−34、可用区 34..p2_last、主表 LBA 2、备表 LBA 总扇区−33、MBR
# 唯一 0xEE 表项（起始 LBA 1、扇区数 总扇区−1、其余 3 项零、0..445 零、55AA），以及两段间隙
# 零填充（LBA 34..2048 与 p1 FAT 文件系统尾到 p2 首）——旧构建器/别的工具产出的「结构合法但
# 元数据不同」的镜像旧版全绿放行，本版按 mkusb_gpt.py 的构造公式逐字段 + 整段逐字节核对。
# D1114 起再核对 ESP 的「FAT32 结构基线」：上面 1)–7) 都经 mtools 读 ESP，而 mtools 只看主引导扇区的
# BPB 与 FAT1——双 FAT 不同步（只写 FAT1）、备份引导扇区（LBA 6）被破坏、FSInfo 的 freeCount/nextFree
# 与实际不符、FAT 里多出无目录项引用的孤儿簇、交叉链/成环、簇链长度与文件大小不符、BPB 字段被改
# （如 BPB_HiddSec）都不影响 mtools 读出同样的文件，旧版全绿放行——本版按 efi.img 模板的 FAT32 几何
# 直读 p1 的 64 MiB 文件系统区：BPB == 模板（仅卷标域）+ 备份引导扇区 == 引导扇区 + FSInfo 与 FAT 实算
# 一致 + FAT1 == FAT2 逐字节 + 全树簇链自洽（已分配簇 == 被引用簇，无孤儿/交叉/环，链长 == ceil(size/簇)）。
#
# 环境变量（与 build-install-usb-image.sh 同风格；显式空值视为错误）：
#   IMAGE        正式安装 U 盘镜像（默认 $REPO_ROOT/release/installer/shuyuan-install-usb.img）
#   INITRAMFS    本机最新营室 initramfs（默认 $REPO_ROOT/release/installer/install-yingshi.img；
#                同名 .sha256 若存在必须与文件一致，否则直接判本地输入损坏）
#   RELEASE_DIR  release 源目录（默认 $REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix）
#   GRUB_CFG     安装器 grub 配置（默认 <script>/grub-installer.cfg）
#   VOLUME_LABEL ESP 卷标 / autorun label，[A-Z0-9_]{1,11}（默认 SHUYUAN_OS）
#   FSCK         1 = 额外对 p2 载荷跑 e2fsck -fn（慢，默认 0）
#
# 退出码：0 全部一致；1 有不一致/缺失或本地输入损坏（逐项已打印 [OK]/[FAIL]）；2 用法错误。
# 依赖：bash、python3、mtools（mdir/mcopy）、e2fsprogs（dumpe2fs/debugfs；FSCK=1 另需 e2fsck）、
#       sha256sum、cmp、mktemp、stat、realpath、tr、sed。
set -euo pipefail

die() {
    printf '[FAIL] %s\n' "$*" >&2
    exit 1
}

usage_error() {
    printf 'ERROR: %s\n' "$*" >&2
    printf 'usage: check-install-usb-image.sh (no arguments; configure via environment)\n' >&2
    exit 2
}

has_control() {
    local value=$1
    local LC_ALL=C
    [[ "$value" == *[[:cntrl:]]* ]]
}

canonicalize_path() {
    local label=$1 raw=$2 varname=$3 kind=${4:-file}
    [ -n "$raw" ] || die "$label must not be empty"
    if has_control "$raw"; then
        die "$label contains control characters"
    fi
    case "$raw" in
        -*) die "$label must not start with '-'" ;;
    esac
    if [ "$kind" = file ]; then
        case "$raw" in
            */|*/.|*/..) die "$label must name a file: $raw" ;;
        esac
    else
        case "$raw" in
            */.|*/..) die "$label must name a directory: $raw" ;;
        esac
    fi
    local resolved
    if ! resolved=$(realpath -m -s -- "$raw"); then
        die "$label cannot be resolved: $raw"
    fi
    [ -n "$resolved" ] || die "$label cannot be resolved: $raw"
    printf -v "$varname" '%s' "$resolved"
}

read_env() {
    local name=$1 default=$2 varname=$3
    if [ "${!name+x}" = x ]; then
        local value=${!name}
        [ -n "$value" ] || die "$name must not be empty when set"
        printf -v "$varname" '%s' "$value"
    else
        printf -v "$varname" '%s' "$default"
    fi
}

require_regular_nonempty() {
    local label=$1 path=$2
    if [ -L "$path" ]; then
        die "$label is a symlink: $path"
    fi
    if [ ! -e "$path" ]; then
        die "missing $label: $path"
    fi
    if [ ! -f "$path" ]; then
        die "$label is not a regular file: $path"
    fi
    if [ ! -s "$path" ]; then
        die "$label is empty: $path"
    fi
    if [ ! -r "$path" ]; then
        die "$label is not readable: $path"
    fi
}

sha_of() {
    local line
    line=$(sha256sum -- "$1") || die "sha256sum failed: $1"
    printf '%s' "${line%% *}"
}

short_sha() {
    local s=$1
    printf '%s…%s' "${s:0:8}" "${s: -8}"
}

OK_N=0
FAIL_N=0
ok() {
    printf '[OK]   %s\n' "$*"
    OK_N=$((OK_N + 1))
}
bad() {
    printf '[FAIL] %s\n' "$*"
    FAIL_N=$((FAIL_N + 1))
}

if [ "$#" -ne 0 ]; then
    usage_error "unexpected argument(s): $*"
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)

read_env IMAGE "$REPO_ROOT/release/installer/shuyuan-install-usb.img" RAW_IMAGE
read_env INITRAMFS "$REPO_ROOT/release/installer/install-yingshi.img" RAW_INITRAMFS
read_env RELEASE_DIR "$REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix" RAW_RELEASE_DIR
read_env GRUB_CFG "$SCRIPT_DIR/grub-installer.cfg" RAW_GRUB_CFG
read_env VOLUME_LABEL "SHUYUAN_OS" VOLUME_LABEL
read_env FSCK "0" FSCK

case "$FSCK" in
    0|1) ;;
    *) usage_error "FSCK must be 0 or 1: $FSCK" ;;
esac

canonicalize_path IMAGE "$RAW_IMAGE" IMAGE file
canonicalize_path INITRAMFS "$RAW_INITRAMFS" INITRAMFS file
canonicalize_path RELEASE_DIR "$RAW_RELEASE_DIR" RELEASE_DIR dir
canonicalize_path GRUB_CFG "$RAW_GRUB_CFG" GRUB_CFG file

validate_label() {
    local value=$1
    case "$value" in
        *[!A-Z0-9_]*) die "VOLUME_LABEL must match [A-Z0-9_]{1,11}: $value" ;;
    esac
    if [ "${#value}" -lt 1 ] || [ "${#value}" -gt 11 ]; then
        die "VOLUME_LABEL must match [A-Z0-9_]{1,11}: $value"
    fi
}
validate_label "$VOLUME_LABEL"

# ---- 本地输入先验（不读大镜像，坏输入快速失败）----
for tool in python3 mcopy mdir sha256sum cmp mktemp stat realpath tr sed dumpe2fs debugfs; do
    command -v "$tool" >/dev/null || die "missing host tool $tool"
done
if [ "$FSCK" = 1 ]; then
    command -v e2fsck >/dev/null || die "missing host tool e2fsck (FSCK=1)"
fi

require_regular_nonempty "INITRAMFS" "$INITRAMFS"
require_regular_nonempty "GRUB_CFG" "$GRUB_CFG"
[ -d "$RELEASE_DIR" ] || die "RELEASE_DIR is not a directory: $RELEASE_DIR"

LOCAL_INIT_SHA=$(sha_of "$INITRAMFS")
LOCAL_INIT_SZ=$(stat -c '%s' -- "$INITRAMFS")
if [ -e "$INITRAMFS.sha256" ] || [ -L "$INITRAMFS.sha256" ]; then
    require_regular_nonempty "INITRAMFS.sha256" "$INITRAMFS.sha256"
    LOCAL_INIT_SIDECAR=$(tr -d '\r' < "$INITRAMFS.sha256" | awk 'NR==1 {print $1}')
    if [ "$LOCAL_INIT_SIDECAR" != "$LOCAL_INIT_SHA" ]; then
        die "本机 INITRAMFS 与同名 .sha256 不一致（本地输入已过期）: $(short_sha "$LOCAL_INIT_SHA") vs $(short_sha "$LOCAL_INIT_SIDECAR")"
    fi
fi

RELEASE_IMAGES="efi.img system.img vendor.img eng_system.img vmlinux.efi ramdisk.img"
for n in $RELEASE_IMAGES; do
    require_regular_nonempty "$n" "$RELEASE_DIR/$n"
done
require_regular_nonempty "partition_config.json" "$RELEASE_DIR/flash_tool/partition_config.json"
VOLUME_ICON="$SCRIPT_DIR/common/shuyuan-volume-icon.ico"
require_regular_nonempty "shuyuan-volume-icon.ico" "$VOLUME_ICON"

# ---- 镜像本体 ----
require_regular_nonempty "IMAGE" "$IMAGE"
if [ ! -e "$IMAGE.sha256" ] || [ -L "$IMAGE.sha256" ] || [ ! -f "$IMAGE.sha256" ] || [ ! -s "$IMAGE.sha256" ]; then
    die "缺少镜像旁路校验文件（正式发布必须带）：$IMAGE.sha256"
fi

VERIFY_OUT=$(python3 "$SCRIPT_DIR/common/shuyuan-verify-image.py" "$IMAGE" 2>&1) || {
    printf '%s\n' "$VERIFY_OUT" >&2
    die "共享校验器 common/shuyuan-verify-image.py 未通过（GPT 结构 / .sha256 自洽），后续内容检查中止"
}
ok "共享校验器通过（GPT 主/备份头 + CRC32 + sidecar 自洽）"

TMP=$(mktemp -d /tmp/sy-usb-check.XXXXXX) || die "cannot create temporary workspace"
cleanup() {
    rm -rf -- "$TMP" || true
}
trap cleanup EXIT

# ---- GPT 分区定位（p1 ESP / p2 payload）----
if ! GPT_OUT=$(python3 - "$IMAGE" <<'PY'
import struct, sys, uuid
p = sys.argv[1]
ESP_GUID = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
LNX_GUID = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
with open(p, "rb") as f:
    f.seek(512)
    hdr = f.read(512)
    if hdr[:8] != b"EFI PART":
        sys.exit("no primary GPT header")
    entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
    num = struct.unpack_from("<I", hdr, 80)[0]
    esz = struct.unpack_from("<I", hdr, 84)[0]
    if not (1 <= num <= 4096 and 128 <= esz <= 1024):
        sys.exit("bad GPT entry geometry")
    f.seek(entries_lba * 512)
    ents = f.read(num * esz)
    if len(ents) != num * esz:
        sys.exit("short GPT entries read")
parts = []
for i in range(num):
    e = ents[i * esz:(i + 1) * esz]
    if e[:16] == b"\x00" * 16:
        continue
    first, last = struct.unpack_from("<QQ", e, 32)
    parts.append((e[:16], first, last))
esp = [x for x in parts if x[0] == ESP_GUID]
lnx = [x for x in parts if x[0] == LNX_GUID]
if len(parts) != 2 or len(esp) != 1 or len(lnx) != 1:
    sys.exit("GPT layout is not exactly one ESP + one Linux filesystem partition (got %d entries)" % len(parts))
print("P1_OFF=%d" % (esp[0][1] * 512))
print("P1_BYTES=%d" % ((esp[0][2] - esp[0][1] + 1) * 512))
print("P2_OFF=%d" % (lnx[0][1] * 512))
print("P2_BYTES=%d" % ((lnx[0][2] - lnx[0][1] + 1) * 512))
PY
); then
    die "GPT 分区解析失败：$GPT_OUT"
fi
P1_OFF=""
P1_BYTES=""
P2_OFF=""
P2_BYTES=""
while IFS= read -r kv; do
    case "$kv" in
        P1_OFF=*) P1_OFF=${kv#P1_OFF=} ;;
        P1_BYTES=*) P1_BYTES=${kv#P1_BYTES=} ;;
        P2_OFF=*) P2_OFF=${kv#P2_OFF=} ;;
        P2_BYTES=*) P2_BYTES=${kv#P2_BYTES=} ;;
    esac
done <<< "$GPT_OUT"
for v in P1_OFF P1_BYTES P2_OFF P2_BYTES; do
    case "${!v}" in
        ''|*[!0-9]*) die "GPT 分区解析结果异常（$v=${!v}）" ;;
    esac
done
ok "GPT 分区：p1 ESP @$P1_OFF ($P1_BYTES B)，p2 payload @$P2_OFF ($P2_BYTES B)"

# ---- GPT 布局基线（D1113）----
# 共享校验器只验证 GPT 结构性自洽；这里按 mkusb_gpt.py 的构造公式核对整层「构建器确定性元数据」：
# 几何、主/备头、两个分区项、MBR、以及元数据区外的两段间隙零填充（LBA 34..2048；p1 FAT 文件系统尾到 p2 首）。
GPTBASE_REPORT="$TMP/gpt-baseline.report"
python3 - "$IMAGE" "$GPTBASE_REPORT" <<'PY' || die "GPT 布局基线核对脚本失败"
import os, struct, sys, uuid

img, out = sys.argv[1], sys.argv[2]
S = 512
total = os.stat(img).st_size // S
if total < 68:
    sys.exit("镜像过小（%d 扇区），无法核对 GPT 布局基线" % total)

f = open(img, "rb")


def rd(off, n):
    f.seek(off)
    b = f.read(n)
    if len(b) != n:
        sys.exit("读取镜像元数据越界: off=%d len=%d" % (off, n))
    return b


mbr = rd(0, S)
h1 = rd(S, S)
ents = rd(2 * S, 128 * 128)
h2 = rd((total - 1) * S, S)
bents = rd((total - 33) * S, 128 * 128)

ESP_TYPE = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
LNX_TYPE = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
DISK_GUID = uuid.UUID("53485559-5541-4E4F-5344-49534B303031").bytes_le
UNIQ_ESP = uuid.UUID(int=0x53590000000000000000000000000001).bytes_le
UNIQ_PAY = uuid.UUID(int=0x53590000000000000000000000000002).bytes_le


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def u64(b, o):
    return struct.unpack_from("<Q", b, o)[0]


def gs(b):
    return str(uuid.UUID(bytes_le=b))


def hdr(b):
    return {"rev": u32(b, 8), "hsz": u32(b, 12), "crc": u32(b, 16), "my": u64(b, 24),
            "alt": u64(b, 32), "fu": u64(b, 40), "lu": u64(b, 48), "disk": b[56:72],
            "ent": u64(b, 72), "num": u32(b, 80), "esz": u32(b, 84), "ecrc": u32(b, 88)}


H1 = hdr(h1)
H2 = hdr(h2)
E = [ents[i * 128:(i + 1) * 128] for i in range(128)]


def nm(e):
    return e[56:128].decode("utf-16-le", "replace").split("\x00", 1)[0]


p1f, p1l = u64(E[0], 32), u64(E[0], 40)
p2f, p2l = u64(E[1], 32), u64(E[1], 40)
p1s = p1l - p1f + 1
p2s = p2l - p2f + 1

F = {"GEO": [], "HDR": [], "ENT": [], "MBR": [], "PAD": []}


def fail(cat, msg):
    F[cat].append(msg)


# ---- 几何：mkusb_gpt.py geometry() ----
if p1f != 2048:
    fail("GEO", "GPT p1 首 LBA 是 %d，mkusb_gpt.py 固定为 2048（1 MiB 对齐）" % p1f)
elif p1s % 2048 != 0:
    fail("GEO", "GPT p1 大小 %d 扇区不是 2048 扇区（1 MiB）的整数倍" % p1s)
if p2f != p1l + 1:
    fail("GEO", "GPT p2 首 LBA %d 与 p1 末 LBA %d 不相邻（mkusb_gpt.py 令 p2_first = p1_last + 1）" % (p2f, p1l))
if p2s <= 0 or p2s % 2048 != 0:
    fail("GEO", "GPT p2 大小 %d 扇区不是 2048 扇区（1 MiB）的整数倍" % p2s)
if p2l != total - 34:
    fail("GEO", "GPT p2 末 LBA %d ≠ 总扇区 %d − 34（镜像尾部应为 32 扇区备份分区表 + 1 扇区备份头）" % (p2l, total))
if H1["fu"] != 34 or H2["fu"] != 34:
    fail("GEO", "GPT firstUsableLBA 主头 %d / 备头 %d，期望 34（主分区表 LBA 2 起 32 扇区之后）" % (H1["fu"], H2["fu"]))
if H1["lu"] != p2l or H2["lu"] != p2l:
    fail("GEO", "GPT lastUsableLBA 主头 %d / 备头 %d，期望 p2 末 LBA %d（mkusb_gpt.py 令 last_usable = p2_last）" % (H1["lu"], H2["lu"], p2l))
if H1["ent"] != 2:
    fail("GEO", "GPT 主分区表 LBA 是 %d，期望 2" % H1["ent"])
if H2["ent"] != total - 33:
    fail("GEO", "GPT 备份分区表 LBA 是 %d，期望 总扇区−33 = %d" % (H2["ent"], total - 33))

# ---- GPT 主/备头 ----
if H1["rev"] != 0x00010000 or H2["rev"] != 0x00010000:
    fail("HDR", "GPT 头 revision 主头 0x%08x / 备头 0x%08x，期望 0x00010000" % (H1["rev"], H2["rev"]))
if H1["hsz"] != 92 or H2["hsz"] != 92:
    fail("HDR", "GPT headerSize 主头 %d / 备头 %d，期望 92" % (H1["hsz"], H2["hsz"]))
if any(h1[20:24]) or any(h2[20:24]):
    fail("HDR", "GPT 头 reserved 字段非零（主头 %d 字节 / 备头 %d 字节），期望全零" % (
        sum(1 for x in h1[20:24] if x), sum(1 for x in h2[20:24] if x)))
if any(h1[92:]) or any(h2[92:]):
    fail("HDR", "GPT 头 92..511 填充区非零（主头 %d 字节 / 备头 %d 字节），期望全零" % (
        sum(1 for x in h1[92:] if x), sum(1 for x in h2[92:] if x)))
if H1["disk"] != DISK_GUID or H2["disk"] != DISK_GUID:
    fail("HDR", "GPT 磁盘 GUID 主头 %s / 备头 %s，期望 mkusb_gpt.py 固定值 53485559-5541-4E4F-5344-49534B303031（\"SHUYUANOSDISK001\"）" % (
        gs(H1["disk"]), gs(H2["disk"])))
if H1["my"] != 1 or H1["alt"] != total - 1:
    fail("HDR", "GPT 主头 MyLBA/AlternateLBA = %d/%d，期望 1/%d" % (H1["my"], H1["alt"], total - 1))
if H2["my"] != total - 1 or H2["alt"] != 1:
    fail("HDR", "GPT 备头 MyLBA/AlternateLBA = %d/%d，期望 %d/1" % (H2["my"], H2["alt"], total - 1))
if H1["num"] != 128 or H2["num"] != 128:
    fail("HDR", "GPT 分区项数量 主头 %d / 备头 %d，期望 128" % (H1["num"], H2["num"]))
if H1["esz"] != 128 or H2["esz"] != 128:
    fail("HDR", "GPT 分区项大小 主头 %d / 备头 %d，期望 128" % (H1["esz"], H2["esz"]))

# ---- GPT 分区项 ----
exp_p1l = 2048 + p1s - 1
exp_p2f = exp_p1l + 1
exp_p2l = total - 34


def chk_part(idx, label, tguid, uguid, want_name, first, last):
    e = E[idx]
    if e[:16] != tguid:
        fail("ENT", "GPT entry%d（%s）类型 GUID 是 %s，期望 %s" % (idx, label, gs(e[:16]), gs(tguid)))
    if e[16:32] != uguid:
        fail("ENT", "GPT entry%d（%s）唯一 GUID 是 %s，期望 mkusb_gpt.py 固定值 %s" % (idx, label, gs(e[16:32]), gs(uguid)))
    a_first, a_last, attrs = u64(e, 32), u64(e, 40), u64(e, 48)
    if a_first != first or a_last != last:
        fail("ENT", "GPT entry%d（%s）LBA 范围 %d..%d，期望 %d..%d" % (idx, label, a_first, a_last, first, last))
    if attrs != 0:
        fail("ENT", "GPT entry%d（%s）属性位 0x%x 非零，期望 0" % (idx, label, attrs))
    got = nm(e)
    if got != want_name:
        fail("ENT", "GPT entry%d 分区名是「%s」，期望「%s」" % (idx, got, want_name))
    enc = want_name.encode("utf-16-le")
    pad = e[56 + len(enc):128]
    if any(pad):
        fail("ENT", "GPT entry%d 分区名填充区非零（「%s」之后 %d 字节非零），期望全零" % (idx, want_name, sum(1 for x in pad if x)))


chk_part(0, "ESP", ESP_TYPE, UNIQ_ESP, "EFI", 2048, exp_p1l)
chk_part(1, "payload", LNX_TYPE, UNIQ_PAY, "SHUYUAN_PAYLOAD", exp_p2f, exp_p2l)

unused = [i for i in range(2, 128) if any(E[i])]
if unused:
    fail("ENT", "GPT 未用分区项 2..128 有 %d 项非零（首个 entry%d），期望全零（mkusb_gpt.py 只写 entry0/entry1）" % (
        len(unused), unused[0]))


def build_ent(name, tguid, uguid, first, last):
    e = bytearray(128)
    e[0:16] = tguid
    e[16:32] = uguid
    struct.pack_into("<QQQ", e, 32, first, last, 0)
    enc = name.encode("utf-16-le")
    e[56:56 + len(enc)] = enc
    return bytes(e)


exp_ents = (build_ent("EFI", ESP_TYPE, UNIQ_ESP, 2048, exp_p1l)
            + build_ent("SHUYUAN_PAYLOAD", LNX_TYPE, UNIQ_PAY, exp_p2f, exp_p2l)
            + bytes(126 * 128))
if not F["ENT"] and ents != exp_ents:
    fail("ENT", "GPT 主分区表 != mkusb_gpt.py 重算结果（存在未归类的字节差异）")
if not F["ENT"] and bents != exp_ents:
    fail("ENT", "GPT 备份分区表 != mkusb_gpt.py 重算结果（存在未归类的字节差异）")

# ---- MBR ----
exp_mbr = bytearray(512)
exp_mbr[446:462] = bytes([0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF]) + struct.pack("<II", 1, min(total - 1, 0xFFFFFFFF))
exp_mbr[510:512] = b"\x55\xaa"
exp_mbr = bytes(exp_mbr)
if mbr[:446] != bytes(446):
    fail("MBR", "MBR 引导代码区 0..445 有 %d 字节非零，期望全零（mkusb_gpt.py 不写引导代码）" % sum(1 for x in mbr[:446] if x))
if mbr[446:510] != exp_mbr[446:510]:
    diffs = []
    for i in range(4):
        a = mbr[446 + 16 * i:446 + 16 * (i + 1)]
        b = exp_mbr[446 + 16 * i:446 + 16 * (i + 1)]
        if a != b:
            diffs.append("entry%d 实际 %s 期望 %s" % (i, a.hex(), b.hex()))
    fail("MBR", "MBR 保护分区表 446..509 与 mkusb_gpt.py 不符（期望唯一 0xEE 表项：起始 LBA 1、扇区数 %d = 总扇区−1、CHS 00/02/00→FF/FF/FF，其余 3 项全零）：%s" % (
        total - 1, "；".join(diffs)))
if mbr[510:512] != b"\x55\xaa":
    fail("MBR", "MBR 尾签名是 %s，期望 55aa" % mbr[510:512].hex())
if not F["MBR"] and mbr != exp_mbr:
    fail("MBR", "MBR != mkusb_gpt.py 重算结果（存在未归类的字节差异）")

# ---- 间隙零填充 ----
def scan_zero(off, n):
    nz = 0
    first = None
    done = 0
    while done < n:
        f.seek(off + done)
        b = f.read(min(8 << 20, n - done))
        if not b:
            break
        if b.count(0) != len(b):
            for i, x in enumerate(b):
                if x:
                    nz += 1
                    if first is None:
                        first = off + done + i
        done += len(b)
    return nz, first


gap_off, gap_len = 34 * S, (2048 - 34) * S
nz, first = scan_zero(gap_off, gap_len)
if nz:
    fail("PAD", "GPT 间隙 LBA 34..2048（偏移 %d..%d，%d B）有 %d 字节非零（首个在偏移 %d）—— mkusb_gpt.py 产物该段应全零" % (
        gap_off, gap_off + gap_len - 1, gap_len, nz, first))

p1_off = 2048 * S
bpb = rd(p1_off, S)
bps = struct.unpack_from("<H", bpb, 11)[0]
tot16 = struct.unpack_from("<H", bpb, 19)[0]
tot32 = struct.unpack_from("<I", bpb, 32)[0]
fs_sectors = tot16 if tot16 else tot32
fs_bytes = fs_sectors * bps
p2_off = p2f * S
if bps == 0 or fs_bytes <= 0 or p1_off + fs_bytes > p2_off:
    fail("PAD", "无法从 p1 的 FAT BPB 算出文件系统大小（bps=%d fs_sectors=%d → %d B；p1 末偏移 %d），p1 尾零填充未核对" % (
        bps, fs_sectors, fs_bytes, p2_off))
else:
    tail_off = p1_off + fs_bytes
    tail_len = p2_off - tail_off
    nz2, first2 = scan_zero(tail_off, tail_len)
    if nz2:
        fail("PAD", "p1 分区 FAT 文件系统尾到 p2 首（偏移 %d..%d，%d B = %d MiB）有 %d 字节非零（首个在偏移 %d）—— mkusb_gpt.py 产物该段应全零" % (
            tail_off, p2_off - 1, tail_len, tail_len // (1 << 20), nz2, first2))

lines = []
for cat in ("GEO", "HDR", "ENT", "MBR", "PAD"):
    for m in F[cat]:
        lines.append("FAIL\t" + m)
if not F["GEO"]:
    lines.append("OK\tGPT 几何 == mkusb_gpt.py：p1 首 LBA 2048、p1 末 LBA %d、p2 首 LBA %d（与 p1 相邻）、p2 末 LBA %d = 总扇区 %d − 34（p1 %d MiB / p2 %d MiB）、可用区 34..%d、主表 LBA 2、备表 LBA %d" % (
        p1l, p2f, p2l, total, p1s // 2048, p2s // 2048, p2l, total - 33))
if not F["HDR"]:
    lines.append("OK\tGPT 主/备头 == mkusb_gpt.py：revision 0x00010000、headerSize 92、92..511 填充全零、磁盘 GUID 53485559-5541-4E4F-5344-49534B303031（\"SHUYUANOSDISK001\"）、128 项 × 128 B、主头 CRC 0x%08X / 备头 CRC 0x%08X" % (
        H1["crc"], H2["crc"]))
if not F["ENT"]:
    lines.append("OK\tGPT 分区项 == mkusb_gpt.py：entry0 ESP 类型 + 唯一 GUID 53590000-0000-0000-0000-000000000001 + 名「EFI」+ 属性 0 + LBA %d..%d；entry1 Linux 类型 + 唯一 GUID 53590000-0000-0000-0000-000000000002 + 名「SHUYUAN_PAYLOAD」+ 属性 0 + LBA %d..%d；未用 126 项全零" % (
        2048, exp_p1l, exp_p2f, exp_p2l))
if not F["MBR"]:
    lines.append("OK\tMBR == mkusb_gpt.py：0..445 全零 + 唯一 0xEE 保护表项（起始 LBA 1、扇区数 %d = 总扇区−1、CHS 00/02/00→FF/FF/FF）+ 其余 3 项全零 + 55AA" % (total - 1))
if not F["PAD"]:
    lines.append("OK\tGPT 元数据区外间隙零填充：LBA 34..2048 共 %d B + p1 FAT 文件系统尾（偏移 %d）到 p2 首（偏移 %d）共 %d B（%d MiB）全部为 0" % (
        gap_len, 2048 * S + fs_bytes, p2_off, p2_off - (2048 * S + fs_bytes), (p2_off - (2048 * S + fs_bytes)) // (1 << 20)))
nfail = sum(len(F[c]) for c in F)
lines.append("SUMMARY\t%d\t%d" % (nfail, len(lines) - nfail))
with open(out, "w", encoding="utf-8") as fo:
    fo.write("\n".join(lines) + "\n")
PY
while IFS=$'\t' read -r kind msg; do
    case "$kind" in
        FAIL) bad "$msg" ;;
        OK) ok "$msg" ;;
    esac
done < "$GPTBASE_REPORT"

# ---- ESP（p1）内容新鲜度 ----
ESP_SPEC="$IMAGE@@$P1_OFF"
if ! MDIR_HEAD=$(mdir -i "$ESP_SPEC" ::/ 2>"$TMP/mdir.err" | head -1); then
    die "ESP 无法用 mtools 打开（不是 FAT？）: $(head -2 "$TMP/mdir.err" | tr '\n' ' ')"
fi
ESP_LABEL=$(printf '%s\n' "$MDIR_HEAD" | sed -n 's/^ *Volume in drive *: *is *\([A-Za-z0-9_]*\).*/\1/p')
if [ "$ESP_LABEL" = "$VOLUME_LABEL" ]; then
    ok "ESP 卷标 == $VOLUME_LABEL"
else
    bad "ESP 卷标是 '$ESP_LABEL'，期望 '$VOLUME_LABEL'"
fi

fetch_esp() {
    # $1 = ESP 内路径（::/...），$2 = 本地落点；失败返回非零
    rm -f -- "$2"
    mcopy -n -i "$ESP_SPEC" "$1" "$2" 2>>"$TMP/mcopy.err"
}

# 1) install-yingshi.img（核心：营室 initramfs 是否最新）
if fetch_esp "::/install-yingshi.img" "$TMP/esp-install-yingshi.img"; then
    IMG_INIT_SZ=$(stat -c '%s' -- "$TMP/esp-install-yingshi.img")
    IMG_INIT_SHA=$(sha_of "$TMP/esp-install-yingshi.img")
    if [ "$IMG_INIT_SHA" = "$LOCAL_INIT_SHA" ] && [ "$IMG_INIT_SZ" = "$LOCAL_INIT_SZ" ]; then
        ok "ESP install-yingshi.img == 本地最新营室 initramfs（$LOCAL_INIT_SZ B，sha256 $(short_sha "$IMG_INIT_SHA")）"
    else
        bad "ESP install-yingshi.img 过期/不一致：镜像内 $IMG_INIT_SZ B $(short_sha "$IMG_INIT_SHA") vs 本机 $LOCAL_INIT_SZ B $(short_sha "$LOCAL_INIT_SHA") —— 正式镜像需用当前 install-yingshi.img 经 build-install-usb-image.sh 重建"
    fi
else
    bad "ESP 缺少 install-yingshi.img（读取失败）"
fi

# 2) boot/grub/grub.cfg
if fetch_esp "::/boot/grub/grub.cfg" "$TMP/esp-grub.cfg"; then
    if cmp -s -- "$TMP/esp-grub.cfg" "$GRUB_CFG"; then
        ok "ESP boot/grub/grub.cfg == $(basename -- "$GRUB_CFG")（$(stat -c '%s' -- "$GRUB_CFG") B）"
    else
        bad "ESP boot/grub/grub.cfg 与 $(basename -- "$GRUB_CFG") 不一致：镜像内 $(stat -c '%s' -- "$TMP/esp-grub.cfg") B $(short_sha "$(sha_of "$TMP/esp-grub.cfg")") vs 本机 $(stat -c '%s' -- "$GRUB_CFG") B $(short_sha "$(sha_of "$GRUB_CFG")")"
    fi
else
    bad "ESP 缺少 boot/grub/grub.cfg"
fi

# 3) SY-INSTALL-TAG
printf 'shuyuan-install-usb\nlog_dir=SY-LOGS\n' > "$TMP/expected-tag"
if fetch_esp "::/SY-INSTALL-TAG" "$TMP/esp-SY-INSTALL-TAG"; then
    if cmp -s -- "$TMP/esp-SY-INSTALL-TAG" "$TMP/expected-tag"; then
        ok "ESP SY-INSTALL-TAG == 期望内容（36 B）"
    else
        bad "ESP SY-INSTALL-TAG 内容不符（期望 shuyuan-install-usb\\nlog_dir=SY-LOGS\\n）"
    fi
else
    bad "ESP 缺少 SY-INSTALL-TAG"
fi

# 4) autorun.inf + .VolumeIcon.ico
printf '[autorun]\r\nicon=.VolumeIcon.ico,0\r\nlabel=%s\r\n' "$VOLUME_LABEL" > "$TMP/expected-autorun.inf"
if fetch_esp "::/autorun.inf" "$TMP/esp-autorun.inf"; then
    if cmp -s -- "$TMP/esp-autorun.inf" "$TMP/expected-autorun.inf"; then
        ok "ESP autorun.inf == 期望内容（label=$VOLUME_LABEL）"
    else
        bad "ESP autorun.inf 与期望内容不一致（label 应为 $VOLUME_LABEL）"
    fi
else
    bad "ESP 缺少 autorun.inf"
fi
if fetch_esp "::/.VolumeIcon.ico" "$TMP/esp-VolumeIcon.ico"; then
    LOCAL_ICON_SHA=$(sha_of "$VOLUME_ICON")
    IMG_ICON_SHA=$(sha_of "$TMP/esp-VolumeIcon.ico")
    if [ "$IMG_ICON_SHA" = "$LOCAL_ICON_SHA" ]; then
        ok "ESP .VolumeIcon.ico == common/shuyuan-volume-icon.ico（$(short_sha "$IMG_ICON_SHA")）"
    else
        bad "ESP .VolumeIcon.ico 与 common/shuyuan-volume-icon.ico 不一致：$(short_sha "$IMG_ICON_SHA") vs $(short_sha "$LOCAL_ICON_SHA")"
    fi
else
    bad "ESP 缺少 .VolumeIcon.ico"
fi

# 5) vmlinux.efi（安装器内核，自 efi.img 模板）
if fetch_esp "::/vmlinux.efi" "$TMP/esp-vmlinux.efi"; then
    IMG_VML_SHA=$(sha_of "$TMP/esp-vmlinux.efi")
    LOCAL_VML_SHA=$(sha_of "$RELEASE_DIR/vmlinux.efi")
    if [ "$IMG_VML_SHA" = "$LOCAL_VML_SHA" ]; then
        ok "ESP vmlinux.efi == release 源 vmlinux.efi（$(short_sha "$IMG_VML_SHA")）"
    else
        bad "ESP vmlinux.efi 与 release 源不一致：$(short_sha "$IMG_VML_SHA") vs $(short_sha "$LOCAL_VML_SHA")"
    fi
else
    bad "ESP 缺少 vmlinux.efi"
fi

# 6) ESP 根目录不应再有 ramdisk.img（构建时会删掉它，防止误走系统正常启动的 initramfs）
if mdir -i "$ESP_SPEC" ::/ramdisk.img >/dev/null 2>&1; then
    bad "ESP 根目录仍带 ramdisk.img（安装器 ESP 不应包含它）"
else
    ok "ESP 根目录无 ramdisk.img"
fi

# 7) ESP 模板基线（D1111）：ESP 以 release 源 efi.img 为模板构建（build-install-usb-image.sh 第 [2/5] 步），
#    只显式改动 6 个路径：删 ramdisk.img；覆盖 install-yingshi.img、boot/grub/grub.cfg；新增 SY-INSTALL-TAG、
#    .VolumeIcon.ico、autorun.inf（卷标另设）。上面 1)–6) 只覆盖了被点名的那几个文件；模板里其余
#    「引导程序 / grub 模块 / 字体 / 主题…」若镜像内仍是旧版而 release 源 efi.img 已更新，旧版校验器不报错。
#    这里把 efi.img 与 ESP 两棵树整树解到 $TMP，逐路径对：缺失、多余、类型、字节（模板文件除被覆盖的
#    grub.cfg 与删掉的 ramdisk.img 外，SHA-256 必须与 efi.img 一致）。
mkdir -p -- "$TMP/efi-tree" "$TMP/esp-tree"
if ! mcopy -s -n -i "$RELEASE_DIR/efi.img" ::/ "$TMP/efi-tree/" 2>"$TMP/efi-tree.err"; then
    die "无法解出 release 源 efi.img 模板树（本地输入损坏）: $(head -2 "$TMP/efi-tree.err" | tr '\n' ' ')"
fi
ESP_TREE_OK=1
if ! mcopy -s -n -i "$ESP_SPEC" ::/ "$TMP/esp-tree/" 2>"$TMP/esp-tree.err"; then
    ESP_TREE_OK=0
    bad "ESP 无法整树解出（mtools mcopy -s 失败）：$(head -2 "$TMP/esp-tree.err" | tr '\n' ' ')"
fi
if [ "$ESP_TREE_OK" = 1 ]; then
    TREE_REPORT="$TMP/esp-template.report"
    python3 - "$TMP/efi-tree" "$TMP/esp-tree" "$TREE_REPORT" <<'PY' || die "ESP 模板树对比脚本失败"
import hashlib, os, sys
tpl, img, out = sys.argv[1], sys.argv[2], sys.argv[3]
OVERRIDE = {"boot/grub/grub.cfg", "install-yingshi.img", ".VolumeIcon.ico", "SY-INSTALL-TAG", "autorun.inf"}
FORBIDDEN = {"ramdisk.img"}


def walk(root):
    files, dirs = {}, set()
    for dp, _dn, fn in os.walk(root):
        rel = os.path.relpath(dp, root)
        if rel != ".":
            dirs.add(rel.replace(os.sep, "/"))
        for f in fn:
            full = os.path.join(dp, f)
            files[os.path.relpath(full, root).replace(os.sep, "/")] = full
    return files, dirs


def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


tf, td = walk(tpl)
imf, imd = walk(img)
tpaths = set(tf) | td
ipaths = set(imf) | imd
lines = []
missing = sorted(p for p in tpaths if p not in ipaths and p not in FORBIDDEN)
for p in missing:
    lines.append("MISSING\t%s\t%s" % (p, "dir" if p in td else "file"))
extra = sorted(p for p in ipaths if p not in tpaths and p not in OVERRIDE)
for p in extra:
    lines.append("EXTRA\t%s\t%s" % (p, "dir" if p in imd else "file"))
for p in sorted((tpaths & ipaths) - FORBIDDEN):
    if (p in tf) != (p in imf):
        lines.append("TYPE\t%s\ttpl=%s,img=%s" % (p, "dir" if p in td else "file", "dir" if p in imd else "file"))
compared = sorted((set(tf) & set(imf)) - FORBIDDEN - OVERRIDE)
diffs = 0
for p in compared:
    a = sha(tf[p])
    b = sha(imf[p])
    if a != b:
        diffs += 1
        lines.append("DIFF\t%s\t%d\t%s\t%d\t%s" % (p, os.path.getsize(imf[p]), b, os.path.getsize(tf[p]), a))
lines.append("SUMMARY\t%d\t%d\t%d\t%d\t%d\t%d" % (len(tf), len(td), len(compared), len(missing), len(extra), diffs))
with open(out, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")
PY
    TPL_FILES_N=0
    TPL_DIRS_N=0
    TPL_COMPARED_N=0
    TPL_MISSING_N=0
    TPL_EXTRA_N=0
    TPL_TYPE_N=0
    TPL_DIFF_N=0
    while IFS=$'\t' read -r kind a b c d e; do
        case "$kind" in
            MISSING)
                TPL_MISSING_N=$((TPL_MISSING_N + 1))
                bad "ESP 缺少 release 源 efi.img 模板中的路径（$b）：$a"
                ;;
            EXTRA)
                TPL_EXTRA_N=$((TPL_EXTRA_N + 1))
                bad "ESP 含 release 源 efi.img 模板与构建新增路径之外的多余条目（$b）：$a"
                ;;
            TYPE)
                TPL_TYPE_N=$((TPL_TYPE_N + 1))
                bad "ESP 条目类型与 release 源 efi.img 模板不一致：$a（$b）"
                ;;
            DIFF)
                TPL_DIFF_N=$((TPL_DIFF_N + 1))
                bad "ESP $a 与 release 源 efi.img 模板不一致：镜像内 $b B $(short_sha "$c") vs 模板 $d B $(short_sha "$e") —— ESP 模板已过期，需重建正式镜像"
                ;;
            SUMMARY)
                TPL_FILES_N=$a
                TPL_DIRS_N=$b
                TPL_COMPARED_N=$c
                ;;
        esac
    done < "$TREE_REPORT"
    if [ "$TPL_MISSING_N" -eq 0 ] && [ "$TPL_TYPE_N" -eq 0 ]; then
        ok "ESP 模板路径齐备：release 源 efi.img 的 $TPL_FILES_N 个文件 / $TPL_DIRS_N 个目录除 ramdisk.img 外全部在 ESP（类型一致）"
    fi
    if [ "$TPL_EXTRA_N" -eq 0 ]; then
        ok "ESP 无模板与构建新增路径之外的多余条目（允许新增：install-yingshi.img / SY-INSTALL-TAG / .VolumeIcon.ico / autorun.inf）"
    fi
    if [ "$TPL_DIFF_N" -eq 0 ]; then
        ok "ESP 模板文件逐字节 == release 源 efi.img（$TPL_COMPARED_N 个文件，豁免被覆盖的 boot/grub/grub.cfg 与已删的 ramdisk.img）"
    fi
fi

# ---- ESP FAT32 结构基线（D1114）----
# 上面 1)–7) 都经 mtools 读 ESP，而 mtools 只看主引导扇区的 BPB 与 FAT1：双 FAT 不同步（只写 FAT1）、
# 备份引导扇区（LBA 6）被破坏、FSInfo 的 freeCount/nextFree 撒谎、FAT 里多出无目录项引用的孤儿簇、
# 交叉链/成环、簇链长度与文件大小不符、BPB 字段被改（如 BPB_HiddSec）—— 这些都不影响 mtools 读出
# 同样的文件，旧版全绿。这里按 efi.img 模板的 FAT32 几何直读 p1 的 64 MiB 文件系统区（只读），逐项核对。
FATBASE_REPORT="$TMP/esp-fat-baseline.report"
python3 - "$IMAGE" "$P1_OFF" "$RELEASE_DIR/efi.img" "$VOLUME_LABEL" "$FATBASE_REPORT" <<'PY' || die "ESP FAT32 结构基线核对脚本失败"
import struct
import sys

img, p1_off, tpl, label, out = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
S = 512
u16 = lambda b, o: struct.unpack_from("<H", b, o)[0]
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]

tbs = open(tpl, "rb").read(S)
if len(tbs) != S:
    sys.exit("cannot read template efi.img boot sector")
bps = u16(tbs, 11); spc = tbs[13]; rsvd = u16(tbs, 14); nfats = tbs[16]
tot = u32(tbs, 32); fatsz = u32(tbs, 36); rootclus = u32(tbs, 44)
fsinfo = u16(tbs, 48); bkboot = u16(tbs, 50)
fs_bytes = tot * bps
with open(img, "rb") as f:
    f.seek(p1_off)
    fs = f.read(fs_bytes)
if len(fs) != fs_bytes:
    sys.exit("short read of ESP FAT region")
bs = fs[0:S]
cluster_bytes = bps * spc

F = {"BPB": [], "BK": [], "FAT": [], "CHAIN": [], "FSI": []}
OKM = {}

FIELDS = [(0, 3, "BS_jmpBoot"), (3, 11, "BS_OEMName"), (11, 13, "BPB_BytsPerSec"), (13, 14, "BPB_SecPerClus"),
          (14, 16, "BPB_RsvdSecCnt"), (16, 17, "BPB_NumFATs"), (17, 19, "BPB_RootEntCnt"), (19, 21, "BPB_TotSec16"),
          (21, 22, "BPB_Media"), (22, 24, "BPB_FATSz16"), (24, 26, "BPB_SecPerTrk"), (26, 28, "BPB_NumHeads"),
          (28, 32, "BPB_HiddSec"), (32, 36, "BPB_TotSec32"), (36, 40, "BPB_FATSz32"), (40, 42, "BPB_ExtFlags"),
          (42, 44, "BPB_FSVer"), (44, 48, "BPB_RootClus"), (48, 50, "BPB_FSInfo"), (50, 52, "BPB_BkBootSec"),
          (52, 64, "BPB_Reserved"), (64, 65, "BS_DrvNum"), (65, 66, "BS_Reserved1"), (66, 67, "BS_BootSig"),
          (67, 71, "BS_VolID"), (71, 82, "BS_VolLab"), (82, 90, "BS_FilSysType"), (90, 510, "BS_BootCode"),
          (510, 512, "BS_Sign")]


def runs(idxs):
    outr = []
    for i in idxs:
        if outr and i == outr[-1][1] + 1:
            outr[-1][1] = i
        else:
            outr.append([i, i])
    return outr


# ---- BPB == efi.img 模板（仅卷标域 71..81 == VOLUME_LABEL 空格补齐 11 B）----
lab = label.encode("ascii").ljust(11, b" ")
if len(lab) != 11:
    sys.exit("volume label too long")
if bs[71:82] != lab:
    F["BPB"].append("ESP 引导扇区卷标域（BS_VolLab，偏移 71..81）是 %r，期望 %r" % (bytes(bs[71:82]), bytes(lab)))
exp = bytearray(tbs)
exp[71:82] = lab
diffs = [i for i in range(S) if bs[i] != exp[i]]
rr = runs(diffs)
for a, b in rr[:6]:
    fl = [f for f in FIELDS if f[0] <= b and f[1] > a]
    a2 = min(f[0] for f in fl)
    b2 = max(f[1] for f in fl)
    names = "/".join(f[2] for f in fl)
    F["BPB"].append("ESP 引导扇区与 efi.img 模板不一致（卷标域 71..81 之外）：%s（偏移 %d..%d）实际 %s 期望 %s"
                    % (names, a2, b2 - 1, bytes(bs[a2:b2]).hex(), bytes(exp[a2:b2]).hex()))
if len(rr) > 6:
    F["BPB"].append("ESP 引导扇区与 efi.img 模板还有 %d 处字段不一致（未逐条列出）" % (len(rr) - 6))
if not F["BPB"]:
    OKM["BPB"] = ("ESP FAT32 引导扇区（BPB）== efi.img 模板（仅卷标域 71..81 置为 %r）：OEM %r、bps %d、spc %d、rsvd %d、"
                  "nfats %d、fatsz32 %d、tot32 %d（%d MiB）、rootClus %d、FSInfo %d、BkBootSec %d、volID 0x%08X、55AA"
                  % (lab.decode("ascii"), bytes(bs[3:11]).decode("latin-1"), u16(bs, 11), bs[13], u16(bs, 14), bs[16],
                     u32(bs, 36), u32(bs, 32), u32(bs, 32) * u16(bs, 11) // 1048576, u32(bs, 44), u16(bs, 48),
                     u16(bs, 50), u32(bs, 67)))

# ---- 备份引导扇区（LBA bkboot）== 引导扇区 ----
if not (1 <= bkboot < rsvd):
    F["BK"].append("ESP 备份引导扇区号 BkBootSec=%d 不合法（应位于 1..%d）" % (bkboot, rsvd - 1))
else:
    bk = fs[bkboot * S:(bkboot + 1) * S]
    if bk != bs:
        db = [i for i in range(S) if bk[i] != bs[i]]
        i0 = db[0]
        F["BK"].append("ESP 备份引导扇区（LBA %d）与引导扇区不一致：512 B 中 %d 字节不同，首个差异在偏移 %d（0x%03X）实际 0x%02X 期望 0x%02X"
                       % (bkboot, len(db), i0, i0, bk[i0], bs[i0]))
    else:
        OKM["BK"] = "ESP 备份引导扇区（LBA %d）== 引导扇区（512 B 逐字节一致）" % bkboot

# ---- FAT1 == FAT2、表尾零、表头项 ----
fat1_off = rsvd * bps
fat2_off = (rsvd + fatsz) * bps
fat_len = fatsz * bps
fat1 = fs[fat1_off:fat1_off + fat_len]
data_off = (rsvd + nfats * fatsz) * bps
ncl = (tot - rsvd - nfats * fatsz) // spc
tail0 = (ncl + 2) * 4
if nfats != 2:
    F["FAT"].append("ESP BPB_NumFATs=%d，期望 2（无法做 FAT1 == FAT2 镜像比对）" % nfats)
else:
    fat2 = fs[fat2_off:fat2_off + fat_len]
    if fat1 != fat2:
        db = [i for i in range(fat_len) if fat1[i] != fat2[i]]
        i0 = db[0]
        e0 = i0 // 4
        F["FAT"].append("ESP FAT2 与 FAT1 不一致：%d 字节不同，首个在 FAT 偏移 %d（簇 %d 表项：FAT1 0x%08X vs FAT2 0x%08X）—— 双 FAT 应镜像同步（掉电/工具只写 FAT1 会留此损坏）"
                        % (len(db), i0, e0, u32(fat1, e0 * 4), u32(fat2, e0 * 4)))
    tailnz = [i for i in range(tail0, fat_len) if fat1[i]]
    if tailnz:
        F["FAT"].append("ESP FAT 表尾（簇号 ≥ %d，FAT 偏移 %d..%d 共 %d B）有 %d 字节非零（首个偏移 %d）"
                        % (ncl + 2, tail0, fat_len - 1, fat_len - tail0, len(tailnz), tailnz[0]))
    if u32(fat1, 0) != 0xFFFFFFF8 or u32(fat1, 4) != 0x0FFFFFFF:
        F["FAT"].append("ESP FAT 前两项异常：FAT[0]=0x%08X（期望 0xFFFFFFF8）、FAT[1]=0x%08X（期望 0x0FFFFFFF）"
                        % (u32(fat1, 0), u32(fat1, 4)))
    if not F["FAT"]:
        OKM["FAT"] = ("ESP FAT1 == FAT2（各 %d 扇区 / %d B 逐字节一致）、FAT 表尾（簇号 ≥%d 的 %d B）全零、FAT[0]=0xFFFFFFF8、FAT[1]=0x0FFFFFFF"
                      % (fatsz, fat_len, ncl + 2, fat_len - tail0))


# ---- 全树簇链：环/越界/空闲簇/坏簇/链长/交叉链/孤儿簇 ----
def fe(c):
    return u32(fat1, c * 4)


def chain(start):
    seq = []
    seen = set()
    c = start
    while True:
        if c in seen:
            return seq, "loop", c
        if c < 2 or c > ncl + 1:
            return seq, "range", c
        v = fe(c) & 0x0FFFFFFF
        if v == 0:
            return seq, "free", c
        seq.append(c)
        seen.add(c)
        if v == 0x0FFFFFF7:
            return seq, "bad", c
        if v >= 0x0FFFFFF8:
            return seq, "eoc", c
        c = v


def cmsg(what, st, at):
    if st == "loop":
        return "ESP FAT 簇链异常：%s 的簇链在簇 %d 处成环（簇 %d 重复出现）" % (what, at, at)
    if st == "range":
        return "ESP FAT 簇链异常：%s 的簇链指向越界簇 %d（合法簇号 2..%d）" % (what, at, ncl + 1)
    if st == "free":
        return "ESP FAT 簇链异常：%s 的簇链在簇 %d 处指向空闲簇（FAT 表项为 0）" % (what, at)
    return "ESP FAT 簇链异常：%s 的簇链在簇 %d 处遇到坏簇标记 0x0FFFFFF7" % (what, at)


def sname(e):
    n = e[0:8].decode("latin-1").rstrip()
    x = e[8:11].decode("latin-1").rstrip()
    return n + ("." + x if x else "")


issues = []
owner = {}
dir_seen = {}
cnt = {"f": 0, "d": 0}


def add(m):
    if len(issues) < 12:
        issues.append(m)


def walk(start, path):
    if start in dir_seen:
        add("ESP FAT 目录簇 %d 被两个路径引用（%s 与 %s）—— 交叉链" % (start, dir_seen[start], path))
        return
    dir_seen[start] = path
    seq, st, at = chain(start)
    if st != "eoc":
        add(cmsg("目录 " + path, st, at))
    data = bytearray()
    for x in seq:
        o = data_off + (x - 2) * cluster_bytes
        data += fs[o:o + cluster_bytes]
        if x in owner:
            add("ESP FAT 簇 %d 同时被 %s 与目录 %s 引用 —— 交叉链" % (x, owner[x], path))
        else:
            owner[x] = "目录 " + path
    for i in range(0, len(data) - 31, 32):
        e = data[i:i + 32]
        if e[0] == 0x00:
            break
        if e[0] == 0xE5:
            continue
        attr = e[11]
        if attr == 0x0F:
            continue
        if (attr & 0x08) and not (attr & 0x10):
            continue
        nm = sname(e)
        if nm in (".", ".."):
            continue
        cl = ((u32(e, 20) & 0xFFFF) << 16) | u16(e, 26)
        sz = u32(e, 28)
        full = path.rstrip("/") + "/" + nm
        if attr & 0x10:
            cnt["d"] += 1
            if cl == 0:
                continue
            if cl < 2 or cl > ncl + 1:
                add("ESP FAT 目录 %s 的起始簇 %d 越界（合法 2..%d）" % (full, cl, ncl + 1))
                continue
            walk(cl, full)
        else:
            cnt["f"] += 1
            if cl == 0 and sz == 0:
                continue
            if cl < 2 or cl > ncl + 1:
                add("ESP FAT 文件 %s 的起始簇 %d 越界（合法 2..%d）" % (full, cl, ncl + 1))
                continue
            cseq, cst, cat = chain(cl)
            if cst != "eoc":
                add(cmsg("文件 " + full, cst, cat))
            need = (sz + cluster_bytes - 1) // cluster_bytes if sz else 0
            if cst == "eoc" and len(cseq) != need:
                add("ESP FAT 簇链长度与目录项大小不符：文件 %s 大小 %d B（需 %d 簇），实际链长 %d 簇"
                    % (full, sz, need, len(cseq)))
            for x in cseq:
                if x in owner:
                    add("ESP FAT 簇 %d 同时被 %s 与文件 %s 引用 —— 交叉链" % (x, owner[x], full))
                else:
                    owner[x] = "文件 " + full


if not (2 <= rootclus <= ncl + 1):
    add("ESP FAT 根目录簇号 %d 越界（合法 2..%d）" % (rootclus, ncl + 1))
else:
    walk(rootclus, "/")
alloc = [c for c in range(2, ncl + 2) if fe(c) != 0]
orph = [c for c in alloc if c not in owner]
if orph:
    show = ", ".join(str(x) for x in orph[:8]) + (" …" if len(orph) > 8 else "")
    add("ESP FAT 有 %d 个已分配但无任何目录项引用的孤儿簇（簇号 %s）—— 已分配簇 %d ≠ 被引用簇 %d"
        % (len(orph), show, len(alloc), len(owner)))
F["CHAIN"] = issues
if not issues:
    OKM["CHAIN"] = ("ESP FAT 簇链自洽：全树 %d 个文件 / %d 个目录（根簇 %d，目录链与文件链全部以 EOC 收尾）、"
                    "已分配簇 %d == 被引用簇 %d（无孤儿簇）、无交叉链、无环、全部文件簇链长度 == ceil(size/%d B 簇)"
                    % (cnt["f"], cnt["d"], rootclus, len(alloc), len(owner), cluster_bytes))

# ---- FSInfo：签名、保留字节、freeCount == FAT 实算空闲簇、nextFree 范围 ----
fsi = fs[fsinfo * S:(fsinfo + 1) * S]
lead, struc, trail = u32(fsi, 0), u32(fsi, 484), u32(fsi, 508)
if (lead, struc, trail) != (0x41615252, 0x61417272, 0xAA550000):
    F["FSI"].append("ESP FSInfo（扇区 %d）签名不符：lead 0x%08X / struc 0x%08X / trail 0x%08X（期望 0x41615252 / 0x61417272 / 0xAA550000）"
                    % (fsinfo, lead, struc, trail))
rsv_nz = sum(1 for i in range(4, 484) if fsi[i]) + sum(1 for i in range(496, 508) if fsi[i])
if rsv_nz:
    F["FSI"].append("ESP FSInfo 保留字节非零（%d 字节，应为 0）" % rsv_nz)
free_c, next_c = u32(fsi, 488), u32(fsi, 492)
comp_free = ncl - len(alloc)
if free_c != comp_free:
    F["FSI"].append("ESP FSInfo freeCount %d ≠ FAT 实算空闲簇 %d（已分配 %d / 共 %d 簇）—— 剩余空间计数与 FAT 不一致，Windows chkdsk 会判卷脏"
                    % (free_c, comp_free, len(alloc), ncl))
if not (next_c == 0xFFFFFFFF or 2 <= next_c <= ncl + 1):
    F["FSI"].append("ESP FSInfo nextFree %d 越界（合法 2..%d 或 0xFFFFFFFF）" % (next_c, ncl + 1))
if not F["FSI"]:
    OKM["FSI"] = ("ESP FSInfo（扇区 %d）自洽：签名 41615252 / 61417272 / AA550000、保留字节全零、freeCount %d == FAT 实算空闲簇（共 %d 簇，已分配 %d）、nextFree %d 在 2..%d"
                  % (fsinfo, free_c, ncl, len(alloc), next_c, ncl + 1))

lines = []
nfail = 0
for k in ("BPB", "BK", "FAT", "CHAIN", "FSI"):
    for m in F[k]:
        lines.append("FAIL\t" + m)
        nfail += 1
    if k in OKM:
        lines.append("OK\t" + OKM[k])
lines.append("SUMMARY\t%d\t%d" % (nfail, len(OKM)))
with open(out, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")
PY
while IFS=$'\t' read -r kind msg; do
    case "$kind" in
        FAIL) bad "$msg" ;;
        OK) ok "$msg" ;;
    esac
done < "$FATBASE_REPORT"

# ---- p2（ext4 载荷）内容新鲜度 ----
python3 - "$IMAGE" "$TMP/p2.ext4" "$P2_OFF" "$P2_BYTES" <<'PY' || die "无法抽出 p2 载荷分区到临时文件"
import sys
src, dst, off, n = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(src, "rb") as f, open(dst, "wb") as o:
    f.seek(off)
    left = n
    while left > 0:
        b = f.read(min(16 << 20, left))
        if not b:
            sys.exit("short read while extracting p2 payload")
        o.write(b)
        left -= len(b)
PY
P2_SHA=$(sha_of "$TMP/p2.ext4")
ok "p2 payload 抽出（$P2_BYTES B，sha256 $(short_sha "$P2_SHA")）"

P2INFO=$(dumpe2fs -h "$TMP/p2.ext4" 2>/dev/null || true)
P2_LABEL=$(printf '%s\n' "$P2INFO" | sed -n 's/^Filesystem volume name: *//p' | head -1)
P2_UUID=$(printf '%s\n' "$P2INFO" | sed -n 's/^Filesystem UUID: *//p' | head -1)
if [ "$P2_LABEL" = "SHUYUAN_PAYLOAD" ]; then
    ok "p2 卷标 == SHUYUAN_PAYLOAD"
else
    bad "p2 卷标是 '$P2_LABEL'，期望 'SHUYUAN_PAYLOAD'"
fi
PINNED_UUID="c4a1b7e2-9d3f-4e58-8a6c-2f0d5b7e9a31"
if [ "$P2_UUID" = "$PINNED_UUID" ]; then
    ok "p2 UUID == $PINNED_UUID（SOURCE_DATE_EPOCH 可复现构建）"
else
    bad "p2 UUID 是 '$P2_UUID'，期望固定值 $PINNED_UUID（正式镜像应按 SOURCE_DATE_EPOCH 可复现构建）"
fi

debugfs -R "cat /SHA256SUMS" "$TMP/p2.ext4" > "$TMP/p2-SHA256SUMS" 2>/dev/null || true
SUMS_LINES=$(grep -c . "$TMP/p2-SHA256SUMS" || true)
if [ "$SUMS_LINES" = 6 ]; then
    ok "p2 /SHA256SUMS 共 6 行"
else
    bad "p2 /SHA256SUMS 行数为 $SUMS_LINES，期望 6"
fi
declare -A EXP_SHA_BY_IMAGE=()
declare -A EXP_SZ_BY_IMAGE=()
for n in $RELEASE_IMAGES; do
    EXP_SHA_BY_IMAGE[$n]=$(sha_of "$RELEASE_DIR/$n")
    EXP_SZ_BY_IMAGE[$n]=$(stat -c '%s' -- "$RELEASE_DIR/$n")
done

# 6a) 清单「声明」：/SHA256SUMS 必须逐行记录 release 源哈希
for n in $RELEASE_IMAGES; do
    EXP_SHA=${EXP_SHA_BY_IMAGE[$n]}
    if grep -qxF "$EXP_SHA  images/$n" "$TMP/p2-SHA256SUMS"; then
        ok "p2 /SHA256SUMS 记录 images/$n == release 源（$(short_sha "$EXP_SHA")）"
    else
        bad "p2 /SHA256SUMS 与 release 源不一致（期望 $EXP_SHA  images/$n）—— 载荷清单已过期"
    fi
done

# 6b) 清单「事实」（D1110）：从 p2 ext4 里把 /images/* 的实际字节抽出来复算 SHA-256；
#     大小另经 debugfs stat 报出（仅在 FAIL 行里用来定位；SHA-256 一致即字节一致）。
#     旧版只查 6a 的清单行：清单写着 release 源新哈希、而 /images/* 还是旧文件（或损坏）时会误放行。
EMPTY_SHA="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
for n in $RELEASE_IMAGES; do
    EXP_SHA=${EXP_SHA_BY_IMAGE[$n]}
    EXP_SZ=${EXP_SZ_BY_IMAGE[$n]}
    ACT_SHA=$(debugfs -R "cat /images/$n" "$TMP/p2.ext4" 2>/dev/null | sha256sum | awk '{print $1}' || true)
    ACT_SZ=$(debugfs -R "stat /images/$n" "$TMP/p2.ext4" 2>/dev/null | sed -n 's/.*Size: *\([0-9][0-9]*\).*/\1/p' | head -1 || true)
    case "$ACT_SZ" in ''|*[!0-9]*) ACT_SZ=-1 ;; esac
    if [ -z "$ACT_SHA" ] || [ "$ACT_SHA" = "$EMPTY_SHA" ]; then
        bad "p2 /images/$n 实际字节为空/读不出（期望 $EXP_SZ B $(short_sha "$EXP_SHA")）"
    elif [ "$ACT_SHA" = "$EXP_SHA" ]; then
        ok "p2 /images/$n 实际字节 == release 源（$EXP_SZ B，sha256 $(short_sha "$ACT_SHA")）"
    else
        bad "p2 /images/$n 实际字节与 release 源不一致：镜像内 $ACT_SZ B $(short_sha "$ACT_SHA") vs 本机 $EXP_SZ B $(short_sha "$EXP_SHA") —— 载荷文件过期/损坏，需重建正式镜像"
    fi
done

# 6c) 载体目录树基线（D1112）：p2 由 build-install-usb-image.sh 第 [1/5] 步只产出 /images/ 6 个镜像、
#     /policy/partition.json、/SHA256SUMS（外加 mke2fs 自动建的 /lost+found 目录）；上面 6a/6b 与
#     partition.json 的核对只按点名路径读内容，p2 里若多出旧构建残留/备份/额外目录（如
#     /images/efi.img.old、/backup/），旧版不报错。这里用 debugfs ls -p 递归枚举 p2 全树，与构建产物
#     白名单逐路径核对：缺失、多余、类型（file/dir/symlink）。
P2TREE_REPORT="$TMP/p2-tree.report"
python3 - "$TMP/p2.ext4" "$P2TREE_REPORT" <<'PY' || die "p2 目录树枚举脚本失败"
import subprocess, sys
img, out = sys.argv[1], sys.argv[2]
REQUIRED = {
    "images": "dir",
    "policy": "dir",
    "SHA256SUMS": "file",
    "policy/partition.json": "file",
    "images/efi.img": "file",
    "images/system.img": "file",
    "images/vendor.img": "file",
    "images/eng_system.img": "file",
    "images/vmlinux.efi": "file",
    "images/ramdisk.img": "file",
}
OPTIONAL_DIRS = {"lost+found"}


def ftype(mode):
    m = mode & 0o170000
    if m == 0o040000:
        return "dir"
    if m == 0o100000:
        return "file"
    if m == 0o120000:
        return "symlink"
    return "other(0%o)" % m


def dbg_ls(path):
    r = subprocess.run(["debugfs", "-R", "ls -p " + path, img], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("debugfs ls -p %s 失败: %s" % (path, r.stderr.strip()[:200]))
    entries = []
    for line in r.stdout.splitlines():
        if not line.startswith("/"):
            continue
        parts = line.split("/")
        if len(parts) < 8:
            sys.exit("debugfs ls -p 输出格式异常: %r" % line)
        ino = int(parts[1])
        name = parts[5]
        # 空目录槽（inode 0 / 空名）：debugfs ls -p 会把目录预分配块里未使用的槽位也打印成
        # “/0/000000/0/0//0/”（/lost+found 的 16 KiB 预分配块里就有 3 条），不是真实条目，跳过。
        if ino == 0 or name == "":
            continue
        entries.append((ino, int(parts[2], 8), name))
    return entries


found = {}
seen_dirs = set()
stack = [""]
while stack:
    cur = stack.pop()
    path = "/" + cur if cur else "/"
    for ino, mode, name in dbg_ls(path):
        if name in (".", ".."):
            continue
        rel = (cur + "/" + name) if cur else name
        t = ftype(mode)
        found[rel] = t
        if t == "dir" and ino not in seen_dirs:
            seen_dirs.add(ino)
            stack.append(rel)

lines = []
missing = sorted(p for p in REQUIRED if p not in found)
for p in missing:
    lines.append("MISSING\t%s\t%s" % (p, REQUIRED[p]))
extra = sorted(p for p in found if p not in REQUIRED and p not in OPTIONAL_DIRS)
for p in extra:
    lines.append("EXTRA\t%s\t%s" % (p, found[p]))
ntype = 0
for p in sorted(p for p in REQUIRED if p in found):
    if found[p] != REQUIRED[p]:
        ntype += 1
        lines.append("TYPE\t%s\t%s\t%s" % (p, REQUIRED[p], found[p]))
for p in sorted(p for p in OPTIONAL_DIRS if p in found):
    if found[p] != "dir":
        ntype += 1
        lines.append("TYPE\t%s\tdir\t%s" % (p, found[p]))
ndirs = sum(1 for v in found.values() if v == "dir")
nfiles = sum(1 for v in found.values() if v == "file")
lf = 1 if "lost+found" in found else 0
lines.append("SUMMARY\t%d\t%d\t%d\t%d\t%d\t%d\t%d" % (len(found), ndirs, nfiles, len(missing), len(extra), ntype, lf))
with open(out, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")
PY
P2_MISSING_N=0
P2_EXTRA_N=0
P2_TYPE_N=0
P2_FOUND_N=0
P2_DIRS_N=0
P2_FILES_N=0
P2_LF=0
while IFS=$'\t' read -r kind a b c d e f g; do
    case "$kind" in
        MISSING)
            P2_MISSING_N=$((P2_MISSING_N + 1))
            bad "p2 缺少构建应当产出的路径（期望 $b）：/$a —— 载荷目录树不完整，需重建正式镜像"
            ;;
        EXTRA)
            P2_EXTRA_N=$((P2_EXTRA_N + 1))
            bad "p2 含构建产物与 /lost+found 之外的多余条目（$b）：/$a —— 载荷目录树已过期，需重建正式镜像"
            ;;
        TYPE)
            P2_TYPE_N=$((P2_TYPE_N + 1))
            bad "p2 条目类型与构建产物不符：/$a（期望 $b，实际 $c）"
            ;;
        SUMMARY)
            P2_FOUND_N=$a
            P2_DIRS_N=$b
            P2_FILES_N=$c
            P2_LF=$g
            ;;
    esac
done < "$P2TREE_REPORT"
if [ "$P2_MISSING_N" -eq 0 ] && [ "$P2_TYPE_N" -eq 0 ]; then
    ok "p2 载荷目录树齐备：/images（6 个镜像）+ /policy/partition.json + /SHA256SUMS 共 8 个文件 / 2 个目录全部在位（类型一致）"
fi
if [ "$P2_EXTRA_N" -eq 0 ]; then
    if [ "$P2_LF" = 1 ]; then
        ok "p2 无构建产物与 /lost+found 之外的多余条目（全树 $P2_FOUND_N 项 = $P2_DIRS_N 目录 + $P2_FILES_N 文件；/lost+found 存在，mke2fs 自动创建，允许）"
    else
        ok "p2 无构建产物与 /lost+found 之外的多余条目（全树 $P2_FOUND_N 项 = $P2_DIRS_N 目录 + $P2_FILES_N 文件；无 /lost+found，允许）"
    fi
fi

debugfs -R "cat /policy/partition.json" "$TMP/p2.ext4" > "$TMP/p2-partition.json" 2>/dev/null || true
if cmp -s -- "$TMP/p2-partition.json" "$RELEASE_DIR/flash_tool/partition_config.json"; then
    ok "p2 /policy/partition.json == release flash_tool/partition_config.json"
else
    bad "p2 /policy/partition.json 与 release flash_tool/partition_config.json 不一致"
fi

if [ "$FSCK" = 1 ]; then
    if FSCK_OUT=$(e2fsck -fn "$TMP/p2.ext4" 2>&1); then
        ok "p2 e2fsck -fn 干净"
    else
        bad "p2 e2fsck -fn 未通过：$(printf '%s\n' "$FSCK_OUT" | tail -2 | tr '\n' ' ')"
    fi
fi

printf '== check-install-usb-image: %d OK, %d FAIL ==\n' "$OK_N" "$FAIL_N"
[ "$FAIL_N" -eq 0 ]