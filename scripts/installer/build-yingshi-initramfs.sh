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

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

arg_fail() {
  echo "用法: bash scripts/installer/build-yingshi-initramfs.sh" >&2
  echo "ERROR: $*" >&2
  exit 2
}

if [[ $# -gt 0 ]]; then
  arg_fail "不接受位置参数（请通过 RELEASE_DIR/OUT_DIR/OUT/OH_ROOT 等环境变量配置）"
fi

for tool in realpath sha256sum gzip cpio find python3 awk; do
  command -v "$tool" >/dev/null 2>&1 || fail "缺少依赖工具: $tool"
done

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd -P)"

has_newline() {
  case "$1" in
    *$'\n'*|*$'\r'*) return 0 ;;
  esac
  return 1
}

env_path() {
  local name="$1" def="$2" val
  if [[ -v "$name" ]]; then
    val="${!name}"
    if [[ -z "$val" ]]; then
      fail "$name 不能为空"
    fi
  else
    val="$def"
  fi
  if has_newline "$val"; then
    fail "$name 不得包含换行"
  fi
  realpath -m -s -- "$val" || fail "无法解析 $name 路径: $val"
}

RELEASE_DIR="$(env_path RELEASE_DIR "$REPO_ROOT/release/7a2000-stage1-boot-20261216-p0fix")"
if [[ -L "$RELEASE_DIR" ]]; then
  fail "RELEASE_DIR 是符号链接，拒绝读取: $RELEASE_DIR"
fi
if [[ ! -d "$RELEASE_DIR" ]]; then
  fail "RELEASE_DIR 不存在或不是目录: $RELEASE_DIR"
fi
RELEASE_DIR="$(cd -- "$RELEASE_DIR" && pwd -P)"

OH_ROOT="$(env_path OH_ROOT "/root/oh")"
KERNEL_OUT="$(env_path KERNEL_OUT "$OH_ROOT/out/kernel/OBJ-7a2000-boot/linux-6.6")"
SYSTEM_DIR="$(env_path SYSTEM_DIR "$OH_ROOT/out/ls3a5000/packages/phone/system")"
if [[ -L "$KERNEL_OUT" || ! -d "$KERNEL_OUT" ]]; then
  fail "KERNEL_OUT 不存在、不是目录或为符号链接: $KERNEL_OUT"
fi
KERNEL_OUT="$(cd -- "$KERNEL_OUT" && pwd -P)"
if [[ -L "$SYSTEM_DIR" || ! -d "$SYSTEM_DIR" ]]; then
  fail "SYSTEM_DIR 不存在、不是目录或为符号链接: $SYSTEM_DIR"
fi
SYSTEM_DIR="$(cd -- "$SYSTEM_DIR" && pwd -P)"
KVER=6.6.76

require_regular_nonempty() {
  local p="$1" desc="$2"
  if [[ -L "$p" ]]; then
    fail "$desc 是符号链接，拒绝使用: $p"
  fi
  if [[ ! -e "$p" ]]; then
    fail "缺少$desc: $p"
  fi
  if [[ ! -f "$p" ]]; then
    fail "$desc 不是普通文件: $p"
  fi
  if [[ ! -s "$p" ]]; then
    fail "$desc 为空: $p"
  fi
}

RAMDISK="$RELEASE_DIR/ramdisk.img"
PART_CFG="$RELEASE_DIR/flash_tool/partition_config.json"
FLASH_TOOL_DIR="$RELEASE_DIR/flash_tool"
if [[ -L "$FLASH_TOOL_DIR" || ! -d "$FLASH_TOOL_DIR" ]]; then
  fail "flash_tool 目录不存在、不是目录或为符号链接: $FLASH_TOOL_DIR"
