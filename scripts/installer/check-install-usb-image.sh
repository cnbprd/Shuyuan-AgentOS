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