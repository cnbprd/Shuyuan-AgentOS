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
# D1115 起再核对 p2 的「ext4 结构基线」：上面 p2 只经 dumpe2fs -h（读主超级块）+ debugfs（按常规
# 读路径跟随 extent）取内容，默认不跑 e2fsck——超级块校验和/定型字段被改、备份超级块或备份 GDT 损坏、
# 组描述符校验和/空闲计数与位图不符、块位图有孤儿块或漏标被引用块（分配器会二次分配）、inode 位图与
# inode 表不一致/孤立 inode/悬空目录项/nlink 不符、inode 或位图校验和错误、extent 越界重叠、resize
# inode 保留 GDT 残缺、journal 超级块脏（s_start≠0）……这些 debugfs 都能读出同样的文件、旧版全绿放行——
# 本版直读 p2.ext4 按 mke2fs 定型几何核对：超级块字段与 crc32c、5 份备份超级块/GDT、18 组组描述符
# 校验和与位图计数、块位图 == 元数据 + resize + inode extent + journal 实际引用块集合（0 孤儿 0 漏标，
# 无交叉引用）、inode 表校验和 + 目录项/nlink + extent 有序性 + inode 7 resize 技巧 + journal 超级块。
# D1116 起再核对「确定性时间戳基线」：正式镜像按 SOURCE_DATE_EPOCH 可复现构建（D1078/D1079），
# build-install-usb-image.sh 的 [2/5] 步 normalize-fat-times.py 把 ESP 每个在用 8.3 目录项（含卷标、"."/".."）
# 的创建/访问/写时间写死为 epoch 的 FAT 编码（2026-12-25T00:00:00Z → date 0x5D99 / time 0x0000 / tenth 0），
# [3/5] 步 E2FSPROGS_FAKE_TIME + normalize-ext4-times.py 把 p2 每个在用 inode（含 7 个保留 inode）的
# i_atime/i_ctime/i_mtime/i_crtime 写死为 epoch 且 *_extra 归零。上面所有检查都不看任何目录项/inode 时间戳——
# 重建时漏设 SOURCE_DATE_EPOCH、构建后被 touch 再重打包（内容与结构全同、仅时间戳漂移）的镜像旧版全绿放行；
# 本版直读 ESP 的 FAT32 区与 p2.ext4 核对：344 个在用 8.3 槽时间戳逐字段 == 定型值；21 个在用 inode 四时间 == epoch 且 extra == 0。
# D1117 起再核对「p2 零残留基线（未分配空间全零）」：正式镜像在 mke2fs 新建的空文件系统上只写 6 个镜像、
# /policy/partition.json、/SHA256SUMS 与 /lost+found，其余空间本应是 0；上面所有检查只读「被引用的块 /
# 在用 inode」，从不看空闲块、journal 正文、inode 表未用槽、文件末块 i_size 之后的尾隙、目录块零 inode 空槽
# 与名字填充——复用旧盘/旧稀疏文件、mke2fs 未清零块尾、或构建后往未分配区塞数据（结构/内容/时间戳全不变）
# 的镜像旧版全绿放行；本版直读 p2.ext4 核对 4 类：470,935 个空闲块（已初始化位图组 111,354 + 11 个
# BLOCK_UNINIT 组 359,581）、journal 块 1..16,383、8171 个未分配 inode 槽 + 17 个 INODE_UNINIT 组 inode 表
# 8,704 块、4 个非整块文件 10,024 B 尾隙 + 7 个目录块 28,291 B 空槽/名字填充 —— 逐字节全零（只读）。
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

# ---- p2 ext4 结构基线（D1115）----
# 上面 p2 只经 dumpe2fs -h（读主超级块）+ debugfs 读内容，默认不跑 e2fsck：ext4 内部结构（超级块定型字段/
# 校验和、备份超级块与备份 GDT、组描述符校验和与计数、块位图 ↔ 实际引用块、inode 位图 ↔ inode 表、
# inode/extent/journal 完整性）被改坏，debugfs/libext2fs 常规读路径照样能读出同样内容，旧版全绿放行。
# 这里直读抽出的 $TMP/p2.ext4 按 mke2fs 定型几何逐项核对（只读），5 类：SB / BK / GD / BITMAP / INODE。
EXT4BASE_REPORT="$TMP/p2-ext4-baseline.report"
python3 - "$TMP/p2.ext4" "$EXT4BASE_REPORT" "$P2_BYTES" "$PINNED_UUID" <<'PY' || die "p2 ext4 结构基线核对脚本失败"
import struct
import sys

img, out, p2_bytes, uuid_str = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]

S = 4096            # 块大小（mke2fs 默认 4 KiB）
BPG = 32768         # 每组块数
IPG = 8192          # 每组 inode 数
ISIZE = 256         # inode 大小
DSIZE = 64          # 组描述符大小（64bit 特性）
BLOCKS = p2_bytes // S
NGROUPS = (BLOCKS + BPG - 1) // BPG
ITBL = IPG * ISIZE // S     # 每组 inode 表块数（512）
RSVD_GDT = 287      # s_reserved_gdt_blocks
FIRST_INO = 11
PIN_EPOCH = 1798156800      # 2026-12-25T00:00:00Z（构建时 SOURCE_DATE_EPOCH / E2FSPROGS_FAKE_TIME）
PIN_UUID = bytes.fromhex(uuid_str.replace("-", ""))
PIN_VOLUME = b"SHUYUAN_PAYLOAD"

u16 = lambda b, o: struct.unpack_from("<H", b, o)[0]
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]
be32 = lambda b, o: struct.unpack_from(">I", b, o)[0]

_TAB = []
for _i in range(256):
    _c = _i
    for _ in range(8):
        _c = (_c >> 1) ^ 0x82F63B78 if (_c & 1) else (_c >> 1)
    _TAB.append(_c)


def crc(data, state=0xFFFFFFFF):
    # crc32c（Castagnoli）续算：state 为上一段结果（首段传 0xFFFFFFFF，即 raw_crc(0xFFFFFFFF, data)）
    tab = _TAB
    for x in data:
        state = tab[(state ^ x) & 0xFF] ^ (state >> 8)
    return state & 0xFFFFFFFF


def popcount(data):
    return bin(int.from_bytes(data, "little")).count("1")


fh = open(img, "rb")


def rd(off, n):
    fh.seek(off)
    return fh.read(n)


def rd_blk(blk):
    if blk < 0 or blk >= BLOCKS:
        return b""
    return rd(blk * S, S)


def is_sparse(g):
    # sparse_super：组 0、1 与 3/5/7 的幂次组写超级块备份
    if g in (0, 1):
        return True
    for base in (3, 5, 7):
        p = base
        while p < g:
            p *= base
        if p == g:
            return True
    return False


SPARSE = [g for g in range(NGROUPS) if is_sparse(g)]
BACKUPS = [g for g in SPARSE if g != 0]

F = {"SB": [], "BK": [], "GD": [], "BITMAP": [], "INODE": []}
OKM = {}


def add(cat, msg):
    if len(F[cat]) < 12:
        F[cat].append(msg)


def finish():
    lines, nfail = [], 0
    for k in ("SB", "BK", "GD", "BITMAP", "INODE"):
        for m in F[k]:
            lines.append("FAIL\t" + m)
            nfail += 1
        if k in OKM:
            lines.append("OK\t" + OKM[k])
    lines.append("SUMMARY\t%d\t%d" % (nfail, len(OKM)))
    with open(out, "w", encoding="utf-8") as fo:
        fo.write("\n".join(lines) + "\n")


SEED = crc(PIN_UUID)
sb = rd(1024, 1024)
if len(sb) < 1024:
    add("SB", "p2 ext4 超级块读不出（p2.ext4 不足 2048 B）")
    finish()
    sys.exit(0)

