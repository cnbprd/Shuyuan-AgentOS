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
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOARD=""
PRODUCT_CONFIG="unknown"
SELINUX="unknown"
IMAGES=""
OUT=""
ALLOW_UNSIGNED=0
BUILD_ID=""
GIT_HEAD=""
CREATED_AT=""

usage() {
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --board) BOARD="${2:?}"; shift 2 ;;
        --product-config) PRODUCT_CONFIG="${2:?}"; shift 2 ;;
        --selinux) SELINUX="${2:?}"; shift 2 ;;
        --images) IMAGES="${2:?}"; shift 2 ;;
        --out) OUT="${2:?}"; shift 2 ;;
        --build-id) BUILD_ID="${2:?}"; shift 2 ;;
        --git-head) GIT_HEAD="${2:?}"; shift 2 ;;
        --created-at) CREATED_AT="${2:?}"; shift 2 ;;
        --allow-unsigned) ALLOW_UNSIGNED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[FAIL] 未知参数: $1" >&2; exit 2 ;;
    esac
done

[[ -n "$BOARD" ]] || { echo "[FAIL] 缺少 --board" >&2; exit 2; }
[[ -n "$IMAGES" && -d "$IMAGES" ]] || { echo "[FAIL] --images 目录不存在: $IMAGES" >&2; exit 2; }
[[ -n "$OUT" ]] || { echo "[FAIL] 缺少 --out" >&2; exit 2; }
[[ "$ALLOW_UNSIGNED" -eq 1 ]] || { echo "[FAIL] 当前未实现签名；开发包必须显式 --allow-unsigned（输出会标 UNSIGNED）" >&2; exit 2; }

IMAGES="$(cd "$IMAGES" && pwd)"
OUT_DIR="$(cd "$(dirname "$OUT")" && pwd)"
OUT="$OUT_DIR/$(basename "$OUT")"
BUILD_ID="${BUILD_ID:-$(basename "$OUT" .syos)}"
GIT_HEAD="${GIT_HEAD:-$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}"
CREATED_AT="${CREATED_AT:-$(date -Iseconds)}"

for f in efi.img system.img vendor.img eng_system.img vmlinux.efi ramdisk.img; do
    [[ -f "$IMAGES/$f" ]] || { echo "[FAIL] 缺少必需文件: $IMAGES/$f" >&2; exit 1; }
done
[[ -x "$IMAGES/flash_tool/flash.sh" || -f "$IMAGES/flash_tool/flash.sh" ]] || { echo "[FAIL] 缺少 flash_tool/flash.sh" >&2; exit 1; }
[[ -f "$IMAGES/flash_tool/partition_config.json" ]] || { echo "[FAIL] 缺少 flash_tool/partition_config.json" >&2; exit 1; }
command -v zstd >/dev/null 2>&1 || { echo "[FAIL] 缺少 zstd" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "[FAIL] 缺少 python3" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "[FAIL] 缺少 sha256sum" >&2; exit 1; }

STAGE="$(mktemp -d /tmp/syos-stage.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/images" "$STAGE/policy" "$STAGE/flash_tool" "$STAGE/docs"

for f in efi.img system.img vendor.img eng_system.img vmlinux.efi ramdisk.img; do
    cp -a "$IMAGES/$f" "$STAGE/images/$f"
done
# 可选分区镜像：存在就收进 images/，缺失由 manifest 显式标 null
for f in sys_prod.img chip_prod.img userdata.img; do
    if [[ -f "$IMAGES/$f" ]]; then cp -a "$IMAGES/$f" "$STAGE/images/$f"; fi
done
cp -a "$IMAGES/flash_tool/partition_config.json" "$STAGE/policy/partition.json"
cp -a "$IMAGES/flash_tool/." "$STAGE/flash_tool/"
cp -a "$REPO_ROOT/scripts/install/flash_shuyuan.sh" "$STAGE/install.sh"
chmod +x "$STAGE/install.sh"
for f in BUILD_INFO.txt grub.cfg kernel.config loongarch64_la664_defconfig qemu-la664-boot.log SHA256SUMS; do
    if [[ -f "$IMAGES/$f" ]]; then
        if [[ "$f" == "SHA256SUMS" ]]; then cp -a "$IMAGES/$f" "$STAGE/docs/SOURCE_SHA256SUMS.txt"; else cp -a "$IMAGES/$f" "$STAGE/docs/$f"; fi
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
import hashlib, json, os, sys
from pathlib import Path
stage, board, product_config, selinux, build_id, git_head, created_at, src_images = sys.argv[1:9]
root = Path(stage)
src = Path(src_images)

def shafile(p: Path):
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest(), p.stat().st_size

warnings = []
if not (root / "images/userdata.img").exists():
    warnings.append("userdata.img omitted by design: flash without -u, p7 stays empty ext4")
if not (root / "images/sys_prod.img").exists():
    warnings.append("sys_prod.img missing: p4 will be empty ext4 on flash")
if not (root / "images/chip_prod.img").exists():
    warnings.append("chip_prod.img missing: p5 will be empty ext4 on flash")
warnings.append("UNSIGNED development package: no ed25519 signature present")

partitions = json.loads((root / "policy/partition.json").read_text(encoding="utf-8"))["partitions"]
images = []
for part in partitions:
    name = part["name"]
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
    LC_ALL=C find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS
)

tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='UTC 2026-12-16' -C "$STAGE" -cf - . | zstd -T0 -6 -q -f -o "$OUT"
(
    cd "$OUT_DIR"
    sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256"
)

echo "[OK]   package: $OUT"
echo "[OK]   size:    $(stat -c %s "$OUT") B"
echo "[OK]   sha256:  $(cut -d' ' -f1 "$OUT.sha256")"
echo "[WARN] UNSIGNED development package (--allow-unsigned)"