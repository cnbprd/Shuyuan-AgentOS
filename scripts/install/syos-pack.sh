#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# syos-pack.sh — 把 release 分区镜像目录打成 syos/1 系统部署包（tar+zstd）。
# 只读写本地文件，不碰任何块设备。
#
# 用法：
#   bash scripts/install/syos-pack.sh \
#     --board ls3a5000 --product-config ls3a5000_min --selinux enforcing \
#     --images "release/7a2000-stage1-boot-20261216-p0fix" \
#     --out "release/shuyuan-agentos-ls3a5000-20261216-p0fix.syos" \
#     --allow-unsigned
#
# 说明：当前未接 ed25519 签名；未传 --allow-unsigned 时拒绝产出。
# 输出拒绝符号链接/非普通文件/与输入或仓库脚本冲突；先写同级临时文件，
# 成功后再原子替换 .syos 与 .sha256，失败保留旧包。输入镜像/工具链拒绝
# 符号链接与空文件，partition_config.json 的镜像名须为安全且唯一的名字。
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
BOARD=""
PRODUCT_CONFIG="unknown"
SELINUX="unknown"
IMAGES=""
OUT=""
ALLOW_UNSIGNED=0
BUILD_ID=""
GIT_HEAD=""
CREATED_AT=""
STAGE=""
TMP_PKG=""
TMP_SHA=""

usage() {
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

fail() {
    echo "[FAIL] $*" >&2
    exit 1
}

arg_fail() {
    echo "[FAIL] $*" >&2
    exit 2
}

cleanup() {
    if [[ -n "$STAGE" ]]; then rm -rf -- "$STAGE"; fi
    if [[ -n "$TMP_PKG" ]]; then rm -f -- "$TMP_PKG"; fi
    if [[ -n "$TMP_SHA" ]]; then rm -f -- "$TMP_SHA"; fi
}
trap cleanup EXIT

need_value() {
    local opt="$1" argc="$2" val="${3-}"
    if [[ "$argc" -lt 2 || -z "$val" ]]; then
        arg_fail "参数 $opt 需要非空值"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --board) need_value "$1" "$#" "${2-}"; BOARD="$2"; shift 2 ;;
        --product-config) need_value "$1" "$#" "${2-}"; PRODUCT_CONFIG="$2"; shift 2 ;;
        --selinux) need_value "$1" "$#" "${2-}"; SELINUX="$2"; shift 2 ;;
        --images) need_value "$1" "$#" "${2-}"; IMAGES="$2"; shift 2 ;;
        --out) need_value "$1" "$#" "${2-}"; OUT="$2"; shift 2 ;;
        --build-id) need_value "$1" "$#" "${2-}"; BUILD_ID="$2"; shift 2 ;;
        --git-head) need_value "$1" "$#" "${2-}"; GIT_HEAD="$2"; shift 2 ;;
        --created-at) need_value "$1" "$#" "${2-}"; CREATED_AT="$2"; shift 2 ;;
        --allow-unsigned) ALLOW_UNSIGNED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[FAIL] 未知参数: $1" >&2; exit 2 ;;
    esac
done

[[ -n "$BOARD" ]] || { echo "[FAIL] 缺少 --board" >&2; exit 2; }
[[ -n "$IMAGES" ]] || { echo "[FAIL] 缺少 --images" >&2; exit 2; }
[[ -d "$IMAGES" ]] || { echo "[FAIL] --images 目录不存在或不是目录: $IMAGES" >&2; exit 2; }
[[ -n "$OUT" ]] || { echo "[FAIL] 缺少 --out" >&2; exit 2; }
[[ "$ALLOW_UNSIGNED" -eq 1 ]] || { echo "[FAIL] 当前未实现签名；开发包必须显式 --allow-unsigned（输出会标 UNSIGNED）" >&2; exit 2; }

IMAGES="$(cd "$IMAGES" && pwd -P)"
OUT_DIR="$(cd "$(dirname -- "$OUT")" 2>/dev/null && pwd -P)" || { echo "[FAIL] 输出目录不存在或不是目录: $(dirname -- "$OUT")" >&2; exit 2; }
OUT="$OUT_DIR/$(basename -- "$OUT")"
OUT_BASE="$(basename -- "$OUT")"
case "$OUT_BASE" in
    ""|"."|"..") echo "[FAIL] --out 文件名非法: $OUT" >&2; exit 2 ;;
    *$'\n'*|*$'\r'*) echo "[FAIL] --out 文件名不得包含换行: $OUT" >&2; exit 2 ;;
