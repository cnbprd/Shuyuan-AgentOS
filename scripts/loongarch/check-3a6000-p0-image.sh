#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：3A6000 的 P0 镜像里是否真的有五层 SA、首启自证与 shuyuan_status 所需的载荷。
# 不检查内核、不检查 UEFI、不写磁盘；只回答“镜像内容是否具备跑出 5/5 ready 与自动取证的条件”。
#
# 覆盖：五层 service cfg + profile JSON + service 库、shuyuan_boot 启动序列、
# shuyuan_token_init 预建目录、shuyuan_verify 自证配置、shuyuan_status 为可解析 ELF
# 且全部 NEEDED 库可解析；不把“文件路径存在”当成载荷有效。
#
# 用法：bash check-3a6000-p0-image.sh [IMAGES_DIR]
set -euo pipefail

IMAGES="${1:-/root/oh/out/ls3a5000/packages/phone/images}"
SYS="$IMAGES/system.img"
VEN="$IMAGES/vendor.img"
fail=0
SA_LAYERS="jingzhi lingtai jianguan heming lingzhong"

say_fail() { echo "[FAIL] $*" >&2; fail=$((fail + 1)); }
say_ok() { echo "[PASS] $*"; }

for tool in debugfs readelf; do
    command -v "$tool" >/dev/null 2>&1 || { echo "[FAIL] 缺少工具：$tool" >&2; exit 1; }
done
[ -f "$SYS" ] || { echo "[FAIL] 找不到 $SYS" >&2; exit 1; }
[ -f "$VEN" ] || { echo "[FAIL] 找不到 $VEN" >&2; exit 1; }

exists_regular_nonempty() {
    local img="$1" path="$2" out
    out=$(debugfs -R "stat $path" "$img" 2>/dev/null) || return 1
    grep -Eq 'Inode:.*Type: regular' <<< "$out" || return 1
    grep -Eq 'Size: [1-9][0-9]*' <<< "$out"
}

normalize_image_path() {
    local path="$1" part result="/"
    local -a parts
    IFS='/' read -r -a parts <<< "$path"
    for part in "${parts[@]}"; do
        case "$part" in
            ''|'.') continue ;;
            '..') result=$(dirname "$result") ;;
            *) if [ "$result" = "/" ]; then result="/$part"; else result="$result/$part"; fi ;;
        esac
    done
    printf '%s\n' "$result"
}

# 动态库允许是符号链接（例如 libc.so -> ../lib/ld-musl-loongarch64.so.1），
# 但链接必须可解析到镜像内非空普通文件，悬空链接按缺失处理。
exists_payload() {
    local img="$1" path="$2" depth=0 out target
    while [ "$depth" -lt 8 ]; do
        out=$(debugfs -R "stat $path" "$img" 2>/dev/null) || return 1
        if grep -Eq 'Inode:.*Type: regular' <<< "$out"; then
            grep -Eq 'Size: [1-9][0-9]*' <<< "$out"
            return $?
        fi
        grep -Eq 'Inode:.*Type: symlink' <<< "$out" || return 1
        target=$(sed -n 's/^Fast link dest: "\(.*\)"$/\1/p' <<< "$out" | tail -n 1)
        [ -n "$target" ] || return 1
        case "$target" in
            /*) path=$(normalize_image_path "$target") ;;
            *) path=$(normalize_image_path "$(dirname "$path")/$target") ;;
        esac
        depth=$((depth + 1))
    done
    return 1
}

dump_nonempty() {
    local img="$1" path="$2" dest="$3"
    rm -f "$dest"
    debugfs -R "dump $path $dest" "$img" >/dev/null 2>&1 || return 1
    [ -f "$dest" ] && [ -s "$dest" ]
}

for path in \
    /system/bin/init \
    /system/bin/sa_main \
    /system/bin/shuyuan_status \
    /system/etc/init/shuyuan_token_init.cfg \
    /system/etc/init/shuyuan_verify.cfg \
    /system/etc/init/shuyuan_boot.cfg
do
    if exists_regular_nonempty "$SYS" "$path"; then
        say_ok "system.img $path"
    else
        say_fail "system.img 缺少或不是非空普通文件：$path"
    fi
done

for svc in $SA_LAYERS; do
    for path in \
        "/system/etc/init/${svc}_service.cfg" \
        "/system/profile/${svc}_service.json"
    do
        if exists_regular_nonempty "$SYS" "$path"; then
            say_ok "system.img $path"
        else
            say_fail "system.img 缺少或不是非空普通文件：$path"
        fi
    done
    path="/system/lib64/lib${svc}_service.z.so"
    if exists_payload "$SYS" "$path"; then
        say_ok "system.img $path"
    else
        say_fail "system.img 缺少动态库或链接悬空：$path"
    fi
done

for path in /etc/fstab.ls3a5000 /etc/init.ls3a5000.cfg; do
    if exists_regular_nonempty "$VEN" "$path"; then
        say_ok "vendor.img $path"
    else
        say_fail "vendor.img 缺少或不是非空普通文件：$path"
    fi
done

tmpdir=$(mktemp -d)
tmp="$tmpdir/shuyuan_status"
trap 'rm -rf "$tmpdir"' EXIT
if dump_nonempty "$SYS" /system/bin/shuyuan_status "$tmp"; then
    say_ok "已导出 shuyuan_status（$(stat -c '%s' "$tmp") B）"
else
    say_fail "无法导出 /system/bin/shuyuan_status"
    echo "[RESULT] FAIL: $fail 项" >&2
    exit 1
fi

if readelf -h "$tmp" > "$tmpdir/readelf_header.txt" 2>&1 \
    && grep -q 'ELF64' "$tmpdir/readelf_header.txt"; then
    say_ok "shuyuan_status 是 ELF64 文件"
else
    say_fail "shuyuan_status 不是可解析的 ELF64 文件（疑似损坏或非 ELF 载荷）"
fi

# 首刷前必须能自证：pre-init 创建 /data/shuyuan，samgr.ready 后 boot cfg 拉起五层与 status。
if dump_nonempty "$SYS" /system/etc/init/shuyuan_token_init.cfg "$tmpdir/token.cfg" \
    && grep -Fq 'mkdir /data/shuyuan 0775 system system' "$tmpdir/token.cfg"; then
    say_ok "shuyuan_token_init.cfg 预建 /data/shuyuan（system:system 0775）"
else
    say_fail "shuyuan_token_init.cfg 无法导出或未预建 /data/shuyuan（干净 /data 上敬止审计会失败）"
fi

if dump_nonempty "$SYS" /system/etc/init/shuyuan_verify.cfg "$tmpdir/verify.cfg" \
    && grep -Eq '"name"[[:space:]]*:[[:space:]]*"shuyuan_status_boot"' "$tmpdir/verify.cfg" \
    && grep -Eq '"secon"[[:space:]]*:[[:space:]]*"u:r:shuyuan_client:s0"' "$tmpdir/verify.cfg" \
    && grep -Fq '/system/bin/shuyuan_status' "$tmpdir/verify.cfg"; then
    say_ok "shuyuan_verify.cfg 配置了 shuyuan_status_boot（路径与 shuyuan_client 域）"
else
    say_fail "shuyuan_verify.cfg 缺少 shuyuan_status_boot / /system/bin/shuyuan_status / shuyuan_client 域配置"
fi

if dump_nonempty "$SYS" /system/etc/init/shuyuan_boot.cfg "$tmpdir/boot.cfg"; then
    boot_missing=""
    for svc in $SA_LAYERS; do
        grep -Eq "\"start[[:space:]]+${svc}_service\"" "$tmpdir/boot.cfg" \
            || boot_missing="$boot_missing ${svc}_service"
    done
    grep -Eq '"start[[:space:]]+shuyuan_status_boot"' "$tmpdir/boot.cfg" \
        || boot_missing="$boot_missing shuyuan_status_boot"
    if [ -z "$boot_missing" ]; then
        say_ok "shuyuan_boot.cfg 启动五层 SA 并拉起 shuyuan_status_boot"
    else
        say_fail "shuyuan_boot.cfg 缺少启动项:$boot_missing"
    fi
else
    say_fail "无法导出 /system/etc/init/shuyuan_boot.cfg（首启不会拉起五层 SA 与自证服务）"
fi

for svc in $SA_LAYERS; do
    if dump_nonempty "$SYS" "/system/etc/init/${svc}_service.cfg" "$tmpdir/${svc}.cfg" \
        && grep -Eq "\"name\"[[:space:]]*:[[:space:]]*\"${svc}_service\"" "$tmpdir/${svc}.cfg" \
        && grep -Fq "/system/profile/${svc}_service.json" "$tmpdir/${svc}.cfg"; then
        say_ok "${svc}_service.cfg 定义 ${svc}_service 并指向对应 profile"
    else
        say_fail "${svc}_service.cfg 缺少 ${svc}_service 服务定义或 profile 路径"
    fi
done

# 当前源码特征串：防止再把 12-03 旧库当当前镜像刷（审计落盘与 WAL 路径）。
if dump_nonempty "$SYS" /system/lib64/libjingzhi_service.z.so "$tmpdir/jingzhi.so" \
    && LC_ALL=C grep -aq '/data/shuyuan/jingzhi' "$tmpdir/jingzhi.so"; then
    say_ok "libjingzhi_service 含 /data/shuyuan/jingzhi（审计落盘版）"
else
    say_fail "libjingzhi_service 无法导出或不含 /data/shuyuan/jingzhi，疑似旧用户态镜像"
fi
if dump_nonempty "$SYS" /system/lib64/liblingzhong_service.z.so "$tmpdir/lingzhong.so" \
    && LC_ALL=C grep -aq '/data/shuyuan/closure.wal' "$tmpdir/lingzhong.so"; then
    say_ok "liblingzhong_service 含 /data/shuyuan/closure.wal（WAL 版）"
else
    say_fail "liblingzhong_service 无法导出或不含 /data/shuyuan/closure.wal，疑似旧用户态镜像"
fi

if readelf -d "$tmp" > "$tmpdir/readelf_dynamic.txt" 2>/dev/null; then
    needed_count=0
    while IFS= read -r lib; do
        [ -n "$lib" ] || continue
        needed_count=$((needed_count + 1))
        found=""
        for dir in /system/lib64 /system/lib64/chipset-pub-sdk /system/lib; do
            if exists_payload "$SYS" "$dir/$lib"; then
                found="$dir"
                break
            fi
        done
        if [ -n "$found" ]; then
            say_ok "shuyuan_status 依赖 $lib -> $found"
        else
            say_fail "shuyuan_status 依赖 $lib 在 /system/lib64、chipset-pub-sdk、/system/lib 均缺失、链接悬空或不是非空普通文件"
        fi
    done < <(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' "$tmpdir/readelf_dynamic.txt")
    if [ "$needed_count" -eq 0 ]; then
        say_fail "shuyuan_status 动态段未列出任何 NEEDED 库，无法确认运行依赖"
    fi
else
    say_fail "shuyuan_status 动态段无法解析（readelf -d 失败），无法确认 NEEDED 库"
fi

if [ "$fail" -ne 0 ]; then
    echo "[RESULT] FAIL: $fail 项；镜像不具备 P0 五层查询载荷" >&2
    exit 1
fi

echo "[RESULT] PASS: 3A6000 P0 镜像载荷完整（五层 cfg/profile/库、boot 启动序列、首启自证、shuyuan_status ELF 及全部 NEEDED 库）"