fi
INIT_SRC="$SCRIPT_DIR/init.sh"
SYGPT_SRC="$SCRIPT_DIR/sy-gpt.c"
SYREBOOT_SRC="$SCRIPT_DIR/sy-reboot.c"
SYEFI_SRC="$SCRIPT_DIR/sy-efi-grub.c"
SYUI_SRC="$SCRIPT_DIR/ui/sy-yingshi-ui.c"
SYUI_FONT_H="$SCRIPT_DIR/ui/sy-yingshi-font.h"
require_regular_nonempty "$RAMDISK" "基础 ramdisk"
require_regular_nonempty "$PART_CFG" "partition_config.json"
require_regular_nonempty "$INIT_SRC" "init.sh"
require_regular_nonempty "$SYGPT_SRC" "sy-gpt.c"
require_regular_nonempty "$SYREBOOT_SRC" "sy-reboot.c"
require_regular_nonempty "$SYEFI_SRC" "sy-efi-grub.c"
require_regular_nonempty "$SYUI_SRC" "sy-yingshi-ui.c"
require_regular_nonempty "$SYUI_FONT_H" "sy-yingshi-font.h（请先运行 ui/gen_font_atlas.py 生成）"

GCC="${CROSS_COMPILE:-$OH_ROOT/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-}gcc"
if has_newline "$GCC"; then
  fail "CROSS_COMPILE 路径不得包含换行"
fi
if [[ ! -x "$GCC" ]]; then
  fail "缺少可执行交叉编译器: $GCC"
fi

TOOL_A="$SYSTEM_DIR/bin/mke2fs"
TOOL_B="$SYSTEM_DIR/bin/e2fsck"
require_regular_nonempty "$TOOL_A" "e2fsprogs 工具"
require_regular_nonempty "$TOOL_B" "e2fsprogs 工具"

EXT2_LIBS=(libext2_com_err.z.so libext2_e2p.z.so libext2_misc.z.so libext2_quota.z.so libext2_uuid.z.so libext2fs.z.so libext2_blkid.z.so)
CHIPSET_LIBS=(libcrypto_openssl.z.so libselinux.z.so libpcre2.z.so)
LIB_SRC_DIRS=()
for lib in "${EXT2_LIBS[@]}"; do
  src="$SYSTEM_DIR/lib64/$lib"
  if [[ ! -f "$src" ]]; then
    src="$SYSTEM_DIR/lib64/platformsdk/$lib"
  fi
  require_regular_nonempty "$src" "依赖库 $lib"
  LIB_SRC_DIRS+=("$lib|$src")
done
for lib in "${CHIPSET_LIBS[@]}"; do
  src="$SYSTEM_DIR/lib64/chipset-pub-sdk/$lib"
  require_regular_nonempty "$src" "依赖库 $lib"
  LIB_SRC_DIRS+=("$lib|$src")
done

MODULE_SPECS=(
  "drivers/scsi/sd_mod.ko"
  "drivers/usb/storage/usb-storage.ko"
  "drivers/usb/storage/uas.ko"
  "fs/fat/fat.ko"
  "fs/fat/vfat.ko"
)
PROTECTED_INPUTS=("$RAMDISK" "$PART_CFG" "$INIT_SRC" "$SYGPT_SRC" "$SYREBOOT_SRC" "$SYUI_SRC" "$SYUI_FONT_H" "$TOOL_A" "$TOOL_B")
for item in "${LIB_SRC_DIRS[@]}"; do
  PROTECTED_INPUTS+=("${item#*|}")
done
for spec in "${MODULE_SPECS[@]}"; do
  ko="$KERNEL_OUT/$spec"
  if [[ -L "$ko" ]]; then
    fail "内核模块是符号链接，拒绝使用: $ko"
  fi
  if [[ -e "$ko" ]]; then
    require_regular_nonempty "$ko" "内核模块"
    PROTECTED_INPUTS+=("$ko")
  fi
done
if [[ -e "$SYSTEM_DIR/lib64/libc.so" || -L "$SYSTEM_DIR/lib64/libc.so" ]]; then
  if [[ -f "$SYSTEM_DIR/lib64/libc.so" ]]; then
    PROTECTED_INPUTS+=("$SYSTEM_DIR/lib64/libc.so")
  fi
fi

OUT_DIR="$(env_path OUT_DIR "$REPO_ROOT/release/installer")"
if [[ -L "$OUT_DIR" ]]; then
  fail "OUT_DIR 是符号链接，拒绝写入: $OUT_DIR"
fi
if [[ -e "$OUT_DIR" && ! -d "$OUT_DIR" ]]; then
  fail "OUT_DIR 存在但不是目录: $OUT_DIR"