esac
BUILD_ID="${BUILD_ID:-$(basename -- "$OUT" .syos)}"
GIT_HEAD="${GIT_HEAD:-$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}"
CREATED_AT="${CREATED_AT:-$(date -Iseconds)}"

# 输出路径：拒绝符号链接、目录/FIFO/设备等非普通文件，拒绝位于 --images 内或与安装脚本源文件同文件。
if [[ -L "$OUT" ]]; then fail "输出路径是符号链接，拒绝写入: $OUT"; fi
if [[ -e "$OUT" && ! -f "$OUT" ]]; then fail "输出路径存在但不是普通文件: $OUT"; fi
SHA_OUT="$OUT.sha256"
if [[ -L "$SHA_OUT" ]]; then fail "校验文件路径是符号链接，拒绝写入: $SHA_OUT"; fi
if [[ -e "$SHA_OUT" && ! -f "$SHA_OUT" ]]; then fail "校验文件路径存在但不是普通文件: $SHA_OUT"; fi
case "$OUT" in
    "$IMAGES"/*) fail "输出路径不能位于 --images 目录内: $OUT" ;;
esac

FLASH_SRC="$REPO_ROOT/scripts/install/flash_shuyuan.sh"
[[ -f "$FLASH_SRC" && ! -L "$FLASH_SRC" && -s "$FLASH_SRC" ]] || fail "缺少可用的安装入口源文件: $FLASH_SRC"
for target in "$OUT" "$SHA_OUT"; do
    [[ -e "$target" ]] || continue
    if [[ "$target" -ef "$FLASH_SRC" ]] || [[ "$target" -ef "$REPO_ROOT/scripts/install/syos-pack.sh" ]] || [[ "$target" -ef "$REPO_ROOT/scripts/install/syos-verify.sh" ]]; then
        fail "输出路径与安装脚本源文件是同一文件，拒绝覆盖: $target"
    fi
    if [[ -n "$(find "$IMAGES" -type f -samefile "$target" -print -quit 2>/dev/null)" ]]; then
        fail "输出路径与 --images 输入文件是同一文件，拒绝覆盖: $target"
    fi
done

require_input() {
    local f="$1" label="$2"
    if [[ -L "$f" ]]; then fail "$label 是符号链接，拒绝打包: $f"; fi
    if [[ ! -e "$f" ]]; then fail "缺少必需文件: $f"; fi
    if [[ ! -f "$f" ]]; then fail "$label 不是普通文件: $f"; fi
    if [[ ! -s "$f" ]]; then fail "$label 为空: $f"; fi
}

for f in efi.img system.img vendor.img eng_system.img vmlinux.efi ramdisk.img; do
    require_input "$IMAGES/$f" "必需文件 $f"
done
for f in sys_prod.img chip_prod.img userdata.img; do
    p="$IMAGES/$f"
    if [[ -L "$p" ]]; then fail "可选镜像 $f 是符号链接，拒绝打包: $p"; fi
    if [[ -e "$p" ]]; then
        require_input "$p" "可选镜像 $f"
    fi
done
if [[ -L "$IMAGES/flash_tool" ]]; then fail "flash_tool 是符号链接，拒绝打包: $IMAGES/flash_tool"; fi
[[ -d "$IMAGES/flash_tool" ]] || fail "缺少 flash_tool 目录: $IMAGES/flash_tool"
require_input "$IMAGES/flash_tool/flash.sh" "flash_tool/flash.sh"
[[ -x "$IMAGES/flash_tool/flash.sh" ]] || fail "flash_tool/flash.sh 不可执行: $IMAGES/flash_tool/flash.sh"
require_input "$IMAGES/flash_tool/partition_config.json" "flash_tool/partition_config.json"
BAD_FLASH_ENTRY="$(find "$IMAGES/flash_tool" -mindepth 1 ! -type f ! -type d -print -quit 2>/dev/null || true)"
[[ -z "$BAD_FLASH_ENTRY" ]] || fail "flash_tool 内含符号链接或非普通文件: $BAD_FLASH_ENTRY"
for f in BUILD_INFO.txt grub.cfg kernel.config loongarch64_la664_defconfig qemu-la664-boot.log SHA256SUMS; do
    p="$IMAGES/$f"
    if [[ -L "$p" ]]; then fail "可选文档 $f 是符号链接，拒绝打包: $p"; fi
    if [[ -e "$p" && ! -f "$p" ]]; then fail "可选文档 $f 不是普通文件: $p"; fi
done
command -v zstd >/dev/null 2>&1 || fail "缺少 zstd"
command -v python3 >/dev/null 2>&1 || fail "缺少 python3"
command -v sha256sum >/dev/null 2>&1 || fail "缺少 sha256sum"
command -v tar >/dev/null 2>&1 || fail "缺少 tar"

STAGE="$(mktemp -d /tmp/syos-stage.XXXXXX)" || fail "无法创建临时打包目录"
mkdir -p "$STAGE/images" "$STAGE/policy" "$STAGE/flash_tool" "$STAGE/docs"

for f in efi.img system.img vendor.img eng_system.img vmlinux.efi ramdisk.img; do
    cp -a -- "$IMAGES/$f" "$STAGE/images/$f"
done
# 可选分区镜像：存在就收进 images/，缺失由 manifest 显式标 null
for f in sys_prod.img chip_prod.img userdata.img; do
    if [[ -f "$IMAGES/$f" ]]; then cp -a -- "$IMAGES/$f" "$STAGE/images/$f"; fi
done
cp -a -- "$IMAGES/flash_tool/partition_config.json" "$STAGE/policy/partition.json"
cp -a -- "$IMAGES/flash_tool/." "$STAGE/flash_tool/"
cp -a -- "$FLASH_SRC" "$STAGE/install.sh"
chmod +x "$STAGE/install.sh"
for f in BUILD_INFO.txt grub.cfg kernel.config loongarch64_la664_defconfig qemu-la664-boot.log SHA256SUMS; do
    if [[ -f "$IMAGES/$f" ]]; then
        if [[ "$f" == "SHA256SUMS" ]]; then cp -a -- "$IMAGES/$f" "$STAGE/docs/SOURCE_SHA256SUMS.txt"; else cp -a -- "$IMAGES/$f" "$STAGE/docs/$f"; fi
    fi
done

cat > "$STAGE/README-INSTALL.txt" <<EOF
枢元智能体操作系统（Shuyuan AgentOS）· 安装镜像包（syos/1）
============================================================

包名: ${BUILD_ID}
板级: ${BOARD}   产品配置: ${PRODUCT_CONFIG}   SELinux: ${SELINUX}
构建提交: ${GIT_HEAD}
打包时间: ${CREATED_AT}
状态: UNSIGNED（开发包，未做 ed25519 签名，不得当作生产签名包）

这是什么
--------
这是 tar+zstd 的 .syos 系统部署包，不是 Live ISO，不能直接写 U 盘启动。
包内是分区镜像、引导文件、分区表、刷机工具与校验清单。

包内结构
--------
manifest.json            包元数据、镜像哈希、缺件与警告
SHA256SUMS               包内全部文件的 SHA-256
install.sh               一键安装入口（默认只读计划，--apply --erase-disk 才写盘）
images/                  flash.sh 直接可用的镜像目录（含 vmlinux.efi / ramdisk.img）
policy/partition.json    7 分区表定义（与 flash_tool/partition_config.json 一致）
flash_tool/              已修补的 flash.sh 与分区配置
docs/                    构建信息、GRUB 配置、内核配置、QEMU 记录、源包 SHA256SUMS

一键安装（必须用于 Ubuntu Live USB / Linux 救援环境，不要在 WSL 里刷）
----------------------------------------------------------------------
1. 解包：
   mkdir -p shuyuan-install && tar --zstd -xf ${BUILD_ID}.syos -C shuyuan-install
   cd shuyuan-install
2. 先看只读计划（会校验 SHA256SUMS、列盘型/序列号/分区计划，不写盘）：
   sudo ./install.sh --device /dev/nvme0n1
3. 真正写盘（会再次显示型号/序列号，要求输入序列号后四位确认）：
   sudo ./install.sh --device /dev/nvme0n1 --apply --erase-disk

手动刷写（等价，但无写后读回校验）
----------------------------------
   sudo ./flash_tool/flash.sh -d /dev/nvme0n1 -i ./images -c ./policy/partition.json -r

注意
----
- 本包不提供 userdata.img：不要加 -u；p7 由 flash.sh 新建为空 ext4，首启由 init 建 /data/shuyuan。
- sys_prod.img / chip_prod.img 缺失：p4/p5 会格式化为空 ext4，首启观察串口/日志。
- flash.sh 依赖 fdisk dd jq wipefs sync numfmt mkfs.vfat mkfs.ext4 partprobe blockdev mount umount mkswap。
- 目前只通过静态预检；3A6000/7A2000 真机尚未刷写验证。
EOF

cat > "$STAGE/UNSIGNED" <<'EOF'
UNSIGNED DEVELOPMENT PACKAGE
This .syos package was produced with --allow-unsigned.
No ed25519 signature is present. Do not treat it as a production release.
EOF

python3 - "$STAGE" "$BOARD" "$PRODUCT_CONFIG" "$SELINUX" "$BUILD_ID" "$GIT_HEAD" "$CREATED_AT" "$IMAGES" <<'PY'
import hashlib, json, re, sys
from pathlib import Path

stage, board, product_config, selinux, build_id, git_head, created_at, src_images = sys.argv[1:9]
root = Path(stage)
src = Path(src_images)


def fail(msg):
    print("[FAIL] %s" % msg, file=sys.stderr)
    raise SystemExit(1)


def shafile(p: Path):
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest(), p.stat().st_size


try:
    config = json.loads((root / "policy/partition.json").read_text(encoding="utf-8"))
except (OSError, UnicodeError, ValueError) as exc:
    fail("无法读取或解析 partition_config.json: %s" % exc)
if not isinstance(config, dict):
    fail("partition_config.json 顶层不是对象")
partitions = config.get("partitions")
if not isinstance(partitions, list) or not partitions:
    fail("partition_config.json 的 partitions 必须是非空数组")

names = []
seen = set()
for idx, part in enumerate(partitions, 1):
    if not isinstance(part, dict):
        fail("partition_config.json 第 %d 个分区不是对象" % idx)
    name = part.get("name")
    if (not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", name)
            or name in (".", "..")):
        fail("partition_config.json 第 %d 个分区名非法: %r" % (idx, name))
    if name in seen:
        fail("partition_config.json 分区名重复: %s" % name)
    seen.add(name)
    names.append(name)

warnings = []
if not (root / "images/userdata.img").exists():
    warnings.append("userdata.img omitted by design: flash without -u, p7 stays empty ext4")
if not (root / "images/sys_prod.img").exists():
    warnings.append("sys_prod.img missing: p4 will be empty ext4 on flash")
if not (root / "images/chip_prod.img").exists():
    warnings.append("chip_prod.img missing: p5 will be empty ext4 on flash")
warnings.append("UNSIGNED development package: no ed25519 signature present")

images = []
for name in names:
    p = root / "images" / f"{name}.img"
    if p.is_file():
        sha, size = shafile(p)
        images.append({"name": name, "file": f"images/{name}.img", "sha256": sha, "size": size})
    else:
        status = "omitted_by_design" if name == "userdata" else "missing"
        images.append({"name": name, "file": None, "sha256": None, "size": None, "optional": True, "status": status})

kernel_sha, kernel_size = shafile(root / "images/vmlinux.efi")
ramdisk_sha, ramdisk_size = shafile(root / "images/ramdisk.img")
manifest = {
    "format": "syos/1",
    "product": "shuyuan-agentos",
    "board": board,
    "product_config": product_config,
    "build_id": build_id,
    "created_at": created_at,
    "git_head": git_head,
    "security": {"build_selinux": selinux == "enforcing", "selinux": selinux},
    "boot": {
        "mode": "uefi",
        "fallback": "EFI/BOOT/BOOTLOONGARCH64.EFI",
        "kernel": {"file": "images/vmlinux.efi", "sha256": kernel_sha, "size": kernel_size},
        "ramdisk": {"file": "images/ramdisk.img", "sha256": ramdisk_sha, "size": ramdisk_size},
    },
    "images": images,
    "partition_table": "policy/partition.json",
    "flash_tool": {"script": "flash_tool/flash.sh", "config": "policy/partition.json"},
    "install": {
        "entry": "install.sh",
        "dry_run_command": "sudo ./install.sh --device /dev/nvme0n1",
        "note": "Run from Ubuntu Live USB; confirm target disk first; do NOT pass -u for this package.",
        "command": "sudo ./install.sh --device /dev/nvme0n1 --apply --erase-disk",
    },
    "requires": {"min_disk_gb": 64, "firmware": "uefi"},
    "signature": {"algo": "ed25519", "key_id": "shuyuan-dev-2026", "status": "unsigned", "file": None},
    "warnings": warnings,
}
(root / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(f"[OK]   manifest.json written: {len(images)} partition entries, {len(warnings)} warnings")
PY

(
    cd "$STAGE"
    LC_ALL=C find . -type f ! -name SHA256SUMS -printf '%P\0' | LC_ALL=C sort -z | xargs -0 sha256sum > SHA256SUMS
)

default_mode() {
    local u
    u="$(umask)"
    printf '%o\n' $(( 0666 & ~(8#$u) ))
}

set_output_mode() {
    local target="$1" tmp="$2" fallback="$3"
    if [[ -f "$target" && ! -L "$target" ]]; then
        chmod --reference="$target" -- "$tmp" 2>/dev/null || chmod "$(stat -c '%a' -- "$target")" -- "$tmp"
    else
        chmod "$fallback" -- "$tmp"
    fi
}

TMP_PKG="$(mktemp "$OUT_DIR/.${OUT_BASE}.tmp.XXXXXX")" || fail "无法在输出目录创建临时文件: $OUT_DIR"
if ! tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='UTC 2026-12-16' -C "$STAGE" -cf - . | zstd -T0 -6 -q -f -o "$TMP_PKG"; then
    fail "打包失败（tar/zstd），未替换原输出: $OUT"
fi
[[ -s "$TMP_PKG" ]] || fail "打包输出为空，未替换原输出: $OUT"
PKG_HASH="$(sha256sum -- "$TMP_PKG" | awk '{print $1}')"
[[ "$PKG_HASH" =~ ^[0-9a-f]{64}$ ]] || fail "计算临时包 SHA-256 失败: $TMP_PKG"
# 旧版 zstd 新建输出为 0600、.sha256 重定向为 0666&~umask；已有文件保留原 mode。
set_output_mode "$OUT" "$TMP_PKG" 600

TMP_SHA="$(mktemp "$OUT_DIR/.${OUT_BASE}.sha256.tmp.XXXXXX")" || fail "无法在输出目录创建校验临时文件: $OUT_DIR"
set_output_mode "$SHA_OUT" "$TMP_SHA" "$(default_mode)"
printf '%s  %s\n' "$PKG_HASH" "$OUT_BASE" > "$TMP_SHA" || fail "写入临时校验文件失败: $TMP_SHA"
sync -- "$TMP_PKG" || fail "刷写临时包失败: $TMP_PKG"
sync -- "$TMP_SHA" || fail "刷写临时校验文件失败: $TMP_SHA"

# 替换前再拒绝一次符号链接/非普通文件（避免检查后目标被换成链接或目录）。
[[ ! -L "$OUT" ]] || fail "输出路径在写入前变成符号链接，拒绝替换: $OUT"
[[ ! -e "$OUT" || -f "$OUT" ]] || fail "输出路径在写入前变成非普通文件，拒绝替换: $OUT"
[[ ! -L "$SHA_OUT" ]] || fail "校验文件路径在写入前变成符号链接，拒绝替换: $SHA_OUT"
[[ ! -e "$SHA_OUT" || -f "$SHA_OUT" ]] || fail "校验文件路径在写入前变成非普通文件，拒绝替换: $SHA_OUT"

mv -f -T -- "$TMP_PKG" "$OUT" || fail "替换包输出失败: $OUT"
TMP_PKG=""
mv -f -T -- "$TMP_SHA" "$SHA_OUT" || fail "替换校验文件失败: $SHA_OUT"
TMP_SHA=""

echo "[OK]   package: $OUT"
echo "[OK]   size:    $(stat -c %s -- "$OUT") B"
echo "[OK]   sha256:  $(awk 'NR==1{print $1}' "$SHA_OUT")"
echo "[WARN] UNSIGNED development package (--allow-unsigned)"