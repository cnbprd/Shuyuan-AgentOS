#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：3A6000 的 P0 镜像里是否真的有五层 SA 与 shuyuan_status 所需的载荷。
# 不检查内核、不检查 UEFI、不写磁盘；只回答“镜像内容是否具备跑出 5/5 ready 的条件”。
#
# 用法：bash check-3a6000-p0-image.sh [IMAGES_DIR]
set -euo pipefail

IMAGES="${1:-/root/oh/out/ls3a5000/packages/phone/images}"
SYS="$IMAGES/system.img"
VEN="$IMAGES/vendor.img"
fail=0

say_fail() { echo "[FAIL] $*" >&2; fail=$((fail + 1)); }
say_ok() { echo "[PASS] $*"; }

for tool in debugfs readelf; do
    command -v "$tool" >/dev/null 2>&1 || { echo "[FAIL] 缺少工具：$tool" >&2; exit 1; }
done
[ -f "$SYS" ] || { echo "[FAIL] 找不到 $SYS" >&2; exit 1; }
[ -f "$VEN" ] || { echo "[FAIL] 找不到 $VEN" >&2; exit 1; }

exists() {
    local img="$1" path="$2"
    debugfs -R "stat $path" "$img" 2>/dev/null | grep -q 'Inode:'
}

for path in \
    /system/bin/init \
    /system/bin/sa_main \
    /system/bin/shuyuan_status \
    /system/etc/init/lingtai_service.cfg \
    /system/etc/init/jingzhi_service.cfg \
    /system/etc/init/jianguan_service.cfg \
    /system/etc/init/heming_service.cfg \
    /system/etc/init/lingzhong_service.cfg \
    /system/etc/init/shuyuan_token_init.cfg \
    /system/etc/init/shuyuan_verify.cfg \
    /system/lib64/libjingzhi_service.z.so \
    /system/lib64/liblingzhong_service.z.so
do
    if exists "$SYS" "$path"; then
        say_ok "system.img $path"
    else
        say_fail "system.img 缺少 $path"
    fi
done

for path in /etc/fstab.ls3a5000 /etc/init.ls3a5000.cfg; do
    if exists "$VEN" "$path"; then
        say_ok "vendor.img $path"
    else
        say_fail "vendor.img 缺少 $path"
    fi
done

tmpdir=$(mktemp -d)
tmp="$tmpdir/shuyuan_status"
trap 'rm -rf "$tmpdir"' EXIT
if debugfs -R "dump /system/bin/shuyuan_status $tmp" "$SYS" >/dev/null 2>&1 && [ -s "$tmp" ]; then
    say_ok "已导出 shuyuan_status（$(stat -c '%s' "$tmp") B）"
else
    say_fail "无法导出 /system/bin/shuyuan_status"
    echo "[RESULT] FAIL: $fail 项" >&2
    exit 1
fi

# 首刷前必须能自证：pre-init 创建 /data/shuyuan，samgr.ready 后自动跑一次 shuyuan_status。
debugfs -R "dump /system/etc/init/shuyuan_token_init.cfg $tmpdir/token.cfg" "$SYS" >/dev/null 2>&1 || true
if grep -q 'mkdir /data/shuyuan 0775 system system' "$tmpdir/token.cfg" 2>/dev/null; then
    say_ok "shuyuan_token_init.cfg 预建 /data/shuyuan（system:system 0775）"
else
    say_fail "shuyuan_token_init.cfg 未预建 /data/shuyuan（干净 /data 上敬止审计会失败）"
fi
debugfs -R "dump /system/etc/init/shuyuan_verify.cfg $tmpdir/verify.cfg" "$SYS" >/dev/null 2>&1 || true
if grep -q 'shuyuan_status_boot' "$tmpdir/verify.cfg" 2>/dev/null && grep -q 'shuyuan_client' "$tmpdir/verify.cfg" 2>/dev/null; then
    say_ok "shuyuan_verify.cfg 配置了 shuyuan_client 域的首启自证服务"
else
    say_fail "shuyuan_verify.cfg 缺少 shuyuan_status_boot / shuyuan_client 自证配置"
fi

# 当前源码特征串：防止再把 12-03 旧库当当前镜像刷（审计落盘与 WAL 路径）。
if debugfs -R "dump /system/lib64/libjingzhi_service.z.so $tmpdir/jingzhi.so" "$SYS" >/dev/null 2>&1 \
    && LC_ALL=C grep -aq '/data/shuyuan/jingzhi' "$tmpdir/jingzhi.so"; then
    say_ok "libjingzhi_service 含 /data/shuyuan/jingzhi（审计落盘版）"
else
    say_fail "libjingzhi_service 不含 /data/shuyuan/jingzhi，疑似旧用户态镜像"
fi
if debugfs -R "dump /system/lib64/liblingzhong_service.z.so $tmpdir/lingzhong.so" "$SYS" >/dev/null 2>&1 \
    && LC_ALL=C grep -aq '/data/shuyuan/closure.wal' "$tmpdir/lingzhong.so"; then
    say_ok "liblingzhong_service 含 /data/shuyuan/closure.wal（WAL 版）"
else
    say_fail "liblingzhong_service 不含 /data/shuyuan/closure.wal，疑似旧用户态镜像"
fi

missing=0
while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    found=""
    for dir in /system/lib64 /system/lib64/chipset-pub-sdk /system/lib; do
        if exists "$SYS" "$dir/$lib"; then
            found="$dir"
            break
        fi
    done
    if [ -n "$found" ]; then
        say_ok "shuyuan_status 依赖 $lib -> $found"
    else
        say_fail "shuyuan_status 依赖 $lib 在 /system/lib64、chipset-pub-sdk、/system/lib 均缺失"
        missing=$((missing + 1))
    fi
done < <(readelf -d "$tmp" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')

if [ "$fail" -ne 0 ]; then
    echo "[RESULT] FAIL: $fail 项；镜像不具备 P0 五层查询载荷" >&2
    exit 1
fi

echo "[RESULT] PASS: 3A6000 P0 镜像载荷完整（五层 cfg、shuyuan_status 及全部 NEEDED 库）"