fi
mkdir -p -- "$OUT_DIR" || fail "无法创建 OUT_DIR: $OUT_DIR"
OUT_DIR="$(cd -- "$OUT_DIR" && pwd -P)"

if [[ -v OUT ]]; then
  OUT="$(env_path OUT "$OUT_DIR/install-yingshi.img")"
else
  OUT="$(realpath -m -s -- "$OUT_DIR/install-yingshi.img")"
fi
if [[ -L "$OUT" ]]; then
  fail "OUT 是符号链接，拒绝覆盖: $OUT"
fi
if [[ -e "$OUT" && ! -f "$OUT" ]]; then
  fail "OUT 存在但不是普通文件: $OUT"
fi
OUT_PARENT="$(dirname -- "$OUT")"
OUT_BASE="$(basename -- "$OUT")"
if [[ -z "$OUT_BASE" || "$OUT_BASE" == "." || "$OUT_BASE" == ".." ]]; then
  fail "OUT 文件名非法: $OUT"
fi
if [[ -L "$OUT_PARENT" ]]; then
  fail "OUT 父目录是符号链接，拒绝写入: $OUT_PARENT"
fi
if [[ ! -d "$OUT_PARENT" ]]; then
  fail "OUT 父目录不存在或不是目录: $OUT_PARENT"
fi
OUT_PARENT="$(cd -- "$OUT_PARENT" && pwd -P)"
OUT="$OUT_PARENT/$OUT_BASE"
OUT_SHA="${OUT}.sha256"
if [[ -L "$OUT" ]]; then
  fail "OUT 是符号链接，拒绝覆盖: $OUT"
fi
if [[ -L "$OUT_SHA" ]]; then
  fail "OUT.sha256 是符号链接，拒绝覆盖: $OUT_SHA"
fi
if [[ -e "$OUT_SHA" && ! -f "$OUT_SHA" ]]; then
  fail "OUT.sha256 存在但不是普通文件: $OUT_SHA"
fi

for p in "$OUT" "$OUT_SHA"; do
  for f in "${PROTECTED_INPUTS[@]}"; do
    if [[ -e "$p" && "$p" -ef "$f" ]]; then
      fail "输出目标与输入文件是同一文件，拒绝覆盖: $p"
    fi
  done
done

WORK=""
STAGE_OUT=""
STAGE_SHA=""
cleanup() {
  if [[ -n "$WORK" ]]; then rm -rf -- "$WORK"; fi
  if [[ -n "$STAGE_OUT" ]]; then rm -f -- "$STAGE_OUT"; fi
  if [[ -n "$STAGE_SHA" ]]; then rm -f -- "$STAGE_SHA"; fi
}
trap cleanup EXIT

WORK="$(mktemp -d /tmp/sy-install-initramfs.XXXXXX)" || fail "无法创建临时构建目录"
ROOTFS="$WORK/rootfs"
mkdir -p -- "$ROOTFS"