# ---------------- SB：主超级块定型字段 ----------------
SBF = [
    ("s_inodes_count", 0x0, "<I", NGROUPS * IPG),
    ("s_blocks_count_lo", 0x4, "<I", BLOCKS),
    ("s_blocks_count_hi", 0x150, "<I", 0),
    ("s_r_blocks_count_lo", 0x8, "<I", BLOCKS // 20),
    ("s_r_blocks_count_hi", 0x154, "<I", 0),
    ("s_first_data_block", 0x14, "<I", 0),
    ("s_log_block_size", 0x18, "<I", 2),
    ("s_log_cluster_size", 0x1C, "<I", 2),
    ("s_blocks_per_group", 0x20, "<I", BPG),
    ("s_clusters_per_group", 0x24, "<I", BPG),
    ("s_inodes_per_group", 0x28, "<I", IPG),
    ("s_mtime", 0x2C, "<I", 0),
    ("s_wtime", 0x30, "<I", PIN_EPOCH),
    ("s_mnt_count", 0x34, "<H", 0),
    ("s_max_mnt_count", 0x36, "<H", 0xFFFF),
    ("s_magic", 0x38, "<H", 0xEF53),
    ("s_state", 0x3A, "<H", 1),
    ("s_errors", 0x3C, "<H", 1),
    ("s_minor_rev_level", 0x3E, "<H", 0),
    ("s_lastcheck", 0x40, "<I", PIN_EPOCH),
    ("s_checkinterval", 0x44, "<I", 0),
    ("s_creator_os", 0x48, "<I", 0),
    ("s_rev_level", 0x4C, "<I", 1),
    ("s_def_resuid", 0x50, "<H", 0),
    ("s_def_resgid", 0x52, "<H", 0),
    ("s_first_ino", 0x54, "<I", FIRST_INO),
    ("s_inode_size", 0x58, "<H", ISIZE),
    ("s_block_group_nr", 0x5A, "<H", 0),
    ("s_feature_compat", 0x5C, "<I", 0x3C),
    ("s_feature_incompat", 0x60, "<I", 0x2C2),
    ("s_feature_ro_compat", 0x64, "<I", 0x46B),
    ("s_algorithm_usage_bitmap", 0xC8, "<I", 0),
    ("s_prealloc_blocks", 0xCC, "<B", 0),
    ("s_prealloc_dir_blocks", 0xCD, "<B", 0),
    ("s_reserved_gdt_blocks", 0xCE, "<H", RSVD_GDT),
    ("s_journal_inum", 0xE0, "<I", 8),
    ("s_journal_dev", 0xE4, "<I", 0),
    ("s_last_orphan", 0xE8, "<I", 0),
    ("s_def_hash_version", 0xFC, "<B", 1),
    ("s_jnl_backup_type", 0xFD, "<B", 1),
    ("s_desc_size", 0xFE, "<H", DSIZE),
    ("s_default_mount_opts", 0x100, "<I", 0xC),
    ("s_first_meta_bg", 0x104, "<I", 0),
    ("s_mkfs_time", 0x108, "<I", PIN_EPOCH),
    ("s_min_extra_isize", 0x15C, "<H", 32),
    ("s_want_extra_isize", 0x15E, "<H", 32),
    ("s_flags", 0x160, "<I", 1),
    ("s_raid_stride", 0x164, "<H", 0),
    ("s_mmp_update_interval", 0x166, "<H", 0),
    ("s_mmp_block", 0x168, "<Q", 0),
    ("s_raid_stripe_width", 0x170, "<I", 0),
    ("s_log_groups_per_flex", 0x174, "<B", 4),
    ("s_checksum_type", 0x175, "<B", 1),
    ("s_snapshot_inum", 0x180, "<I", 0),
    ("s_snapshot_id", 0x184, "<I", 0),
    ("s_snapshot_r_blocks_count", 0x188, "<Q", 0),
    ("s_snapshot_list", 0x190, "<I", 0),
    ("s_error_count", 0x194, "<I", 0),
    ("s_first_error_time", 0x198, "<I", 0),
    ("s_first_error_ino", 0x19C, "<I", 0),
    ("s_first_error_block", 0x1A0, "<Q", 0),
    ("s_first_error_line", 0x1C8, "<I", 0),
    ("s_last_error_time", 0x1CC, "<I", 0),
    ("s_last_error_ino", 0x1D0, "<I", 0),
    ("s_last_error_line", 0x1D4, "<I", 0),
    ("s_last_error_block", 0x1D8, "<Q", 0),
    ("s_usr_quota_inum", 0x240, "<I", 0),
    ("s_grp_quota_inum", 0x244, "<I", 0),
    ("s_backup_bgs0", 0x24C, "<I", 0),
    ("s_backup_bgs1", 0x250, "<I", 0),
    ("s_lpf_ino", 0x268, "<I", 0),
    ("s_prj_quota_inum", 0x26C, "<I", 0),
    ("s_checksum_seed", 0x270, "<I", 0),
    ("s_encoding", 0x27C, "<H", 0),
    ("s_encoding_flags", 0x27E, "<H", 0),
    ("s_orphan_file_inum", 0x280, "<I", 0),
]
for name, off, fmt, exp in SBF:
    val = struct.unpack_from(fmt, sb, off)[0]
    if val != exp:
        add("SB", "p2 超级块 %s=%d（0x%X），期望 %d（0x%X）—— 已偏离 mke2fs 定型参数" % (name, val, val, exp, exp))
if sb[0x68:0x78] != PIN_UUID:
    add("SB", "p2 超级块 s_uuid=%s，期望固定值 %s" % (sb[0x68:0x78].hex(), uuid_str))
if sb[0xEC:0xFC] != PIN_UUID:
    add("SB", "p2 超级块 s_hash_seed=%s，期望 == UUID（-E hash_seed=UUID）" % sb[0xEC:0xFC].hex())
if sb[0x78:0x88] != PIN_VOLUME.ljust(16, b"\0"):
    add("SB", "p2 超级块 s_volume_name=%r，期望 %r" % (sb[0x78:0x88].split(b"\0")[0], PIN_VOLUME))
for name, off, n in (("s_last_mounted", 0x88, 64), ("s_journal_uuid", 0xD0, 16),
                     ("s_first_error_func", 0x1A8, 32), ("s_last_error_func", 0x1E0, 32),
                     ("s_mount_opts", 0x200, 64), ("s_encrypt_algos", 0x254, 4),
                     ("s_encrypt_pw_salt", 0x258, 16), ("s_*_hi（0x274..0x27B）", 0x274, 8),
                     ("s_reserved", 0x284, 0x3FC - 0x284)):
    nz = sum(1 for x in sb[off:off + n] if x)
    if nz:
        add("SB", "p2 超级块 %s 有 %d 字节非零（应为 0）" % (name, nz))
sb_ck_stored = u32(sb, 0x3FC)
sb_ck_calc = crc(sb[:0x3FC])
if sb_ck_stored != sb_ck_calc:
    add("SB", "p2 超级块 s_checksum=0x%08X ≠ crc32c(sb[0..1020]) 实算 0x%08X —— 超级块被改过或损坏" % (sb_ck_stored, sb_ck_calc))
SB_FREE_B = u32(sb, 0xC) | (u32(sb, 0x158) << 32)
SB_FREE_I = u32(sb, 0x10)
SB_OVERHEAD = u32(sb, 0x248)

gdt = rd(S, NGROUPS * DSIZE)
if len(gdt) < NGROUPS * DSIZE:
    add("GD", "p2 组描述符表（块 1 起 %d B）读不出" % (NGROUPS * DSIZE))
    gdt = gdt + b"\0" * (NGROUPS * DSIZE - len(gdt))

# ---------------- BK：备份超级块 + 备份 GDT ----------------
for g in BACKUPS:
    off = g * BPG * S
    b = rd(off, 1024)
    if len(b) < 1024:
        add("BK", "p2 备份超级块（组 %d，块 %d 起始）读不出" % (g, g * BPG))
        continue
    probs = []
    diffs = [i for i in range(1020) if i not in (0x3A, 0x5A, 0x5B) and b[i] != sb[i]]
    if diffs:
        show = "、".join("0x%X（0x%02X≠0x%02X）" % (i, b[i], sb[i]) for i in diffs[:4])
        probs.append("与主超级块有 %d 字节不同：%s%s" % (len(diffs), show, " …" if len(diffs) > 4 else ""))
    if u16(b, 0x38) != 0xEF53:
        probs.append("s_magic=0x%04X" % u16(b, 0x38))
    if b[0x3A] != 0:
        probs.append("s_state=%d（备份应写 0）" % b[0x3A])
    if u16(b, 0x5A) != g:
        probs.append("s_block_group_nr=%d（应为 %d）" % (u16(b, 0x5A), g))
    ckb = u32(b, 0x3FC)
    ckc = crc(b[:0x3FC])
    if ckb != ckc:
        probs.append("s_checksum=0x%08X ≠ crc32c 实算 0x%08X" % (ckb, ckc))
    if probs:
        add("BK", "p2 备份超级块（组 %d，块 %d 起始）异常：%s" % (g, g * BPG, "；".join(probs)))
    gb = rd(off + S, NGROUPS * DSIZE)
    if len(gb) < NGROUPS * DSIZE or gb != gdt:
        nd = sum(1 for i in range(min(len(gb), len(gdt))) if gb[i] != gdt[i]) + abs(len(gb) - len(gdt))
        add("BK", "p2 备份组描述符表（组 %d，块 %d 起始）与主 GDT 不一致（%d 字节不同）" % (g, g * BPG + 1, nd))

# ---------------- GD：18 个组描述符 ----------------
gds = []
for g in range(NGROUPS):
    d = gdt[g * DSIZE:(g + 1) * DSIZE]
    gds.append(dict(
        bb=u32(d, 0) | (u32(d, 0x20) << 32), ib=u32(d, 4) | (u32(d, 0x24) << 32),
        it=u32(d, 8) | (u32(d, 0x28) << 32), fb=u16(d, 0xC) | (u16(d, 0x2C) << 16),
        fi=u16(d, 0xE) | (u16(d, 0x2E) << 16), ud=u16(d, 0x10) | (u16(d, 0x30) << 16),
        fl=u16(d, 0x12), exc=u32(d, 0x14) | (u32(d, 0x34) << 32),
        bbc=u16(d, 0x18) | (u16(d, 0x38) << 16), ibc=u16(d, 0x1A) | (u16(d, 0x3A) << 16),
        itu=u16(d, 0x1C) | (u16(d, 0x32) << 16), ck=u16(d, 0x1E), raw=d))

bbmaps, ibmaps = {}, {}
init_groups, uninit_groups = [], []
seen_meta_blk = {}
for g in range(NGROUPS):
    G = gds[g]
    dz = bytearray(G["raw"])
    dz[0x1E:0x20] = b"\0\0"
    ckc = crc(bytes(dz), crc(struct.pack("<I", g), SEED)) & 0xFFFF
    if ckc != G["ck"]:
        add("GD", "p2 组描述符 #%d 校验和 0x%04X ≠ crc32c(uuid+组号+描述符) 实算 0x%04X" % (g, G["ck"], ckc))
    blk_cnt = BPG if g < NGROUPS - 1 else BLOCKS - g * BPG
    bm = (2 + RSVD_GDT) if g in BACKUPS else 0
    for label, v in (("块位图", G["bb"]), ("inode 位图", G["ib"]), ("inode 表", G["it"])):
        if v >= BLOCKS:
            add("GD", "p2 组描述符 #%d 的%s块号 %d 越界（≥ %d）" % (g, label, v, BLOCKS))
    if G["it"] + ITBL > BLOCKS:
        add("GD", "p2 组描述符 #%d 的 inode 表 %d..%d 越界（≥ %d 块）" % (g, G["it"], G["it"] + ITBL - 1, BLOCKS))
    for label, v in (("块位图", G["bb"]), ("inode 位图", G["ib"])):
        if v in seen_meta_blk:
            add("GD", "p2 组 %d 的%s块 %d 与组 %d 的元数据块重复" % (g, label, v, seen_meta_blk[v]))
        else:
            seen_meta_blk[v] = g
    for b in range(G["it"], G["it"] + ITBL):
        if b in seen_meta_blk and seen_meta_blk[b] != g:
            add("GD", "p2 组 %d 的 inode 表块 %d 与组 %d 的元数据块重叠" % (g, b, seen_meta_blk[b]))
            break
        seen_meta_blk.setdefault(b, g)
    if G["fl"] & ~0x7:
        add("GD", "p2 组描述符 #%d flags=0x%X 含未知位（允许 0x1 INODE_UNINIT / 0x2 BLOCK_UNINIT / 0x4 INODE_ZEROED）" % (g, G["fl"]))
    if G["exc"]:
        add("GD", "p2 组描述符 #%d exclude_bitmap 块号 %d 非零（未启用 exclude 特性，应为 0）" % (g, G["exc"]))
    blk_uninit = bool(G["fl"] & 0x2)
    ino_uninit = bool(G["fl"] & 0x1)
    bbm = rd_blk(G["bb"])
    ibm = rd_blk(G["ib"])
    if len(bbm) < S:
        add("GD", "p2 组 %d 的块位图（块 %d）读不出" % (g, G["bb"]))
        bbm = b"\0" * S
    if len(ibm) < S:
        add("GD", "p2 组 %d 的 inode 位图（块 %d）读不出" % (g, G["ib"]))
        ibm = b"\0" * S
    bbmaps[g] = bbm
    ibmaps[g] = ibm
    if blk_uninit:
        uninit_groups.append(g)
        if G["bbc"] != 0:
            add("GD", "p2 组 %d 标了 BLOCK_UNINIT 但块位图 checksum=0x%08X（应为 0，未初始化位图不参与校验）" % (g, G["bbc"]))
        nzb = sum(1 for x in bbm if x)
        if nzb:
            add("GD", "p2 组 %d 标了 BLOCK_UNINIT 但块位图有 %d 字节非零（基线应为全零）" % (g, nzb))
        if G["fb"] != blk_cnt - bm:
            add("GD", "p2 组 %d（BLOCK_UNINIT）free_blocks=%d ≠ 组内块数 %d − 备份元数据 %d = %d" % (g, G["fb"], blk_cnt, bm, blk_cnt - bm))
    else:
        init_groups.append(g)
        c = crc(bbm, SEED)
        if c != G["bbc"]:
            add("GD", "p2 组 %d 块位图 checksum 0x%08X ≠ crc32c(uuid+位图) 实算 0x%08X" % (g, G["bbc"], c))
        ones = popcount(bbm)
        if G["fb"] != BPG - ones:
            add("GD", "p2 组 %d free_blocks=%d ≠ 组内块数 %d − 块位图已置位 %d = %d —— 空闲计数与位图实算不一致" % (g, G["fb"], BPG, ones, BPG - ones))
        if g == NGROUPS - 1:
            pad = BPG - blk_cnt
            pad_ones = sum(1 for i in range(blk_cnt, BPG) if (bbm[i >> 3] >> (i & 7)) & 1)
            if pad_ones != pad:
                add("GD", "p2 末组（组 %d）块位图越界填充位（块 %d..%d 共 %d 位）置位 %d 个，期望全部置 1" % (g, blk_cnt, BPG - 1, pad, pad_ones))
    bn = IPG // 8
    if ino_uninit:
        if G["ibc"] != 0:
            add("GD", "p2 组 %d 标了 INODE_UNINIT 但 inode 位图 checksum=0x%08X（应为 0）" % (g, G["ibc"]))
        nzi = sum(1 for x in ibm if x)
        if nzi:
            add("GD", "p2 组 %d 标了 INODE_UNINIT 但 inode 位图有 %d 字节非零（基线应为全零）" % (g, nzi))
        if G["fi"] != IPG:
            add("GD", "p2 组 %d（INODE_UNINIT）free_inodes=%d ≠ %d" % (g, G["fi"], IPG))
        if G["itu"] != IPG:
            add("GD", "p2 组 %d（INODE_UNINIT）itable_unused=%d ≠ %d" % (g, G["itu"], IPG))
    else:
        c = crc(ibm[:bn], SEED)
        if c != G["ibc"]:
            add("GD", "p2 组 %d inode 位图 checksum 0x%08X ≠ crc32c(uuid+位图) 实算 0x%08X" % (g, G["ibc"], c))
        ones = popcount(ibm[:bn])
        if G["fi"] != IPG - ones:
            add("GD", "p2 组 %d free_inodes=%d ≠ %d − inode 位图已置位 %d = %d" % (g, G["fi"], IPG, ones, IPG - ones))
        if G["itu"] != IPG - ones:
            add("GD", "p2 组 %d itable_unused=%d ≠ %d − 已分配 %d = %d" % (g, G["itu"], IPG, ones, IPG - ones))
        bad_tail = [i for i in range(bn, S) if ibm[i] != 0xFF]
        if bad_tail:
            add("GD", "p2 组 %d inode 位图尾部（偏移 %d..%d，超出 %d 个 inode 的位）应为 0xFF 填充，实际有 %d 字节不是 0xFF（首个偏移 %d = 0x%02X）" % (
                g, bn, S - 1, IPG, len(bad_tail), bad_tail[0], ibm[bad_tail[0]]))

sum_fb = sum(x["fb"] for x in gds)
sum_fi = sum(x["fi"] for x in gds)
if sum_fb != SB_FREE_B:
    add("GD", "p2 %d 个组描述符 free_blocks 合计 %d ≠ 超级块 s_free_blocks_count %d" % (NGROUPS, sum_fb, SB_FREE_B))
if sum_fi != SB_FREE_I:
    add("GD", "p2 %d 个组描述符 free_inodes 合计 %d ≠ 超级块 s_free_inodes_count %d" % (NGROUPS, sum_fi, SB_FREE_I))

# ---------------- INODE：已分配 inode 扫描 + 引用块登记 ----------------
alloc = []
for g in range(NGROUPS):
    if gds[g]["fl"] & 0x1:
        continue
    bm_bytes = ibmaps[g]
    for i in range(IPG):
        if (bm_bytes[i >> 3] >> (i & 7)) & 1:
            alloc.append(g * IPG + i + 1)
alloc_set = set(alloc)

META = set()
for g in SPARSE:
    base = g * BPG
    META.add(base)
    META.add(base + 1)
    META.update(range(base + 2, base + 2 + RSVD_GDT))
for g in range(NGROUPS):
    G = gds[g]
    META.add(G["bb"])
    META.add(G["ib"])
    META.update(range(G["it"], G["it"] + ITBL))
META = set(b for b in META if 0 <= b < BLOCKS)
owner = dict((b, "元数据") for b in META)


def claim(blk, who):
    if blk < 0 or blk >= BLOCKS:
        add("BITMAP", "%s 指向越界块 %d（合法 0..%d）" % (who, blk, BLOCKS - 1))
        return
    if blk in owner:
        add("BITMAP", "p2 块 %d 被 %s 与 %s 同时引用 —— 交叉引用" % (blk, owner[blk], who))
        return
    owner[blk] = who


def inode_bytes(ino):
    g, idx = (ino - 1) // IPG, (ino - 1) % IPG
    x = rd(gds[g]["it"] * S + idx * ISIZE, ISIZE)
    if len(x) < ISIZE:
        x = x + b"\0" * (ISIZE - len(x))
    return x


def walk_extents(x, ino):
    exts, tree, probs = [], [], []
    ih = x[0x28:0x64]
    if u16(ih, 0) != 0xF30A:
        probs.append("extent 头 magic=0x%04X（期望 0xF30A）" % u16(ih, 0))
        return exts, tree, probs

    def rec(buf, off, where):
        if len(buf) < off + 12:
            probs.append("%s 读不出 extent 头（块越界/太短）" % where)
            return
        magic, ent, mxx, dd = u16(buf, off), u16(buf, off + 2), u16(buf, off + 4), u16(buf, off + 6)
        if magic != 0xF30A:
            probs.append("%s extent 头 magic=0x%04X" % (where, magic))
            return
        if ent > mxx:
            probs.append("%s entries=%d > max=%d" % (where, ent, mxx))
            return
        for i in range(ent):
            o = off + 12 + i * 12
            if dd == 0:
                el = u16(buf, o + 4)
                unw = el > 32768
                if unw:
                    el -= 32768
                st = (u16(buf, o + 6) << 32) | u32(buf, o + 8)
                exts.append((u32(buf, o), el, st, unw))
            else:
                lb = u32(buf, o + 4) | (u16(buf, o + 8) << 32)
                if lb < 1 or lb >= BLOCKS:
                    probs.append("%s 索引项指向越界块 %d" % (where, lb))
                    continue
                tree.append(lb)
                rec(rd_blk(lb), 0, "inode %d 索引块 %d" % (ino, lb))

    ent0, mx0, dep0 = u16(ih, 2), u16(ih, 4), u16(ih, 6)
    if ent0 > mx0 or mx0 > 4:
        probs.append("inode 内 extent 头 entries=%d max=%d 越界（最多 4 项）" % (ent0, mx0))
    if dep0 > 5:
        probs.append("extent 树深度 %d > 5" % dep0)
    rec(ih, 0, "inode %d" % ino)
    return exts, tree, probs


modes, links_map = {}, {}
dir_entries = {}
tree_n = 0
journal_blocks = 0
extent_ino_n = 0
resize_dind = None


def check_resize(x, b512, flags, acl):
    global resize_dind
    mode, links = u16(x, 0), u16(x, 0x1A)
    if mode != 0o100600 or links != 1:
        add("INODE", "p2 inode 7（resize inode）mode=0%o links=%d，期望 0100600 / 1" % (mode, links))
    if flags != 0:
        add("INODE", "p2 inode 7（resize inode）i_flags=0x%X，期望 0（用块映射而非 extent）" % flags)
    if acl:
        add("INODE", "p2 inode 7（resize inode）i_file_acl=%d，期望 0" % acl)
    ptrs = [u32(x, 0x28 + 4 * i) for i in range(15)]
    if any(ptrs[i] for i in range(15) if i != 13):
        add("INODE", "p2 inode 7（resize inode）i_block 中除 i_block[13]（双间接指针）外应为全零")
    dind = ptrs[13]
    resize_dind = dind
    exp_b512 = (1 + len(SPARSE) * RSVD_GDT) * (S // 512)
    if b512 != exp_b512:
        add("INODE", "p2 inode 7（resize inode）i_blocks=%d ≠ (1 个双间接块 + %d 份 × %d 保留 GDT) = %d 个 512 B 块" % (
            b512, len(SPARSE), RSVD_GDT, exp_b512))
    if dind < 1 or dind >= BLOCKS:
        add("INODE", "p2 inode 7 双间接块号 %d 越界（合法 1..%d）" % (dind, BLOCKS - 1))
        return
    claim(dind, "inode 7 双间接块")
    db = rd_blk(dind)
    sv = [u32(db, 4 * i) for i in range(1024)] if len(db) == S else []
    if not sv or sv[0] != 0 or sv[1:1 + RSVD_GDT] != list(range(2, 2 + RSVD_GDT)) or any(sv[1 + RSVD_GDT:]):
        add("INODE", "p2 inode 7 双间接块 %d 内容异常（期望 287 个指针依次指向块 2..288，其余为 0）" % dind)
    exp_backup = set()
    for g in BACKUPS:
        exp_backup.update(range(g * BPG + 2, g * BPG + 2 + RSVD_GDT))
    got = set()
    bad_blk = 0
    for b in range(2, 2 + RSVD_GDT):
        blk = rd_blk(b)
        if len(blk) != S:
            bad_blk += 1
            continue
        nz = [u32(blk, 4 * i) for i in range(1024) if u32(blk, 4 * i)]
        if len(nz) != len(BACKUPS):
            bad_blk += 1
        got.update(nz)
    if bad_blk or got != exp_backup:
        add("INODE", "p2 inode 7 保留 GDT 索引残缺：%d/%d 个间接块指针数不是 %d；并集 %d 块 vs 备份组 %s 保留 GDT %d 块" % (
            bad_blk, RSVD_GDT, len(BACKUPS), len(got), "/".join(str(g) for g in BACKUPS), len(exp_backup)))


for ino in alloc:
    x = inode_bytes(ino)
    mode = u16(x, 0)
    links = u16(x, 0x1A)
    size = u32(x, 4) | (u32(x, 0x6C) << 32)
    b512 = u32(x, 0x1C) | (u16(x, 0x74) << 32)
    flags = u32(x, 0x20)
    dtime = u32(x, 0x14)
    gen = u32(x, 0x64)
    acl = u32(x, 0x68) | (u16(x, 0x76) << 32)
    ftype = mode & 0xF000
    modes[ino] = mode
    links_map[ino] = links
    xz = bytearray(x)
    xz[0x7C:0x7E] = b"\0\0"
    xz[0x82:0x84] = b"\0\0"
    ck = crc(bytes(xz), crc(struct.pack("<I", gen), crc(struct.pack("<I", ino), SEED)))
    stored_lo, stored_hi = u16(x, 0x7C), u16(x, 0x82)
    stored_ck = stored_lo | (stored_hi << 16)
    # 保留 inode（mode=0，inode 1/3-6/9/10）e2fsprogs 只写低 16 位：高 16 位为 0、低 16 位必须吻合
    if stored_lo != (ck & 0xFFFF) or (stored_hi != (ck >> 16) and not (stored_hi == 0 and mode == 0)):
        add("INODE", "p2 inode %d 校验和 0x%08X ≠ crc32c(uuid+ino+gen+inode) 实算 0x%08X" % (ino, stored_ck, ck))
    if mode == 0:
        if ino >= FIRST_INO:
            add("INODE", "p2 inode %d 在 inode 位图里已分配，但 i_mode=0（已删 inode 未回收 / 位图与 inode 表不一致）" % ino)
        elif links or b512 or dtime:
            add("INODE", "p2 保留 inode %d（< s_first_ino=%d）应为全零，但 links=%d blocks512=%d dtime=%d" % (ino, FIRST_INO, links, b512, dtime))
        continue
    if links == 0:
        add("INODE", "p2 inode %d 已分配（mode=0%o）但 i_links_count=0 —— 孤立 inode" % (ino, mode))
    if dtime != 0:
        add("INODE", "p2 inode %d 已分配（mode=0%o）但 i_dtime=%d —— 已删除 inode 仍占着位图" % (ino, mode, dtime))
    if ftype not in (0x8000, 0x4000, 0xA000):
        add("INODE", "p2 inode %d 的 i_mode=0%o 不是常规文件/目录/符号链接" % (ino, mode))
    if ino == 7:
        check_resize(x, b512, flags, acl)
        continue
    exts = []
    if flags & 0x80000:
        extent_ino_n += 1
        exts, tree, probs = walk_extents(x, ino)
        for pm in probs[:4]:
            add("INODE", "p2 inode %d extent 异常：%s" % (ino, pm))
        prev_end = 0
        sumlen = 0
        ceil_blk = (size + S - 1) // S if size else 0
        for eb, el, st, unw in exts:
            if el < 1 or el > 32768:
                add("INODE", "p2 inode %d extent 长度 %d 越界（1..32768）" % (ino, el))
            if eb < prev_end:
                add("INODE", "p2 inode %d extent 逻辑块 %d 与前一项重叠/乱序（前项止于 %d）" % (ino, eb, prev_end))
            prev_end = eb + el
            if eb + el > ceil_blk:
                add("INODE", "p2 inode %d extent 逻辑块 %d..%d 超出文件大小 %d B（ceil=%d 块）" % (ino, eb, eb + el - 1, size, ceil_blk))
            if st + el > BLOCKS:
                add("INODE", "p2 inode %d extent 物理块 %d..%d 越界（≥ %d）" % (ino, st, st + el - 1, BLOCKS))
                continue
            sumlen += el
        tree_n += len(tree)
        nb = sumlen + len(tree)
        if b512 != nb * (S // 512):
            add("INODE", "p2 inode %d i_blocks=%d（%d 块）≠ extent 数据 %d + 索引 %d = %d 块" % (ino, b512, b512 * 512 // S, sumlen, len(tree), nb))
        for tb in tree:
            claim(tb, "inode %d extent 索引块" % ino)
        for eb, el, st, unw in exts:
            if st + el <= BLOCKS:
                for b in range(st, st + el):
                    claim(b, "inode %d 数据块" % ino)
    else:
        if b512 != 0:
            add("INODE", "p2 inode %d 没有 EXTENTS 标志却占用 %d 个 512 B 块（块映射只允许 inode 7 resize）" % (ino, b512))
    if acl:
        if acl < BLOCKS:
            claim(acl, "inode %d xattr 块" % ino)
        else:
            add("INODE", "p2 inode %d i_file_acl=%d 越界" % (ino, acl))
    if ftype == 0x4000:
        ents = []
        for eb, el, st, unw in exts:
            for k in range(el):
                blk = rd_blk(st + k)
                pos = 0
                while pos + 8 <= len(blk):
                    e_ino, rl, nl, ft = struct.unpack_from("<IHBB", blk, pos)
                    if rl < 8 or rl % 4 or pos + rl > len(blk):
                        break
                    if e_ino:
                        ents.append((blk[pos + 8:pos + 8 + nl], e_ino, ft))
                    pos += rl
        dir_entries[ino] = ents
    if ino == 8:
        journal_blocks = sum(e[1] for e in exts)

# ---- 目录项 / nlink / 孤立 inode ----
sub_refs = {}
named = set()
for ino, ents in dir_entries.items():
    if not ents:
        add("INODE", "p2 目录 inode %d 没有可解析的目录项" % ino)
        continue
    if ents[0][0] != b"." or ents[0][1] != ino:
        add("INODE", "p2 目录 inode %d 首目录项不是 \".\"（实际 %r -> %d）" % (ino, ents[0][0][:16], ents[0][1]))
    if len(ents) < 2 or ents[1][0] != b"..":
        add("INODE", "p2 目录 inode %d 缺少 \"..\" 目录项" % ino)
    for nm, tgt, ft in ents:
        if tgt not in alloc_set:
            add("INODE", "p2 目录项 %s（父 inode %d）指向未分配的 inode %d —— 悬空目录项" % (nm.decode("latin1"), ino, tgt))
            continue
        tmode = modes.get(tgt, 0)
        if ft == 2 and (tmode & 0xF000) != 0x4000:
            add("INODE", "p2 目录项 %s（父 inode %d）file_type=2(目录) 但 inode %d mode=0%o" % (nm.decode("latin1"), ino, tgt, tmode))
        elif ft == 1 and (tmode & 0xF000) != 0x8000:
            add("INODE", "p2 目录项 %s（父 inode %d）file_type=1(文件) 但 inode %d mode=0%o" % (nm.decode("latin1"), ino, tgt, tmode))
        elif ft not in (1, 2):
            add("INODE", "p2 目录项 %s（父 inode %d）file_type=%d 非基线取值（1 文件 / 2 目录）" % (nm.decode("latin1"), ino, ft))
        if nm == b"..":
            sub_refs[tgt] = sub_refs.get(tgt, 0) + 1
        elif nm != b".":
            named.add(tgt)
for ino in dir_entries:
    # 目录 i_links_count == 2 + 子目录数；".." 指向它的目录项数 = 子目录数 +（根目录的 ".." 指向自己）
    exp = 2 + sub_refs.get(ino, 0) - (1 if ino == 2 else 0)
    if links_map.get(ino, -1) != exp:
        add("INODE", "p2 目录 inode %d 的 i_links_count=%d ≠ 2 + 子目录数 %d = %d" % (ino, links_map.get(ino, -1), sub_refs.get(ino, 0), exp))
for ino in alloc:
    md = modes.get(ino, 0)
    if md == 0 or ino in (2, 7, 8):
        continue
    if ino not in named:
        add("INODE", "p2 inode %d（mode=0%o）不在任何目录项里 —— 孤立 inode，e2fsck 会把它挂到 /lost+found" % (ino, md))

# ---- inode 7（resize）/ inode 8（journal） ----
if 7 not in alloc_set:
    add("INODE", "p2 inode 7（resize inode）未在 inode 位图中分配")
if 8 not in alloc_set:
    add("INODE", "p2 inode 8（journal）未在 inode 位图中分配")
else:
    x8 = inode_bytes(8)
    m8, l8, sz8, fl8, dt8 = u16(x8, 0), u16(x8, 0x1A), u32(x8, 4) | (u32(x8, 0x6C) << 32), u32(x8, 0x20), u32(x8, 0x14)
    if m8 != 0o100600 or l8 != 1 or dt8 != 0:
        add("INODE", "p2 inode 8（journal）mode=0%o links=%d dtime=%d，期望 0100600 / 1 / 0" % (m8, l8, dt8))
    if not (fl8 & 0x80000):
        add("INODE", "p2 inode 8（journal）未置 EXTENTS 标志（flags=0x%X）" % fl8)
    exts8, tree8, probs8 = walk_extents(x8, 8)
    for pm in probs8[:3]:
        add("INODE", "p2 inode 8（journal）extent 异常：%s" % pm)
    if sz8 != (64 << 20) or len(exts8) != 1 or tree8 or exts8[0][0] != 0 or exts8[0][1] != 16384 or exts8[0][3]:
        add("INODE", "p2 inode 8（journal）布局异常：size=%d 块数=%d 摘要=%s（基线：64 MiB 单 extent，逻辑 0..16383 共 16384 块）" % (
            sz8, sum(e[1] for e in exts8), [(e[0], e[1]) for e in exts8][:4]))
    else:
        jstart = exts8[0][2]
        jsb = rd_blk(jstart)[:1024]
        if len(jsb) < 1024:
            add("INODE", "p2 inode 8（journal）的首块 %d 读不出" % jstart)
        else:
            jmagic, jtype, jbs, jmax, jfirst, jseq, jstart_s, jerr = (
                be32(jsb, 0), be32(jsb, 4), be32(jsb, 0xC), be32(jsb, 0x10), be32(jsb, 0x14),
                be32(jsb, 0x18), be32(jsb, 0x1C), be32(jsb, 0x20))
            jprobs = []
            if jmagic != 0xC03B3998:
                jprobs.append("h_magic=0x%08X（期望 0xC03B3998）" % jmagic)
            if jtype != 4:
                jprobs.append("h_blocktype=%d（期望 4 = JBD2 超级块 v2）" % jtype)
            if jbs != S:
                jprobs.append("s_blocksize=%d（期望 %d）" % (jbs, S))
            if jmax != 16384:
                jprobs.append("s_maxlen=%d（期望 16384）" % jmax)
            if jfirst != 1:
                jprobs.append("s_first=%d（期望 1）" % jfirst)
            if jseq != 1:
                jprobs.append("s_sequence=%d（期望 1）" % jseq)
            if jstart_s != 0:
                jprobs.append("s_start=%d（期望 0：日志已干净卸载）" % jstart_s)
            if jerr != 0:
                jprobs.append("s_errno=%d（期望 0）" % jerr)
            if be32(jsb, 0x40) != 1:
                jprobs.append("s_nr_users=%d（期望 1）" % be32(jsb, 0x40))
            if jsb[0x30:0x40] != PIN_UUID:
                jprobs.append("s_uuid=%s（期望 == 文件系统 UUID）" % jsb[0x30:0x40].hex())
            if jprobs:
                add("INODE", "p2 inode 8（journal，起始块 %d）JBD2 超级块异常：%s" % (jstart, "；".join(jprobs)))
    if sb[0x10C:0x148] != x8[0x28:0x64] or sb[0x148:0x14C] != x8[0x6C:0x70] or sb[0x14C:0x150] != x8[0x4:0x8]:
        add("INODE", "p2 超级块 s_jnl_blocks（journal inode 备份）≠ inode 8 的 i_block / i_size_high / i_size_lo")

# ---- 变量收尾：used_dirs / 引用块合计 / overhead ----
for g in range(NGROUPS):
    nd = sum(1 for ino in alloc if (ino - 1) // IPG == g and (modes.get(ino, 0) & 0xF000) == 0x4000)
    if gds[g]["ud"] != nd:
        add("GD", "p2 组 %d used_dirs=%d ≠ inode 表实扫目录数 %d" % (g, gds[g]["ud"], nd))
ref = set(owner)
exp_used = BLOCKS - SB_FREE_B
if len(ref) != exp_used:
    add("BITMAP", "p2 实际被引用块 %d（元数据 %d + resize 1 + inode 数据/索引 %d + journal %d）≠ 超级块实占块数 %d（blocks %d − free %d）" % (
        len(ref), len(META), len(ref) - len(META) - 1 - journal_blocks, journal_blocks, exp_used, BLOCKS, SB_FREE_B))
if SB_OVERHEAD != len(META) + journal_blocks:
    add("BITMAP", "p2 超级块 s_overhead_clusters=%d ≠ 元数据 %d + journal %d = %d" % (SB_OVERHEAD, len(META), journal_blocks, len(META) + journal_blocks))

# ---------------- BITMAP：块位图 == 实际引用块集合 ----------------
orphan_total = missing_total = 0
for g in range(NGROUPS):
    G = gds[g]
    lo = g * BPG
    hi = min(BLOCKS, lo + BPG)
    ref_g = set(b for b in ref if lo <= b < hi)
    if G["fl"] & 0x2:
        exp = set()
        if g in BACKUPS:
            exp = set(range(lo, lo + 2 + RSVD_GDT))
        if ref_g != exp:
            extra = sorted(ref_g - exp)
            add("BITMAP", "p2 组 %d 标了 BLOCK_UNINIT（位图未初始化），却在组内被引用 %d 块（期望仅备份元数据段 %d 块；多出首 %s）—— 有块落进未初始化组" % (
                g, len(ref_g), len(exp), ", ".join(str(b) for b in extra[:6]) + (" …" if len(extra) > 6 else "")))
    else:
        bbm = bbmaps[g]
        marked = set(lo + i for i in range(hi - lo) if (bbm[i >> 3] >> (i & 7)) & 1)
        orph = marked - ref_g
        miss = ref_g - marked
        orphan_total += len(orph)
        missing_total += len(miss)
        if orph:
            so = sorted(orph)
            add("BITMAP", "p2 组 %d 块位图有 %d 个孤儿块（已置位但元数据与任何 inode 都不引用，首 %s）—— 已用计数虚高，e2fsck 判位图差异" % (
                g, len(orph), ", ".join(str(b) for b in so[:6]) + (" …" if len(so) > 6 else "")))
        if miss:
            sm = sorted(miss)
            add("BITMAP", "p2 组 %d 块位图漏标 %d 个被引用块（首 %s）—— 已被元数据/inode 使用却标空闲，分配器会二次分配" % (
                g, len(miss), ", ".join(str(b) for b in sm[:6]) + (" …" if len(sm) > 6 else "")))

# ---------------- OK 文案 ----------------
if not F["SB"]:
    OKM["SB"] = ("p2 超级块 == mke2fs 定型基线：magic 0xEF53 / 4 KiB 块 / %d 块（= %d B）/ %d inode（%d/组）/ %d 块每组 / inode %d B · 组描述符 %d B / "
                 "features 0x3C·0x2C2·0x46B（metadata_csum + 64bit + extent + flex_bg）/ UUID 与 hash_seed 固定 / "
                 "s_wtime = s_mkfs_time = s_lastcheck = %d（2026-12-25T00:00:00Z）/ s_state=1 clean · s_mnt_count=0 · s_last_orphan=0 / "
                 "保留区全零 / s_jnl_blocks == inode 8 / crc32c 0x%08X 自洽"
                 % (BLOCKS, BLOCKS * S, NGROUPS * IPG, IPG, BPG, ISIZE, DSIZE, PIN_EPOCH, sb_ck_calc))
if not F["BK"]:
    OKM["BK"] = ("p2 备份超级块 + 备份组描述符完整：sparse_super 备份组 %s 共 %d 份；每份超级块除 s_state=0 / s_block_group_nr=组号 / s_checksum 外"
                 "逐字节 == 主超级块（s_magic 0xEF53，crc32c 均自洽）；%d 份备份 GDT（%d B）逐字节 == 主 GDT"
                 % ("/".join(str(x) for x in BACKUPS), len(BACKUPS), len(BACKUPS), NGROUPS * DSIZE))
if not F["GD"]:
    OKM["GD"] = ("p2 组描述符表（%d 组 × %d B）自洽：%d/%d 校验和正确；块位图 crc32c 校验和 %d 个已初始化组全部吻合、popcount == 组内块数 − free_blocks"
                 "（末组 1,024 个越界填充位为 1）、%d 个 BLOCK_UNINIT 组位图清零且 free_blocks == 组内块数 − 备份元数据段（组 %s 各 %d）；"
                 "inode 位图：组 0 checksum 吻合且 popcount == %d − %d，%d 个 INODE_UNINIT 组位图清零、free_inodes == %d；"
                 "free 合计 == 超级块（free_blocks %d / free_inodes %d）；used_dirs 逐组 == inode 表实扫目录数（合计 %d）；itable_unused 逐组 == %d − 已分配数"
                 % (NGROUPS, DSIZE, NGROUPS, NGROUPS, len(init_groups), len(uninit_groups),
                    "/".join(str(x) for x in BACKUPS if x in uninit_groups), 2 + RSVD_GDT,
                    IPG, gds[0]["fi"], len(uninit_groups), IPG, sum_fb, sum_fi, sum(1 for ino in alloc if (modes.get(ino, 0) & 0xF000) == 0x4000), IPG))
if not F["BITMAP"]:
    n_data_ref = len(ref) - len(META) - 1 - journal_blocks
    OKM["BITMAP"] = ("p2 块位图 == 实际引用块集合：已用 %d 块（= 超级块 %d − free %d）= 元数据 %d（主/备 SB+GDT+保留 GDT %d + 位图 %d + inode 表 %d）"
                     "+ resize inode 7 双间接块 1 + inode 数据/索引块 %d（含 extent 索引块 %d）+ journal %d；%d 个已初始化位图组逐块比对：0 孤儿块、0 漏标块；"
                     "%d 个 BLOCK_UNINIT 组内被引用块恰为备份元数据段（组 %s 各 %d）；无交叉引用；s_overhead_clusters %d == 元数据 %d + journal %d"
                     % (len(ref), BLOCKS, SB_FREE_B, len(META), len(SPARSE) * (2 + RSVD_GDT), 2 * NGROUPS, NGROUPS * ITBL,
                        n_data_ref, tree_n, journal_blocks, len(init_groups), len(uninit_groups),
                        "/".join(str(x) for x in BACKUPS if x in uninit_groups), 2 + RSVD_GDT, SB_OVERHEAD, len(META), journal_blocks))
if not F["INODE"]:
    n_dir = sum(1 for ino in alloc if (modes.get(ino, 0) & 0xF000) == 0x4000)
    n_file = sum(1 for ino in alloc if (modes.get(ino, 0) & 0xF000) == 0x8000)
    n_zero = sum(1 for ino in alloc if modes.get(ino, 0) == 0)
    OKM["INODE"] = ("p2 inode 位图 ↔ inode 表自洽：已分配 %d 个（%s）—— %d/%d 校验和吻合（%d 个保留 inode 高 16 位为 0、低 16 位吻合）、mode/links/dtime 正常；"
                    "%d 个目录 nlink == 2 + 子目录数（根 5 / 其余 2）、dirent 目标全部是已分配 inode、无悬空目录项、无孤立 inode；"
                    "%d 个 extent inode 有序无重叠且在 EOF 内、i_blocks == (数据 + 索引) × 8；inode 7 resize：双间接块 %d → 块 2..288 → %d 个备份组各 %d 保留 GDT（%d 块全命中）、i_blocks %d 块；"
                    "inode 8 journal：64 MiB / 16,384 块连续，JBD2 magic 0xC03B3998 · blocktype 4 · blocksize 4096 · maxlen 16384 · s_start=0（干净）、s_errno=0 · s_nr_users=1 · s_uuid == fs UUID；s_jnl_blocks 备份一致"
                    % (len(alloc), ("%d..%d" % (min(alloc), max(alloc))) if alloc else "无", len(alloc), len(alloc), n_zero,
                       n_dir, extent_ino_n, resize_dind if resize_dind is not None else -1, len(BACKUPS), RSVD_GDT, len(BACKUPS) * RSVD_GDT,
                       (1 + len(SPARSE) * RSVD_GDT) * (S // 512)))

finish()
PY
while IFS=$'\t' read -r kind msg; do
    case "$kind" in
        FAIL) bad "$msg" ;;
        OK) ok "$msg" ;;
    esac
done < "$EXT4BASE_REPORT"

# ---- 确定性时间戳基线（D1116）----
# 正式镜像按 SOURCE_DATE_EPOCH=1798156800（2026-12-25T00:00:00Z）可复现构建：ESP 的 FAT 目录项时间由
# normalize-fat-times.py 定型，p2 的在用 inode 时间由 normalize-ext4-times.py 定型；上面所有检查都不看
# 任何时间戳——重建漏设 SOURCE_DATE_EPOCH、或构建后被 touch 再重打包（内容与结构全同、仅时间戳漂移）的
# 镜像旧版全绿放行。本段直读 ESP 的 FAT32 区（按 efi.img 模板几何）与 $TMP/p2.ext4（按 mke2fs 定型几何），
# 两类：ESP FAT 在用 8.3 目录项时间戳 / p2 在用 inode 四时间与 *_extra（只读）。
TSBASE_REPORT="$TMP/timestamp-baseline.report"
python3 - "$IMAGE" "$P1_OFF" "$RELEASE_DIR/efi.img" "$TMP/p2.ext4" "$TSBASE_REPORT" <<'PY' || die "确定性时间戳基线核对脚本失败"
#!/usr/bin/env python3
# D1116 确定性时间戳基线：内嵌 python 只读核对（argv: image p1_off efi.img p2.ext4 report）
# 输出 FAIL/OK/SUMMARY 行，由外层 bash 逐行 bad/ok
import os
import struct
import sys
import time

img_path, p1_off_s, efimg_path, p2_path, out_path = sys.argv[1:6]
P1_OFF = int(p1_off_s)
PIN_EPOCH = 1798156800      # 2026-12-25T00:00:00Z（构建时 SOURCE_DATE_EPOCH）
PIN_STAMP = "2026-12-25T00:00:00Z"

_t = time.gmtime(PIN_EPOCH)
FDATE = ((_t.tm_year - 1980) << 9) | (_t.tm_mon << 5) | _t.tm_mday
FTIME = (_t.tm_hour << 11) | (_t.tm_min << 5) | ((_t.tm_sec - _t.tm_sec % 2) >> 1)

u16 = lambda b, o: struct.unpack_from("<H", b, o)[0]
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]

fat_bad, ext_bad = [], []
fat_stats = {"slots": 0, "files": 0, "dirs": 0, "dot": 0, "vol": 0}
ext_stats = {"n": 0, "reserved": 0, "groups": 0}

# ---------------- ESP FAT32：在用 8.3 目录项时间戳 == normalize-fat-times.py 定型值 ----------------
slots = []
try:
    with open(efimg_path, "rb") as f:
        tpl = f.read(512)
    bps, spc = u16(tpl, 11), tpl[13]
    rsvd, nfats = u16(tpl, 14), tpl[16]
    fatsz, tot = u32(tpl, 36), u32(tpl, 32)
    rootclus = u32(tpl, 44)
    with open(img_path, "rb") as f:
        f.seek(P1_OFF)
        fs = f.read(tot * bps)
    fat_off = rsvd * bps
    data_off = (rsvd + nfats * fatsz) * bps
    csize = spc * bps
    ncl = (tot - data_off // bps) // spc

    def fat_next(c):
        v = u32(fs, fat_off + c * 4) & 0x0FFFFFFF
        return None if v >= 0x0FFFFFF8 else v

    def fat_chain(start):
        out, c, seen = [], start, set()
        while c is not None and c not in seen and 2 <= c < ncl + 2:
            seen.add(c)
            out.append(c)
            c = fat_next(c)
        return out

    queue, seen_dirs = [rootclus], set()
    while queue:
        st = queue.pop(0)
        if st in seen_dirs:
            continue
        seen_dirs.add(st)
        for c in fat_chain(st):
            o = data_off + (c - 2) * csize
            blk = fs[o:o + csize]
            pos = 0
            while pos + 32 <= len(blk):
                e = blk[pos:pos + 32]
                if e[0] == 0x00:
                    break
                if e[0] == 0xE5:
                    pos += 32
                    continue
                if e[11] == 0x0F:
                    pos += 32
                    continue
                slots.append(e)
                if (e[11] & 0x10) and e[0:11] not in (b".          ", b"..         "):
                    cl = u16(e, 26) | ((u16(e, 20) & 0x0FFF) << 16)
                    if cl >= 2:
                        queue.append(cl)
                pos += 32
except Exception as exc:
    fat_bad.append("ESP FAT 区读不出/解析失败（BPB 或 p1 区异常）：%s" % exc)


def short_name(e):
    nm = e[0:11]
    if nm in (b".          ", b"..         "):
        return nm.decode("latin1").rstrip()
    if e[11] & 0x08:
        return nm.decode("latin1").rstrip()
    b = e[0:8].decode("latin1").rstrip()
    x = e[8:11].decode("latin1").rstrip()
    return b + ("." + x if x else "")


for idx, e in enumerate(slots):
    nm, attr = e[0:11], e[11]
    if nm in (b".          ", b"..         "):
        fat_stats["dot"] += 1
    elif attr & 0x08:
        fat_stats["vol"] += 1
    elif attr & 0x10:
        fat_stats["dirs"] += 1
    else:
        fat_stats["files"] += 1
    fat_stats["slots"] += 1
    tenth = e[13]
    ct, cd, ad, wt, wd = u16(e, 14), u16(e, 16), u16(e, 18), u16(e, 22), u16(e, 24)
    if tenth != 0 or ct != FTIME or cd != FDATE or ad != FDATE or wt != FTIME or wd != FDATE:
        if len(fat_bad) < 12:
            fat_bad.append(
                "ESP FAT 目录项 %s（第 %d 个在用 8.3 槽）时间戳偏离定型值：创建 0x%04X 0x%04X / 访问 0x%04X / 写 0x%04X 0x%04X / tenth=%d，"
                "期望 创建 0x%04X 0x%04X / 访问 0x%04X / 写 0x%04X 0x%04X / tenth=0（SOURCE_DATE_EPOCH=%d → %s，normalize-fat-times.py 定型值）"
                % (short_name(e), idx + 1, ct, cd, ad, wt, wd, tenth, FTIME, FDATE, FDATE, FTIME, FDATE, PIN_EPOCH, PIN_STAMP))

# ---------------- p2 ext4：在用 inode 的 atime/ctime/mtime/crtime == PIN_EPOCH 且 *_extra == 0 ----------------
S, BPG, IPG, ISIZE = 4096, 32768, 8192, 256
try:
    BLOCKS = os.path.getsize(p2_path) // S
    NG = (BLOCKS + BPG - 1) // BPG
    with open(p2_path, "rb") as f:
        f.seek(4096)
        gdt = f.read(NG * 64)
        for g in range(NG):
            d = gdt[g * 64:(g + 1) * 64]
            if len(d) < 64:
                break
            ib = u32(d, 4) | (u32(d, 0x24) << 32)
            it = u32(d, 8) | (u32(d, 0x28) << 32)
            fl = u16(d, 0x12)
            if fl & 0x1:
                continue        # INODE_UNINIT 组：inode 表未初始化，位图视为全 0
            ext_stats["groups"] += 1
            f.seek(ib * S)
            bm = f.read(IPG // 8)
            for i in range(IPG):
                if not ((bm[i >> 3] >> (i & 7)) & 1):
                    continue
                ino = g * IPG + i + 1
                f.seek(it * S + i * ISIZE)
                x = f.read(ISIZE)
                if len(x) < 0x98:
                    if len(ext_bad) < 12:
                        ext_bad.append("p2 inode %d 读不出（inode 表被截断，只读到 %d B）" % (ino, len(x)))
                    continue
                mode = u16(x, 0)
                at, ct, mt, crt = u32(x, 0x08), u32(x, 0x0C), u32(x, 0x10), u32(x, 0x90)
                ax, cx, mx, rx = u32(x, 0x8C), u32(x, 0x84), u32(x, 0x88), u32(x, 0x94)
                ext_stats["n"] += 1
                if mode == 0:
                    ext_stats["reserved"] += 1
                if not (at == PIN_EPOCH and ct == PIN_EPOCH and mt == PIN_EPOCH and crt == PIN_EPOCH
                        and ax == 0 and cx == 0 and mx == 0 and rx == 0):
                    if len(ext_bad) < 12:
                        ext_bad.append(
                            "p2 inode %d（mode=0%o）时间戳偏离定型值：atime=%d(extra=%d) ctime=%d(extra=%d) mtime=%d(extra=%d) crtime=%d(extra=%d) —— "
                            "期望四者 == %d（%s）且 *_extra == 0（normalize-ext4-times.py 定型值）"
                            % (ino, mode, at, ax, ct, cx, mt, mx, crt, rx, PIN_EPOCH, PIN_STAMP))
except Exception as exc:
    ext_bad.append("p2.ext4 读不出/解析失败：%s" % exc)

lines, nfail, nok = [], 0, 0
for m in fat_bad[:12]:
    lines.append("FAIL\t" + m)
    nfail += 1
for m in ext_bad[:12]:
    lines.append("FAIL\t" + m)
    nfail += 1
if not fat_bad and fat_stats["slots"] > 0:
    lines.append("OK\tESP FAT 目录项时间戳 == 定型值：%d 个在用 8.3 槽（文件 %d / 目录 %d / \".\" 与 \"..\" %d / 卷标 %d）创建 0x%04X 0x%04X、访问 0x%04X、写 0x%04X 0x%04X、tenth=0 —— SOURCE_DATE_EPOCH=%d → %s，与 normalize-fat-times.py 定型值逐字段一致"
                 % (fat_stats["slots"], fat_stats["files"], fat_stats["dirs"], fat_stats["dot"], fat_stats["vol"],
                    FTIME, FDATE, FDATE, FTIME, FDATE, PIN_EPOCH, PIN_STAMP))
    nok += 1
if not ext_bad and ext_stats["n"] > 0:
    lines.append("OK\tp2 inode 时间戳 == 定型值：全部 %d 个在用 inode（%d 个已初始化组分扫，含 %d 个保留 inode）i_atime / i_ctime / i_mtime / i_crtime == %d（%s）且 4 个 *_extra == 0 —— normalize-ext4-times.py 已定型"
                 % (ext_stats["n"], ext_stats["groups"], ext_stats["reserved"], PIN_EPOCH, PIN_STAMP))
    nok += 1
lines.append("SUMMARY\t%d\t%d" % (nfail, nok))
with open(out_path, "w", encoding="utf-8") as fo:
    fo.write("\n".join(lines) + "\n")
PY
while IFS=$'\t' read -r kind msg; do
    case "$kind" in
        FAIL) bad "$msg" ;;
        OK) ok "$msg" ;;
    esac
done < "$TSBASE_REPORT"

# ---- p2 零残留基线（D1117）----
# 上面所有检查只读「被引用的块 / 在用 inode」，从不看未分配空间：空闲块、journal 正文块、inode 表未用槽、
# 文件末块 i_size 之后的尾隙、目录块里的零 inode 空槽与名字填充。复用旧盘/旧稀疏文件、mke2fs 未清零块尾、
# 或构建后往未分配区写数据（结构/内容/时间戳全不变）的镜像旧版全绿放行。本段直读 $TMP/p2.ext4 按 mke2fs
# 定型几何核对 4 类：FREE / JOURNAL / ITABLE / SLACK 逐字节全零（只读）。
ZRESID_REPORT="$TMP/p2-zero-residue.report"
python3 - "$TMP/p2.ext4" "$P2_BYTES" "$ZRESID_REPORT" <<'PY' || die "p2 零残留基线核对脚本失败"
#!/usr/bin/env python3
# D1117 p2 零残留基线：内嵌 python 只读核对（argv: p2.ext4 p2_bytes report）
# 输出 FAIL/OK/SUMMARY 行，由外层 bash 逐行 bad/ok
import mmap
import os
import struct
import sys

p2_path, p2_bytes_s, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
p2_bytes = int(p2_bytes_s)

S = 4096            # 块大小
BPG = 32768         # 每组块数
IPG = 8192          # 每组 inode 数
ISIZE = 256         # inode 大小
DSIZE = 64          # 组描述符大小
BLOCKS = p2_bytes // S
NGROUPS = (BLOCKS + BPG - 1) // BPG
ITBL = IPG * ISIZE // S
RSVD_GDT = 287      # s_reserved_gdt_blocks

u16 = lambda b, o: struct.unpack_from("<H", b, o)[0]
u32 = lambda b, o: struct.unpack_from("<I", b, o)[0]

ZERO = b"\0" * S
F = {"FREE": [], "JOURNAL": [], "ITABLE": [], "SLACK": []}
OKM = {}
ST = {"used": 0, "free": 0, "free_init": 0, "free_uninit": 0, "jnl": 0, "jstart": -1,
      "un_slots": 0, "iun_g": 0, "iun_blk": 0, "ftail_n": 0, "ftail_b": 0, "faligned": 0,
      "ftail_inos": [], "faligned_inos": [], "dirblk": 0, "dirempty": 0, "dirlive": 0, "dirpad": 0}


def add(cat, msg):
    if len(F[cat]) < 12:
        F[cat].append(msg)


def finish():
    lines, nfail = [], 0
    for k in ("FREE", "JOURNAL", "ITABLE", "SLACK"):
        for m in F[k]:
            lines.append("FAIL\t" + m)
            nfail += 1
        if k in OKM:
            lines.append("OK\t" + OKM[k])
    lines.append("SUMMARY\t%d\t%d" % (nfail, len(OKM)))
    with open(out_path, "w", encoding="utf-8") as fo:
        fo.write("\n".join(lines) + "\n")


def is_sparse(g):
    # sparse_super：组 0、1 与 3/5/7 的幂次组写超级块备份
    if g in (0, 1):
        return True
    for base in (3, 5, 7):
        p = base
        while p < g:
            p *= base
        if p == g:
            return True
    return False


def nz_count(buf):
    # 返回 (非零字节数, 首个非零偏移)
    n, first = 0, -1
    for i, x in enumerate(buf):
        if x:
            n += 1
            if first < 0:
                first = i
    return n, first


if os.path.getsize(p2_path) != p2_bytes:
    add("FREE", "p2.ext4 文件大小 %d ≠ P2_BYTES %d —— 无法做零残留核对" % (os.path.getsize(p2_path), p2_bytes))
    finish()
    sys.exit(0)

fh = open(p2_path, "rb")
mm = mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ)

gdt = mm[S:S + NGROUPS * DSIZE]
gds = []
for g in range(NGROUPS):
    d = gdt[g * DSIZE:(g + 1) * DSIZE]
    gds.append(dict(bb=u32(d, 0) | (u32(d, 0x20) << 32), ib=u32(d, 4) | (u32(d, 0x24) << 32),
                    it=u32(d, 8) | (u32(d, 0x28) << 32), fl=u16(d, 0x12)))


def rd(off, n):
    b = mm[off:off + n]
    return b if len(b) == n else b + b"\0" * (n - len(b))


def blk(n):
    if n < 0 or n >= BLOCKS:
        return ZERO
    return mm[n * S:(n + 1) * S]


def inode_bytes(ino):
    g, idx = (ino - 1) // IPG, (ino - 1) % IPG
    return rd(gds[g]["it"] * S + idx * ISIZE, ISIZE)


def walk_extents(x, ino):
    exts, tree = [], []
    ih = x[0x28:0x64]
    if u16(ih, 0) != 0xF30A:
        return exts, tree

    def rec(buf, off, where):
        if len(buf) < off + 12:
            return
        magic, ent, mxx, dd = u16(buf, off), u16(buf, off + 2), u16(buf, off + 4), u16(buf, off + 6)
        if magic != 0xF30A or ent > mxx:
            return
        for i in range(ent):
            o = off + 12 + i * 12
            if dd == 0:
                el = u16(buf, o + 4)
                unw = el > 32768
                if unw:
                    el -= 32768
                st = (u16(buf, o + 6) << 32) | u32(buf, o + 8)
                exts.append((u32(buf, o), el, st, unw))
            else:
                lb = u32(buf, o + 4) | (u16(buf, o + 8) << 32)
                if 1 <= lb < BLOCKS:
                    tree.append(lb)
                    rec(blk(lb), 0, "%s 索引块" % where)

    rec(ih, 0, "inode %d" % ino)
    return exts, tree


# ---------------- 引用块集合（与 EXT4BASE 的 BITMAP 段同口径）与在用 inode ----------------
alloc = []
for g in range(NGROUPS):
    if gds[g]["fl"] & 0x1:
        continue        # INODE_UNINIT 组：inode 位图未初始化，无在用 inode
    ibm = blk(gds[g]["ib"])
    for i in range(IPG):
        if (ibm[i >> 3] >> (i & 7)) & 1:
            alloc.append(g * IPG + i + 1)

used = set()
for g in range(NGROUPS):
    if is_sparse(g):
        base = g * BPG
        used.add(base)
        used.add(base + 1)
        used.update(range(base + 2, base + 2 + RSVD_GDT))
for g in range(NGROUPS):
    G = gds[g]
    used.add(G["bb"])
    used.add(G["ib"])
    used.update(range(G["it"], G["it"] + ITBL))
used = set(b for b in used if 0 <= b < BLOCKS)

exts_by_ino = {}
for ino in alloc:
    x = inode_bytes(ino)
    mode, flags = u16(x, 0), u32(x, 0x20)
    if ino == 7:
        dind = u32(x, 0x5C)     # i_block[13]：resize inode 的双间接块
        if 0 < dind < BLOCKS:
            used.add(dind)
        continue
    if ino == 8:
        exts8, tree8 = walk_extents(x, 8)
        exts_by_ino[8] = exts8
        for tb in tree8:
            used.add(tb)
        for eb, el, st, unw in exts8:
            used.update(range(st, min(st + el, BLOCKS)))
        continue
    if mode == 0:
        continue
    if flags & 0x80000:
        exts, tree = walk_extents(x, ino)
        exts_by_ino[ino] = exts
        for tb in tree:
            used.add(tb)
        for eb, el, st, unw in exts:
            used.update(range(st, min(st + el, BLOCKS)))
    acl = u32(x, 0x68) | (u16(x, 0x76) << 32)
    if 0 < acl < BLOCKS:
        used.add(acl)

# ---------------- FREE：空闲块（未分配空间）逐块全零 ----------------
ST["used"] = len(used)
for b in range(BLOCKS):
    if b in used:
        continue
    ST["free"] += 1
    g = b // BPG
    uflag = gds[g]["fl"] & 0x2
    if uflag:
        ST["free_uninit"] += 1
    else:
        ST["free_init"] += 1
    if mm[b * S:(b + 1) * S] != ZERO:
        nz, first = nz_count(mm[b * S:(b + 1) * S])
        add("FREE", "p2 空闲块 %d（组 %d，%s）非零：%d 字节非零（首偏移 +%d = 0x%02X）—— 未分配空间残留旧数据（未清零）"
            % (b, g, "BLOCK_UNINIT 组" if uflag else "已初始化位图组", nz, first, mm[b * S + first]))

# ---------------- JOURNAL：journal 正文块 1..16383 全零 ----------------
JEXT = 16384
exts8 = exts_by_ino.get(8)
if (not exts8 or len(exts8) != 1 or exts8[0][0] != 0 or exts8[0][1] != JEXT or exts8[0][3]):
    add("JOURNAL", "p2 journal（inode 8）布局不符合零残留基线：extent 数=%d 摘要=%s（期望逻辑 0..16383 单 extent、%d 块）"
        % (len(exts8 or []), [(e[0], e[1], e[3]) for e in (exts8 or [])][:4], JEXT))
else:
    jstart = exts8[0][2]
    ST["jstart"] = jstart
    if jstart + JEXT > BLOCKS:
        add("JOURNAL", "p2 journal 起始块 %d + %d 块越界（≥ %d）" % (jstart, JEXT, BLOCKS))
    else:
        for k in range(1, JEXT):
            off = (jstart + k) * S
            if mm[off:off + S] != ZERO:
                nz, first = nz_count(mm[off:off + S])
                ST["jnl"] += 1
                add("JOURNAL", "p2 journal 正文块 %d（journal 内第 %d 块，物理块 %d）非零：%d 字节非零（首偏移 +%d = 0x%02X）—— 日志正文残留旧事务数据"
                    % (k, k, jstart + k, nz, first, mm[off + first]))

# ---------------- ITABLE：inode 表未用槽全零 ----------------
for g in range(NGROUPS):
    G = gds[g]
    if G["fl"] & 0x1:
        ST["iun_g"] += 1
        for k in range(ITBL):
            b = G["it"] + k
            if blk(b) != ZERO:
                off = b * S
                nz, first = nz_count(mm[off:off + S])
                add("ITABLE", "p2 INODE_UNINIT 组 %d 的 inode 表块 %d（组内第 %d/%d 块）非零：%d 字节非零（首偏移 +%d = 0x%02X）—— 未初始化 inode 表残留旧数据"
                    % (g, b, k + 1, ITBL, nz, first, mm[off + first]))
        ST["iun_blk"] += ITBL
    else:
        ibm = blk(G["ib"])
        for i in range(IPG):
            if (ibm[i >> 3] >> (i & 7)) & 1:
                continue
            ino = g * IPG + i + 1
            slot = rd(G["it"] * S + i * ISIZE, ISIZE)
            ST["un_slots"] += 1
            if slot != b"\0" * ISIZE:
                nz, first = nz_count(slot)
                add("ITABLE", "p2 inode 表未用槽（组 %d inode %d，槽 #%d/%d）非零：%d/256 字节非零（首偏移 +%d = 0x%02X）—— 未分配 inode 槽残留旧 inode 数据"
                    % (g, ino, i + 1, IPG, nz, first, slot[first]))


# ---------------- SLACK：文件末块 i_size 之后尾隙 + 目录块空槽/名字填充全零 ----------------
def find_phys(exts, lb):
    for eb, el, st, unw in exts:
        if eb <= lb < eb + el:
            return st + (lb - eb)
    return None


for ino in alloc:
    x = inode_bytes(ino)
    mode, flags = u16(x, 0), u32(x, 0x20)
    size = u32(x, 4) | (u32(x, 0x6C) << 32)
    if ino in (7, 8) or mode == 0 or not (flags & 0x80000):
        continue
    ft = mode & 0xF000
    exts = exts_by_ino.get(ino, [])
    if ft == 0x8000:
        rem = size % S
        if rem == 0:
            ST["faligned"] += 1
            ST["faligned_inos"].append(ino)
            continue
        lb = size // S
        pb = find_phys(exts, lb)
        if pb is None or pb >= BLOCKS:
            add("SLACK", "p2 文件 inode %d 末块（逻辑块 %d）找不到 extent 映射 —— 无法核对尾隙" % (ino, lb))
            continue
        ST["ftail_n"] += 1
        ST["ftail_b"] += S - rem
        ST["ftail_inos"].append(ino)
        tail = mm[pb * S + rem:pb * S + S]
        if tail != b"\0" * (S - rem):
            nz, first = nz_count(tail)
            add("SLACK", "p2 文件 inode %d（i_size=%d，末块 %d）尾隙非零：i_size 之后 %d B 中有 %d 字节非零（首偏移 +%d = 0x%02X）—— 块尾残留旧数据"
                % (ino, size, pb, S - rem, nz, first, tail[first]))
    elif ft == 0x4000:
        for eb, el, st, unw in exts:
            for k in range(el):
                b = st + k
                bl = blk(b)
                ST["dirblk"] += 1
                pos, trail = 0, 0
                while pos < S:
                    e_ino, rl, nl, ftt = struct.unpack_from("<IHBB", bl, pos)
                    if pos == S - 12 and e_ino == 0 and rl == 12 and nl == 0 and ftt == 0xDE:
                        trail = 1
                        break
                    if rl < 8 or rl % 4 or pos + rl > S:
                        break
                    if e_ino == 0:
                        ST["dirempty"] += 1
                        payload = bl[pos + 8:pos + rl]
                        if nl != 0 or ftt != 0:
                            add("SLACK", "p2 目录 inode %d 块 %d 偏移 %d 空槽（ino=0）name_len=%d file_type=%d，期望 0/0 —— 目录空槽结构异常" % (ino, b, pos, nl, ftt))
                        elif payload != b"\0" * len(payload):
                            nz, first = nz_count(payload)
                            add("SLACK", "p2 目录 inode %d 块 %d 空槽（ino=0，rec_len=%d）负载非零：%d 字节（首偏移 +%d = 0x%02X）—— 目录块空槽残留旧数据"
                                % (ino, b, rl, nz, pos + 8 + first, payload[first]))
                        ST["dirpad"] += len(payload)
                    else:
                        ST["dirlive"] += 1
                        if nl > rl - 8:
                            add("SLACK", "p2 目录 inode %d 块 %d 偏移 %d 目录项 name_len=%d > rec_len−8=%d —— 目录项结构异常" % (ino, b, pos, nl, rl - 8))
                        else:
                            pad = bl[pos + 8 + nl:pos + rl]
                            if pad != b"\0" * len(pad):
                                nz, first = nz_count(pad)
                                add("SLACK", "p2 目录 inode %d 块 %d 偏移 %d 目录项（ino %d，name=%r）名字后填充非零：%d 字节（首偏移 +%d = 0x%02X）—— 目录块填充残留旧数据"
                                    % (ino, b, pos, e_ino, bl[pos + 8:pos + 8 + nl][:24], nz, pos + 8 + nl + first, pad[first]))
                            ST["dirpad"] += len(pad)
                    pos += rl
                if not trail:
                    add("SLACK", "p2 目录 inode %d 块 %d 末尾 12 B tail（ino=0/rec_len=12/name_len=0/file_type=0xDE）缺失或结构异常 —— 目录块尾未按定型格式收口" % (ino, b))

# ---------------- OK 文案 ----------------
if not F["FREE"]:
    OKM["FREE"] = ("p2 空闲空间全零（零残留基线）：%d 个空闲块（= %d 块 − 已用 %d 块：已初始化位图组 %d + BLOCK_UNINIT 组 %d）逐块 4096 B、共 %d B（%.3f GiB）全零 —— 未分配块无旧文件/旧载荷残留"
                   % (ST["free"], BLOCKS, ST["used"], ST["free_init"], ST["free_uninit"], ST["free"] * S, ST["free"] * S / 1024.0 ** 3))
if not F["JOURNAL"]:
    OKM["JOURNAL"] = ("p2 journal 数据区全零：inode 8 日志 %d 块（起始块 %d）中除块 0（JBD2 超级块，D1115 已核）外其余 %d 块（%d B = 64 MiB − 4 KiB）逐块 4096 B 全零 —— 无旧事务/日志正文残留"
                      % (JEXT, ST["jstart"], JEXT - 1, (JEXT - 1) * S))
if not F["ITABLE"]:
    OKM["ITABLE"] = ("p2 inode 表未用槽全零：已初始化 inode 位图下未分配的 %d 个 inode 槽（每槽 %d B，共 %d B）+ %d 个 INODE_UNINIT 组的 inode 表 %d 块（%d 块/组 × %d，共 %d B = %d MiB）逐字节全零 —— 未分配 inode 槽/未初始化 inode 表无旧 inode 残留"
                     % (ST["un_slots"], ISIZE, ST["un_slots"] * ISIZE, ST["iun_g"], ST["iun_blk"], ITBL, ST["iun_g"],
                        ST["iun_blk"] * S, ST["iun_blk"] * S // (1024 * 1024)))
if not F["SLACK"]:
    OKM["SLACK"] = ("p2 块尾与目录空字节全零：%d 个非整块文件（inode %s）末块 i_size 之后共 %d B 尾隙全零（另 %d 个文件 inode %s i_size 为 4096 整数倍无尾隙）；"
                    "%d 个目录块（inode 2/11/13/20）中 %d 个零 inode 空槽负载 + %d 个在用目录项名字后填充共 %d B 全零、每块末 12 B tail 结构正确 —— 无块尾/目录残余"
                    % (ST["ftail_n"], "/".join(str(x) for x in ST["ftail_inos"]), ST["ftail_b"], ST["faligned"],
                       "/".join(str(x) for x in ST["faligned_inos"]), ST["dirblk"], ST["dirempty"], ST["dirlive"], ST["dirpad"]))

finish()
PY
while IFS=$'\t' read -r kind msg; do
    case "$kind" in
        FAIL) bad "$msg" ;;
        OK) ok "$msg" ;;
    esac
done < "$ZRESID_REPORT"

if [ "$FSCK" = 1 ]; then
    if FSCK_OUT=$(e2fsck -fn "$TMP/p2.ext4" 2>&1); then
        ok "p2 e2fsck -fn 干净"
    else
        bad "p2 e2fsck -fn 未通过：$(printf '%s\n' "$FSCK_OUT" | tail -2 | tr '\n' ' ')"
    fi
fi

printf '== check-install-usb-image: %d OK, %d FAIL ==\n' "$OK_N" "$FAIL_N"
[ "$FAIL_N" -eq 0 ]