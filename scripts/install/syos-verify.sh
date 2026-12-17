#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# syos-verify.sh — 校验一个 .syos 系统部署包（只读，不写盘）。
# 检查：外层 .sha256（若存在）→ tar 路径安全 → 解包到临时目录 →
#       SHA256SUMS 全量校验 → manifest.json 与镜像哈希/大小一致。
#
# 用法：
#   bash scripts/install/syos-verify.sh release/shuyuan-agentos-ls3a5000-20261216-p0fix.syos
set -euo pipefail

PKG="${1:-}"
if [[ -z "$PKG" || ! -f "$PKG" ]]; then
    echo "用法: $0 <package.syos>" >&2
    exit 2
fi
PKG="$(cd "$(dirname "$PKG")" && pwd)/$(basename "$PKG")"
command -v zstd >/dev/null 2>&1 || { echo "[FAIL] 缺少 zstd" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "[FAIL] 缺少 sha256sum" >&2; exit 1; }

FAILS=0
WARNS=0
pass() { echo "[PASS] $*"; }
fail() { echo "[FAIL] $*"; FAILS=$((FAILS + 1)); }
warn() { echo "[WARN] $*"; WARNS=$((WARNS + 1)); }

echo "== syos 包校验 =="
echo "package: $PKG"
echo "size:    $(stat -c %s "$PKG") B"

if [[ -f "$PKG.sha256" ]]; then
    if (cd "$(dirname "$PKG")" && sha256sum -c --status "$(basename "$PKG").sha256"); then
        pass "外层 .sha256 校验通过"
    else
        fail "外层 .sha256 校验失败"
    fi
else
    warn "未提供外层 .sha256 文件"
fi

if tar --zstd -tf "$PKG" 2>/dev/null | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
    fail "tar 中存在绝对路径或 .. 路径，拒绝解包"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
pass "tar 路径安全检查通过"

TMP="$(mktemp -d /tmp/syos-verify.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
tar --zstd -xf "$PKG" -C "$TMP" || { fail "解包失败"; exit 1; }
pass "解包完成"

for f in manifest.json SHA256SUMS README-INSTALL.txt install.sh policy/partition.json flash_tool/flash.sh images/efi.img images/system.img images/vendor.img images/eng_system.img images/vmlinux.efi images/ramdisk.img; do
    if [[ -f "$TMP/$f" ]]; then pass "存在 $f"; else fail "缺少 $f"; fi
done

if [[ -f "$TMP/SHA256SUMS" ]] && (cd "$TMP" && sha256sum -c --quiet SHA256SUMS); then
    pass "SHA256SUMS 全量校验通过"
else
    fail "SHA256SUMS 校验失败"
fi

if [[ -f "$TMP/manifest.json" ]]; then
    if python3 - "$TMP" <<'PY'
import hashlib, json, sys
from pathlib import Path
root = Path(sys.argv[1])
m = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
errors = []
if m.get("format") != "syos/1":
    errors.append(f"format != syos/1: {m.get('format')}")
if m.get("product") != "shuyuan-agentos":
    errors.append(f"product != shuyuan-agentos: {m.get('product')}")
sums = {}
for line in (root / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
    if not line.strip():
        continue
    sha, rel = line.split(None, 1)
    sums[rel] = sha
for img in m.get("images", []):
    rel = img.get("file")
    if rel is None:
        if img.get("status") not in ("missing", "omitted_by_design"):
            errors.append(f"image {img.get('name')} has no file and no missing status")
        continue
    p = root / rel
    if not p.is_file():
        errors.append(f"manifest image missing on disk: {rel}")
        continue
    if p.stat().st_size != img.get("size"):
        errors.append(f"size mismatch for {rel}: manifest={img.get('size')} actual={p.stat().st_size}")
    if sums.get(rel) != img.get("sha256"):
        errors.append(f"sha256 mismatch between manifest and SHA256SUMS for {rel}")
for key in ("kernel", "ramdisk"):
    item = m.get("boot", {}).get(key, {})
    rel = item.get("file")
    if not rel or rel not in sums:
        errors.append(f"boot.{key} file not present in SHA256SUMS: {rel}")
        continue
    if sums.get(rel) != item.get("sha256") or (root / rel).stat().st_size != item.get("size"):
        errors.append(f"boot.{key} metadata mismatch for {rel}")
if errors:
    print("[FAIL] manifest 校验失败:")
    for e in errors:
        print("  -", e)
    sys.exit(1)
print(f"[PASS] manifest 校验通过：board={m.get('board')} product_config={m.get('product_config')} selinux={m.get('security', {}).get('selinux')}")
print(f"[PASS] 镜像项={len(m.get('images', []))} 警告={len(m.get('warnings', []))}")
if m.get("signature", {}).get("status") == "unsigned":
    print("[WARN] 包未签名（UNSIGNED development package），不得当作生产发布包")
PY
    then
        WARNS=$((WARNS + 1))
    else
        fail "manifest 校验失败"
    fi
fi

echo "-- 结果 --"
if [[ "$FAILS" -eq 0 ]]; then
    echo "[RESULT] PASS: syos 包结构、哈希与 manifest 一致（警告项：$WARNS）"
    exit 0
else
    echo "[RESULT] FAIL: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi