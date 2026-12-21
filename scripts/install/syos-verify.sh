#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# syos-verify.sh — 校验一个 .syos 系统部署包（只读，不写盘）。
# 检查：外层 .sha256（若存在）→ tar 路径与成员类型安全 → 解包到临时目录 →
#       SHA256SUMS 清单（路径/覆盖/哈希）→ manifest.json 与镜像哈希/大小一致。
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
command -v python3 >/dev/null 2>&1 || { echo "[FAIL] 缺少 python3" >&2; exit 1; }

FAILS=0
WARNS=0
pass() { echo "[PASS] $*"; }
fail() { echo "[FAIL] $*"; FAILS=$((FAILS + 1)); }
warn() { echo "[WARN] $*"; WARNS=$((WARNS + 1)); }

echo "== syos 包校验 =="
echo "package: $PKG"
echo "size:    $(stat -c %s "$PKG") B"

# 外层 .sha256 是包的信任锚：直接对当前包算哈希并只取旁路文件首行首字段比对。
# 旧实现把 .sha256 交给 `sha256sum -c`，由旁路文件里的文件名决定校验谁；旁路写
# 另一个文件名时，即使当前包哈希不符也会报“外层 .sha256 校验通过”。
if [[ -f "$PKG.sha256" ]]; then
    actual_sha="$(sha256sum "$PKG" | awk '{print $1}')"
    expected_sha="$(awk 'NR==1{print tolower($1)}' "$PKG.sha256")"
    if [[ "$expected_sha" =~ ^[0-9a-f]{64}$ && "$expected_sha" == "$actual_sha" ]]; then
        pass "外层 .sha256 校验通过"
    else
        fail "外层 .sha256 校验失败（期望 ${expected_sha:-未知}，实际 ${actual_sha}）"
    fi
else
    warn "未提供外层 .sha256 文件"
fi

echo "[2/5] tar 路径与成员类型安全检查"
if ! TAR_NAMES="$(tar --zstd -tf "$PKG" 2>/dev/null)"; then
    fail "tar 读取失败（包损坏或不是 zstd tar），拒绝解包"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
if [[ -z "$TAR_NAMES" ]]; then
    fail "tar 为空，拒绝解包"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
if grep -Eq '(^/|(^|/)\.\.(/|$))' <<<"$TAR_NAMES"; then
    fail "tar 中存在绝对路径或 .. 路径，拒绝解包"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
if ! TAR_VERBOSE="$(LC_ALL=C tar --zstd --quoting-style=escape -tvf "$PKG" 2>/dev/null)"; then
    fail "tar 成员列表读取失败，拒绝解包"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
BAD_MEMBER="$(printf '%s\n' "$TAR_VERBOSE" | awk 'NF && substr($0,1,1) != "-" && substr($0,1,1) != "d" {print; exit}')"
if [[ -n "$BAD_MEMBER" ]]; then
    fail "tar 中存在非普通文件/目录成员（链接/设备/FIFO 等），拒绝解包: $BAD_MEMBER"
    echo "结果: 失败项=$FAILS 警告项=$WARNS"
    exit 1
fi
pass "tar 路径安全检查通过"
pass "tar 成员类型安全检查通过（仅普通文件/目录）"

TMP="$(mktemp -d /tmp/syos-verify.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
tar --zstd --no-same-owner --no-same-permissions -xf "$PKG" -C "$TMP" || { fail "解包失败"; exit 1; }
pass "解包完成"

for f in manifest.json SHA256SUMS README-INSTALL.txt install.sh policy/partition.json flash_tool/flash.sh images/efi.img images/system.img images/vendor.img images/eng_system.img images/vmlinux.efi images/ramdisk.img; do
    if [[ -f "$TMP/$f" ]]; then pass "存在 $f"; else fail "缺少 $f"; fi
done

if [[ -f "$TMP/SHA256SUMS" ]]; then
    if python3 - "$TMP" <<'PY'
import os, re, stat, sys
from pathlib import Path

root = Path(sys.argv[1])
errors = []


def safe_rel(rel):
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel or rel.startswith("/"):
        return False
    parts = rel.split("/")
    return all(p not in ("", ".", "..") for p in parts)


sums = {}
try:
    text = (root / "SHA256SUMS").read_text(encoding="utf-8")
except (OSError, UnicodeError) as exc:
    errors.append("无法读取 SHA256SUMS: %s" % exc)
    text = ""
for lineno, line in enumerate(text.splitlines(), 1):
    if not line.strip():
        continue
    m = re.match(r"^([0-9a-fA-F]{64}) [ *](.*)$", line)
    if not m:
        errors.append("SHA256SUMS 第 %d 行格式非法" % lineno)
        continue
    rel = m.group(2)
    if not safe_rel(rel):
        errors.append("SHA256SUMS 第 %d 行路径越界或非法: %r" % (lineno, rel))
        continue
    if rel in sums:
        errors.append("SHA256SUMS 重复条目: %s" % rel)
        continue
    sums[rel] = m.group(1).lower()

actual = set()
for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
    for name in list(dirnames) + list(filenames):
        p = Path(dirpath) / name
        try:
            st = p.lstat()
        except OSError as exc:
            errors.append("无法读取包内文件 %s: %s" % (p, exc))
            continue
        rel = p.relative_to(root).as_posix()
        if stat.S_ISLNK(st.st_mode) or not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):
            errors.append("包内存在非普通文件/目录: %s" % rel)
        elif stat.S_ISREG(st.st_mode) and rel != "SHA256SUMS":
            actual.add(rel)

missing = sorted(actual - set(sums))
extra = sorted(set(sums) - actual)
if missing:
    errors.append("SHA256SUMS 未覆盖文件: " + ", ".join(missing[:10]))
if extra:
    errors.append("SHA256SUMS 列出但包内不存在: " + ", ".join(extra[:10]))
if errors:
    print("[FAIL] SHA256SUMS 清单校验失败:")
    for e in errors:
        print("  -", e)
    sys.exit(1)
PY
    then
        if (cd "$TMP" && sha256sum -c --quiet SHA256SUMS); then
            pass "SHA256SUMS 全量校验通过"
        else
            fail "SHA256SUMS 校验失败"
        fi
    else
        fail "SHA256SUMS 清单校验失败（路径越界/未覆盖全部文件/含非常规文件）"
    fi
else
    fail "SHA256SUMS 校验失败（缺少 SHA256SUMS）"
fi

if [[ -f "$TMP/manifest.json" ]]; then
    if python3 - "$TMP" <<'PY'
import json, re, stat, sys
from pathlib import Path

root = Path(sys.argv[1])
errors = []


def safe_rel(rel):
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel or rel.startswith("/"):
        return False
    parts = rel.split("/")
    return all(p not in ("", ".", "..") for p in parts)


def pkg_file(rel):
    if not safe_rel(rel):
        return None
    p = root / rel
    try:
        st = p.lstat()
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode):
        return None
    return p


try:
    m = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
except (OSError, ValueError) as exc:
    print("[FAIL] manifest 校验失败: 无法读取或解析 manifest.json: %s" % exc)
    sys.exit(1)
if not isinstance(m, dict):
    print("[FAIL] manifest 校验失败: manifest.json 顶层不是对象")
    sys.exit(1)

if m.get("format") != "syos/1":
    errors.append("format != syos/1: %r" % (m.get("format"),))
if m.get("product") != "shuyuan-agentos":
    errors.append("product != shuyuan-agentos: %r" % (m.get("product"),))

sums = {}
try:
    sum_text = (root / "SHA256SUMS").read_text(encoding="utf-8")
except (OSError, UnicodeError) as exc:
    errors.append("无法读取 SHA256SUMS: %s" % exc)
    sum_text = ""
for lineno, line in enumerate(sum_text.splitlines(), 1):
    if not line.strip():
        continue
    match = re.match(r"^([0-9a-fA-F]{64}) [ *](.*)$", line)
    if not match:
        errors.append("SHA256SUMS 第 %d 行格式非法" % lineno)
        continue
    rel = match.group(2)
    if not safe_rel(rel):
        errors.append("SHA256SUMS 第 %d 行路径越界或非法: %r" % (lineno, rel))
        continue
    sums[rel] = match.group(1).lower()

images = m.get("images", [])
if not isinstance(images, list):
    errors.append("manifest images 不是数组")
    images = []
for img in images:
    if not isinstance(img, dict):
        errors.append("manifest images 含非对象项")
        continue
    rel = img.get("file")
    if rel is None:
        if img.get("status") not in ("missing", "omitted_by_design"):
            errors.append("image %s has no file and no missing status" % img.get("name"))
        continue
    if not safe_rel(rel):
        errors.append("image %s 路径越界或非法: %r" % (img.get("name"), rel))
        continue
    p = pkg_file(rel)
    if p is None:
        errors.append("manifest image missing on disk: %s" % rel)
        continue
    size = p.lstat().st_size
    if size != img.get("size"):
        errors.append("size mismatch for %s: manifest=%r actual=%d" % (rel, img.get("size"), size))
    if sums.get(rel) != str(img.get("sha256", "")).lower():
        errors.append("sha256 mismatch between manifest and SHA256SUMS for %s" % rel)

boot = m.get("boot", {})
if not isinstance(boot, dict):
    errors.append("manifest boot 不是对象")
    boot = {}
for key in ("kernel", "ramdisk"):
    item = boot.get(key, {})
    if not isinstance(item, dict):
        errors.append("boot.%s 不是对象" % key)
        continue
    rel = item.get("file")
    if not safe_rel(rel):
        errors.append("boot.%s 路径越界或非法: %r" % (key, rel))
        continue
    if rel not in sums:
        errors.append("boot.%s file not present in SHA256SUMS: %s" % (key, rel))
        continue
    p = pkg_file(rel)
    if p is None:
        errors.append("boot.%s file missing on disk: %s" % (key, rel))
        continue
    if sums.get(rel) != str(item.get("sha256", "")).lower() or p.lstat().st_size != item.get("size"):
        errors.append("boot.%s metadata mismatch for %s" % (key, rel))

if errors:
    print("[FAIL] manifest 校验失败:")
    for e in errors:
        print("  -", e)
    sys.exit(1)
security = m.get("security") if isinstance(m.get("security"), dict) else {}
warnings = m.get("warnings") if isinstance(m.get("warnings"), list) else []
print(f"[PASS] manifest 校验通过：board={m.get('board')} product_config={m.get('product_config')} selinux={security.get('selinux')}")
print(f"[PASS] 镜像项={len(images)} 警告={len(warnings)}")
signature = m.get("signature") if isinstance(m.get("signature"), dict) else {}
if signature.get("status") == "unsigned":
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