ensure_rootfs_dir() {
  local dir="$1" rel cur part
  if [[ "$dir" == "$ROOTFS" ]]; then
    return 0
  fi
  case "$dir" in
    "$ROOTFS"/*) ;;
    *) fail "内部路径越出 rootfs: $dir" ;;
  esac
  rel="${dir#"$ROOTFS"/}"
  cur="$ROOTFS"
  local IFS='/'
  for part in $rel; do
    cur="$cur/$part"
    if [[ -L "$cur" ]]; then
      fail "rootfs 目标目录是符号链接，拒绝写入: $cur"
    fi
    if [[ -e "$cur" && ! -d "$cur" ]]; then
      fail "rootfs 目标路径不是目录: $cur"
    fi
    if [[ ! -e "$cur" ]]; then
      mkdir -- "$cur" || fail "无法创建 rootfs 目录: $cur"
    fi
  done
}

ensure_rootfs_slot() {
  local p="$1"
  if [[ -L "$p" ]]; then
    fail "rootfs 目标文件是符号链接，拒绝写入: $p"
  fi
  if [[ -e "$p" && ! -f "$p" ]]; then
    fail "rootfs 目标存在但不是普通文件: $p"
  fi
}

replace_with_symlink() {
  local target="$1" link="$2"
  if [[ -L "$link" ]]; then
    rm -f -- "$link"
  elif [[ -e "$link" ]]; then
    if [[ ! -f "$link" ]]; then
      fail "rootfs 目标存在但不是普通文件: $link"
    fi
    rm -f -- "$link"
  fi
  ln -s -- "$target" "$link"
}

echo "[1/7] extract base ramdisk"
if ! gzip -dc "$RAMDISK" | (cd -- "$ROOTFS" && cpio -idmu --quiet); then
  fail "解包基础 ramdisk 失败"
fi

echo "[2/7] replace /init"
if [[ -d "$ROOTFS/init" && ! -L "$ROOTFS/init" ]]; then
  fail "rootfs/init 是目录，无法替换: $ROOTFS/init"
fi
rm -f -- "$ROOTFS/init"
ensure_rootfs_slot "$ROOTFS/init"
cp -- "$INIT_SRC" "$ROOTFS/init"
chmod 0755 -- "$ROOTFS/init"

echo "[3/7] modules (same 6.6.76 build tree/config)"
ensure_rootfs_dir "$ROOTFS/lib"
ensure_rootfs_dir "$ROOTFS/lib/modules"
MODDIR="$ROOTFS/lib/modules/$KVER"
ensure_rootfs_dir "$MODDIR"
# fs/fat 仅用于把安装失败日志写进 U 盘 ESP（FAT32，Windows 可直接读取）。
# NLS 在本内核是内建（CONFIG_NLS_CODEPAGE_437=y / CONFIG_NLS_UTF8=y），不需要额外模块。
for spec in "${MODULE_SPECS[@]}"; do
  ko="$KERNEL_OUT/$spec"
  if [[ ! -e "$ko" ]]; then
    rel=${spec#drivers/}
    echo "  building $rel ..."
    command -v make >/dev/null 2>&1 || fail "缺少 make，无法构建内核模块: $spec"
    case "$spec" in
      drivers/scsi/sd_mod.ko)
        if ! make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="${CROSS_COMPILE:-$OH_ROOT/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-}" M=drivers/scsi sd_mod.ko >/dev/null; then
          fail "构建内核模块失败: $spec"
        fi
        ;;
      drivers/usb/storage/*)
        if ! make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="${CROSS_COMPILE:-$OH_ROOT/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-}" M=drivers/usb/storage modules >/dev/null; then
          fail "构建内核模块失败: $spec"
        fi
        ;;
      fs/fat/*)
        if ! make -C "$KERNEL_OUT" -j4 ARCH=loongarch CROSS_COMPILE="${CROSS_COMPILE:-$OH_ROOT/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-}" M=fs/fat modules >/dev/null; then
          fail "构建内核模块失败: $spec"
        fi
        ;;
    esac
    if [[ ! -e "$ko" ]]; then
      fail "failed to build $ko"
    fi
    require_regular_nonempty "$ko" "内核模块"
  fi
  dest="$MODDIR/$(basename -- "$ko")"
  ensure_rootfs_slot "$dest"
  cp -- "$ko" "$dest"
done
ls -l "$MODDIR"

echo "[4/7] sy-gpt + sy-yingshi-ui + sy-reboot + sy-efi-grub (freestanding LoongArch64)"
# 字形新鲜度闸门（D1092）：init.sh / sy-yingshi-ui.c 新增的中文文案必须先在 ui/sy-yingshi-font.h
# 里有字形，否则图形失败页把缺字渲染成 “?”（D1086 的 E-DISK-4KN 文案就漏了 17 个字）。
# --check 只审计不重写（不需要 Pillow）；缺字直接中断构建，并给出重新生成命令。
python3 "$SCRIPT_DIR/ui/gen_font_atlas.py" --check \
  --source "$SYUI_SRC" --source "$SCRIPT_DIR/init.sh" --out "$SYUI_FONT_H" \
  || fail "sy-yingshi-font.h 缺字形：请运行 python3 scripts/installer/ui/gen_font_atlas.py --source scripts/installer/ui/sy-yingshi-ui.c --source scripts/installer/init.sh --out scripts/installer/ui/sy-yingshi-font.h 重新生成后再构建"
ensure_rootfs_dir "$ROOTFS/bin"
compile_freestanding() {
  local src="$1" dst="$2" label="$3"
  shift 3
  ensure_rootfs_slot "$dst"
  rm -f -- "$dst"
  if ! "$GCC" -O2 -fno-builtin -ffreestanding -fno-stack-protector -fno-pie -no-pie \
      -nostdlib -static -Wl,-e,_start "$@" -o "$dst" "$src"; then
    fail "编译 $label 失败"
  fi
  if [[ -L "$dst" || ! -f "$dst" || ! -s "$dst" ]]; then
    fail "$label 编译输出异常（缺失/符号链接/空文件）"
  fi
  chmod 0755 -- "$dst"
}
compile_freestanding "$SYGPT_SRC" "$ROOTFS/bin/sy-gpt" "sy-gpt"
compile_freestanding "$SYREBOOT_SRC" "$ROOTFS/bin/sy-reboot" "sy-reboot"
compile_freestanding "$SYEFI_SRC" "$ROOTFS/bin/sy-efi-grub" "sy-efi-grub"
compile_freestanding "$SYUI_SRC" "$ROOTFS/bin/sy-yingshi-ui" "sy-yingshi-ui" -I"$SCRIPT_DIR/ui" -Wno-unused-function -Wno-unused-variable

echo "[5/7] e2fsprogs from OH staging + musl libs"
TOOL_A_DST="$ROOTFS/bin/mke2fs"
TOOL_B_DST="$ROOTFS/bin/e2fsck"
ensure_rootfs_slot "$TOOL_A_DST"
ensure_rootfs_slot "$TOOL_B_DST"
cp -- "$TOOL_A" "$TOOL_A_DST"
cp -- "$TOOL_B" "$TOOL_B_DST"
chmod 0755 -- "$TOOL_A_DST" "$TOOL_B_DST"
replace_with_symlink "mke2fs" "$ROOTFS/bin/mkfs.ext4"
replace_with_symlink "e2fsck" "$ROOTFS/bin/e2fsck.ext4"
ensure_rootfs_dir "$ROOTFS/lib64"
ensure_rootfs_dir "$ROOTFS/system"
ensure_rootfs_dir "$ROOTFS/system/lib64"
for item in "${LIB_SRC_DIRS[@]}"; do
  lib="${item%%|*}"
  src="${item#*|}"
  for destdir in "$ROOTFS/lib64" "$ROOTFS/system/lib64"; do
    dest="$destdir/$lib"
    ensure_rootfs_slot "$dest"
    cp -a -- "$src" "$dest"
  done
done
# 现有 toybox 是整体链接 OH 的 libselinux/libcrypto；ramdisk 里缺 libcrypto_openssl.z.so，
# 直接拉进 /lib64 以免 uname/head/sha256sum/poweroff 等 applet 在安装器里全部起不来。
# 现有 ramdisk 的 libc 是 OH musl；e2fsprogs 需要 libc.so，若 lib64 缺失则从 system 补入（不覆盖已有文件）
if [[ ! -e "$ROOTFS/lib64/libc.so" && ! -L "$ROOTFS/lib64/libc.so" && -f "$SYSTEM_DIR/lib64/libc.so" ]]; then
  LIBC_SRC="$SYSTEM_DIR/lib64/libc.so"
  if [[ -L "$LIBC_SRC" ]]; then
    LIBC_REAL="$(realpath -e -- "$LIBC_SRC" 2>/dev/null)" || fail "libc.so 符号链接目标不存在: $LIBC_SRC"
    require_regular_nonempty "$LIBC_REAL" "libc.so 目标"
    LIBC_SRC="$LIBC_REAL"
  else
    require_regular_nonempty "$LIBC_SRC" "libc.so"
  fi
  LIBC_DST="$ROOTFS/lib64/libc.so"
  ensure_rootfs_slot "$LIBC_DST"
  cp -p -- "$LIBC_SRC" "$LIBC_DST"
fi
ensure_rootfs_dir "$ROOTFS/etc"
PATHCONF="$ROOTFS/etc/ld-musl-loongarch64.path"
if [[ -L "$PATHCONF" ]]; then
  fail "rootfs PATHCONF 是符号链接，拒绝改写: $PATHCONF"
fi
if [[ -e "$PATHCONF" && ! -f "$PATHCONF" ]]; then
  fail "rootfs PATHCONF 存在但不是普通文件: $PATHCONF"
fi
PATH_TMP="$(mktemp "$ROOTFS/etc/.ld-musl.path.XXXXXX")" || fail "无法创建 PATHCONF 临时文件"
if [[ -f "$PATHCONF" ]]; then
  OLD_PATH="$(< "$PATHCONF")"
  printf '/lib64:/system/lib64:%s' "$OLD_PATH" > "$PATH_TMP"
  chmod --reference="$PATHCONF" -- "$PATH_TMP" 2>/dev/null || chmod 0644 -- "$PATH_TMP"
else
  printf '/system/lib64:/vendor/lib64:/lib64' > "$PATH_TMP"
  chmod 0644 -- "$PATH_TMP"
fi
mv -f -T -- "$PATH_TMP" "$PATHCONF"

MKE2FS_CONF="$ROOTFS/etc/mke2fs.conf"
ensure_rootfs_slot "$MKE2FS_CONF"
CONF_TMP="$(mktemp "$ROOTFS/etc/.mke2fs.conf.XXXXXX")" || fail "无法创建 mke2fs.conf 临时文件"
cat > "$CONF_TMP" <<'EOF'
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
chmod 0644 -- "$CONF_TMP"
mv -f -T -- "$CONF_TMP" "$MKE2FS_CONF"

echo "[6/7] generate /etc/sy-layout from partition_config.json"
LAYOUT="$ROOTFS/etc/sy-layout"
ensure_rootfs_slot "$LAYOUT"
LAYOUT_TMP="$(mktemp "$ROOTFS/etc/.sy-layout.XXXXXX")" || fail "无法创建 sy-layout 临时文件"
if ! python3 - "$PART_CFG" > "$LAYOUT_TMP" <<'PY'
import json, re, sys

try:
    with open(sys.argv[1], encoding="utf-8") as f:
        cfg = json.load(f)
    if not isinstance(cfg, dict):
        raise ValueError("顶层必须为 JSON 对象")
    parts = cfg.get("partitions")
    if not isinstance(parts, list) or not parts:
        raise ValueError("partitions 必须为非空数组")
    seen = set()
    out = []
    for i, p in enumerate(parts):
        if not isinstance(p, dict):
            raise ValueError("partitions[%d] 必须为对象" % i)
        name = p.get("name")
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", name) or name in (".", ".."):
            raise ValueError("partitions[%d].name 非法" % i)
        if name == "userdata":
            name = "p7"
        if name in seen:
            raise ValueError("分区名重复: " + name)
        seen.add(name)
        typ = p.get("type")
        if not isinstance(typ, str) or not re.fullmatch(r"[0-9A-Fa-f]{4}", typ):
            raise ValueError("partitions[%d].type 非法" % i)
        if "size" not in p:
            raise ValueError("partitions[%d] 缺少 size" % i)
        s = str(p["size"]).strip().upper()
        if s == "0":
            mib = 0
        elif s.endswith("M"):
            body = s[:-1]
            if not body.isdigit():
                raise ValueError("unsupported size: " + s)
            mib = int(body)
        elif s.endswith("G"):
            body = s[:-1]
            if not body.isdigit():
                raise ValueError("unsupported size: " + s)
            mib = int(body) * 1024
        else:
            raise ValueError("unsupported size: " + s)
        if mib < 0:
            raise ValueError("negative size: " + s)
        out.append("%s %s %d" % (name, typ, mib))
except (OSError, ValueError, json.JSONDecodeError, KeyError, TypeError) as exc:
    sys.stderr.write("ERROR: invalid partition_config.json: %s\n" % exc)
    sys.exit(1)
sys.stdout.write("\n".join(out) + "\n")
PY
then
  fail "解析 partition_config.json 失败，保留原有输出"
fi
if [[ ! -s "$LAYOUT_TMP" ]]; then
  fail "生成的 sy-layout 为空，保留原有输出"
fi
chmod 0644 -- "$LAYOUT_TMP"
mv -f -T -- "$LAYOUT_TMP" "$LAYOUT"
cat "$LAYOUT"

echo "[7/7] pack gzip cpio"
UMASK_NUM="$(umask)"
NEW_MODE="$(printf '%04o' "$((0666 & ~8#${UMASK_NUM}))")"
if [[ -e "$OUT" ]]; then
  OUT_MODE="$(stat -c '%a' -- "$OUT")"
else
  OUT_MODE="$NEW_MODE"
fi
if [[ -e "$OUT_SHA" ]]; then
  SHA_MODE="$(stat -c '%a' -- "$OUT_SHA")"
else
  SHA_MODE="$NEW_MODE"
fi
STAGE_OUT="$(mktemp "$OUT_PARENT/.${OUT_BASE}.tmp.XXXXXX")" || fail "无法在输出目录创建临时文件"
STAGE_SHA="$(mktemp "$OUT_PARENT/.${OUT_BASE}.sha256.tmp.XXXXXX")" || fail "无法在输出目录创建临时校验文件"
chmod "$OUT_MODE" -- "$STAGE_OUT" || fail "无法设置临时输出权限"
chmod "$SHA_MODE" -- "$STAGE_SHA" || fail "无法设置临时校验文件权限"
if ! (cd -- "$ROOTFS" && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9) > "$STAGE_OUT"; then
  fail "打包 gzip cpio 失败，保留原有输出"
fi
if [[ ! -s "$STAGE_OUT" ]]; then
  fail "打包结果为空，保留原有输出"
fi
if ! ARCHIVE_LIST="$(gzip -dc "$STAGE_OUT" | cpio -t --quiet 2>/dev/null)"; then
  fail "校验 gzip cpio 打包结果失败，保留原有输出"
fi
for required_entry in init etc/sy-layout bin/sy-gpt bin/sy-yingshi-ui bin/sy-reboot bin/sy-efi-grub; do
  case $'\n'"$ARCHIVE_LIST"$'\n' in
    *$'\n'"$required_entry"$'\n'*) ;;
    *) fail "打包结果缺少关键文件 $required_entry，保留原有输出" ;;
  esac
done
HASH_LINE="$(sha256sum -- "$STAGE_OUT")" || fail "计算 SHA-256 失败，保留原有输出"
HASH="$(printf '%s\n' "$HASH_LINE" | awk '{print $1}')"
if [[ ! "$HASH" =~ ^[0-9a-f]{64}$ ]]; then
  fail "计算得到的 SHA-256 无效，保留原有输出"
fi
ACTUAL_HASH="$(python3 - "$STAGE_OUT" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as f:
    for chunk in iter(lambda: f.read(1024 * 1024), b""):
        h.update(chunk)
print(h.hexdigest())
PY
)" || fail "独立计算 SHA-256 失败，保留原有输出"
if [[ "$HASH" != "$ACTUAL_HASH" ]]; then
  fail "sha256sum 输出与独立校验不一致，保留原有输出"
fi
printf '%s\n' "$HASH" > "$STAGE_SHA" || fail "写入临时校验文件失败"
sync -- "$STAGE_OUT" "$STAGE_SHA" || fail "刷写临时输出失败"
for p in "$OUT" "$OUT_SHA"; do
  if [[ -L "$p" ]]; then
    fail "输出目标是符号链接，拒绝覆盖: $p"
  fi
  if [[ -e "$p" && ! -f "$p" ]]; then
    fail "输出目标存在但不是普通文件: $p"
  fi
done
if ! mv -f -T -- "$STAGE_OUT" "$OUT"; then
  fail "安装输出镜像失败，保留原有输出"
fi
STAGE_OUT=""
if ! mv -f -T -- "$STAGE_SHA" "$OUT_SHA"; then
  fail "安装校验文件失败（新镜像已就位，校验文件可能为旧值）"
fi
STAGE_SHA=""
echo "OUT=$(ls -l "$OUT" | awk '{print $5}') bytes  $OUT"
echo "SHA256=$(cat "$OUT_SHA")"