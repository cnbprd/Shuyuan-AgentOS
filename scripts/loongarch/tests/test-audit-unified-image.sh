#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# audit-unified-image.sh 的 fixture 级测试：不依赖 /root/oh，可在 CI runner 运行。
# 覆盖：基线通过（text/json）、负向注入（strict 退出 1）、注释跳过、
#       --update-baseline 可复现仓库基线、缺 OH_ROOT / 非法 --format 退出 2。
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
AUDIT="$SCRIPT_DIR/../audit-unified-image.sh"
FIXTURE="$SCRIPT_DIR/fixtures/unified-image"
REPO_BASELINE="$SCRIPT_DIR/../unified-image-hardcodes.baseline"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

expect_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        ok "$desc"
    else
        not_ok "$desc (expected=[$expected] actual=[$actual])"
    fi
}

expect_contains() {
    local desc="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) ok "$desc" ;;
        *) not_ok "$desc (missing [$needle])" ;;
    esac
}

expect_not_contains() {
    local desc="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) not_ok "$desc (unexpected [$needle])" ;;
        *) ok "$desc" ;;
    esac
}

OUT=""
RC=0
run_audit() {
    OUT=$(bash "$AUDIT" "$@" 2>&1)
    RC=$?
}

json_check() {
    local desc="$1" py="$2"
    if printf '%s' "$OUT" | python3 -c "$py"; then
        ok "$desc"
    else
        not_ok "$desc"
    fi
}

# 1. 基线树：text + strict 通过
run_audit --root "$FIXTURE/oh" --repo "$FIXTURE/repo" --strict
expect_eq "baseline text exit 0" "0" "$RC"
expect_contains "baseline text BASELINE_HITS=13" "BASELINE_HITS=13" "$OUT"
expect_contains "baseline text NEW_HITS=0" "NEW_HITS=0" "$OUT"
expect_contains "baseline text TOTAL_HITS=13" "TOTAL_HITS=13" "$OUT"

# 2. 基线树：JSON 输出结构、计数、转义与注释跳过
run_audit --root "$FIXTURE/oh" --repo "$FIXTURE/repo" --strict --format json
expect_eq "baseline json exit 0" "0" "$RC"
json_check "baseline json schema and 13 baseline hits" '
import json, sys
d = json.load(sys.stdin)
assert d["schema"] == "shuyuan.unified-image-hardcode-audit.v1", d.get("schema")
assert d["strict"] is True, d.get("strict")
assert d["baseline_hits"] == 13, d["baseline_hits"]
assert d["new_hits"] == 0, d["new_hits"]
assert d["total_hits"] == 13, d["total_hits"]
hits = d["hits"]
assert len(hits) == 13, len(hits)
assert all(h["class"] == "baseline" for h in hits)
assert len({h["signature"] for h in hits}) == 13
assert all(h["signature"] == h["scope"] + "|" + h["token"] for h in hits)
assert all(h["location"] for h in hits)
assert any(h["token"] == "module=\"rockchip,rk3568_chip\"" for h in hits)
assert all("nvme0n1p8" not in h["token"] for h in hits)
'

# 3. --update-baseline 从 fixture 重建的签名集合必须等于仓库基线
cp "$REPO_BASELINE" "$TMP_DIR/baseline.updated"
run_audit --root "$FIXTURE/oh" --repo "$FIXTURE/repo" --baseline "$TMP_DIR/baseline.updated" --update-baseline
expect_eq "update-baseline exit 0" "0" "$RC"
expect_contains "update-baseline reports path" "BASELINE_UPDATED=" "$OUT"
if diff -u <(LC_ALL=C sort "$REPO_BASELINE") <(LC_ALL=C sort "$TMP_DIR/baseline.updated") >/dev/null; then
    ok "fixture signature set equals repo baseline"
else
    not_ok "fixture signature set equals repo baseline"
fi

# 4. 负向注入：新增 hardware=3a6000 与 nvme0n1p9；注释行里的 3a7000/nvme0n1p8 必须被跳过
cp -r "$FIXTURE" "$TMP_DIR/neg"
NEG_GRUB="$TMP_DIR/neg/repo/release/7a2000-fixture/grub.cfg"
printf '%s\n' "    linux /vmlinux.efi hardware=3a6000 rw ohos.required_mount.system=/dev/block/nvme0n1p9@/usr@ext4@ro@wait,required" >> "$NEG_GRUB"
printf '%s\n' "    # hardware=3a7000 ohos.required_mount.system=/dev/block/nvme0n1p8@/usr@ext4@ro@wait,required" >> "$NEG_GRUB"

run_audit --root "$TMP_DIR/neg/oh" --repo "$TMP_DIR/neg/repo" --strict
expect_eq "negative strict text exit 1" "1" "$RC"
expect_contains "negative text BASELINE_HITS=13" "BASELINE_HITS=13" "$OUT"
expect_contains "negative text NEW_HITS=2" "NEW_HITS=2" "$OUT"
expect_not_contains "negative text skips comment 3a7000" "3a7000" "$OUT"
expect_not_contains "negative text skips comment nvme0n1p8" "nvme0n1p8" "$OUT"

run_audit --root "$TMP_DIR/neg/oh" --repo "$TMP_DIR/neg/repo" --strict --format json
expect_eq "negative strict json exit 1" "1" "$RC"
json_check "negative json reports exactly 2 new hits" '
import json, sys
d = json.load(sys.stdin)
assert d["baseline_hits"] == 13, d["baseline_hits"]
assert d["new_hits"] == 2, d["new_hits"]
assert d["total_hits"] == 15, d["total_hits"]
new = [h for h in d["hits"] if h["class"] == "new"]
assert len(new) == 2, len(new)
tokens = {h["token"] for h in new}
assert tokens == {"hardware=3a6000", "/dev/block/nvme0n1p9"}, tokens
flat = json.dumps(d)
assert "3a7000" not in flat
assert "nvme0n1p8" not in flat
'

run_audit --root "$TMP_DIR/neg/oh" --repo "$TMP_DIR/neg/repo"
expect_eq "negative non-strict exit 0" "0" "$RC"
expect_contains "negative non-strict still reports NEW_HITS=2" "NEW_HITS=2" "$OUT"

# 5. 错误路径：缺 OH_ROOT、非法 --format、--format 缺参数都退出 2
run_audit --root "$TMP_DIR/missing-oh" --repo "$FIXTURE/repo" --strict
expect_eq "missing OH_ROOT exit 2" "2" "$RC"
expect_contains "missing OH_ROOT message" "OH_ROOT not found" "$OUT"

run_audit --root "$FIXTURE/oh" --repo "$FIXTURE/repo" --format xml --strict
expect_eq "unknown format exit 2" "2" "$RC"
expect_contains "unknown format message" "unknown format" "$OUT"

run_audit --root "$FIXTURE/oh" --repo "$FIXTURE/repo" --strict --format
expect_eq "missing format value exit 2" "2" "$RC"
expect_contains "missing format value message" "missing value for --format" "$OUT"

TOTAL=$((PASS + FAIL))
if [ "$FAIL" -eq 0 ]; then
    echo "result=PASS total=$TOTAL failed=0"
    exit 0
fi
echo "result=FAIL total=$TOTAL failed=$FAIL"
exit 1