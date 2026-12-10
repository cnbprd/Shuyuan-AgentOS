#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 只读检查：system/vendor 镜像配置是否把 --file_context 传给 mkextimage.py，
# 以及已构建镜像里的关键文件是否真的带 security.selinux 标签。
#
# 根因（已实证）：镜像配置缺 --file_context 时，mkextimage.py 不会给 e2fsdroid
# 拼 -S，镜像里的系统文件全是 unlabeled；不是在 e2fsdroid 或策略本身上出错。
#
# 用法：bash check-image-selinux.sh [OHOS_ROOT] [OUT_DIR]
set -euo pipefail

ROOT="${1:-/root/oh}"
OUT="${2:-}"
CONF_DIR="$ROOT/device/qemu/loongarch64_virt/linux/images"
MK="$ROOT/build/ohos/images/mkimage/mkextimage.py"
fail=0

say_fail() {
    echo "[FAIL] $*" >&2
    fail=$((fail + 1))
}

say_warn() {
    echo "[WARN] $*" >&2
}

say_ok() {
    echo "[PASS] $*"
}

[ -d "$CONF_DIR" ] || say_fail "找不到镜像配置目录：$CONF_DIR"

for name in system vendor; do
    conf="$CONF_DIR/${name}_image_conf.txt"
    if [ ! -f "$conf" ]; then
        say_fail "缺少 $conf"
        continue
    fi
    if grep -Eq '^[[:space:]]*--file_context[[:space:]]+obj/base/security/selinux_adapter/file_contexts\.bin([[:space:]]|$)' "$conf"; then
        say_ok "${name}_image_conf.txt 已带 --file_context"
    else
        say_fail "${name}_image_conf.txt 缺少有效 --file_context（这是 -S 不生效、镜像 unlabeled 的根因）"
    fi
done

if [ -f "$MK" ]; then
    if grep -q -- '-S' "$MK"; then
        say_ok "mkextimage.py 存在 -S 拼接路径"
    else
        say_fail "mkextimage.py 未找到 -S 拼接；版本可能已变，需重新核对"
    fi
else
    say_warn "未找到 $MK，跳过 mkextimage.py 检查"
fi

if [ -z "$OUT" ]; then
    for candidate in "$ROOT/out/qemu-loongarch64-linux" "$ROOT/out/ls3a5000"; do
        if [ -d "$candidate" ]; then
            OUT="$candidate"
            break
        fi
    done
fi

if [ -z "$OUT" ] || [ ! -d "$OUT" ]; then
    say_warn "未找到 out 目录，跳过镜像 xattr 实测；构建后请带 OUT_DIR 复跑"
else
    system_img=""
    vendor_img=""
    for candidate in "$OUT/packages/phone/images/system.img" "$OUT/system.img"; do
        [ -f "$candidate" ] && system_img="$candidate" && break
    done
    for candidate in "$OUT/packages/phone/images/vendor.img" "$OUT/vendor.img"; do
        [ -f "$candidate" ] && vendor_img="$candidate" && break
    done

    if ! command -v debugfs >/dev/null 2>&1; then
        say_warn "未安装 debugfs，跳过镜像 xattr 实测"
    else
        check_xattr() {
            img="$1"
            path="$2"
            expect="$3"
            out=$(debugfs -R "ea_list $path" "$img" 2>/dev/null || true)
            if echo "$out" | grep -q 'security.selinux' && echo "$out" | grep -q "$expect"; then
                say_ok "$(basename "$img") $path -> $expect"
            else
                say_fail "$(basename "$img") $path 未读到 security.selinux=$expect；实际：${out:-<空>}"
            fi
        }

        if [ -n "$system_img" ]; then
            check_xattr "$system_img" "/system/bin/init" "init_exec"
            check_xattr "$system_img" "/system/bin/sa_main" "samain_exec"
        else
            say_warn "未找到 system.img，跳过 system 镜像实测"
        fi
        if [ -n "$vendor_img" ]; then
            # vendor 里不一定叫 /etc/fstab：QEMU 树是 fstab.qemu.loongarch64.linux，
            # 3A6000 可能是 fstab.ls3a5000；按实际文件名逐个验，不能只赌一个路径。
            fstab_checked=0
            check_vendor_fstab() {
                path="$1"
                out=$(debugfs -R "ea_list $path" "$vendor_img" 2>/dev/null || true)
                case "$out" in
                    *"File not found"*|"") return 0 ;;
                esac
                fstab_checked=$((fstab_checked + 1))
                if echo "$out" | grep -q 'security.selinux' && echo "$out" | grep -q 'vendor_etc_file'; then
                    say_ok "vendor.img $path -> vendor_etc_file"
                else
                    say_fail "vendor.img $path 未读到 security.selinux=vendor_etc_file；实际：${out:-<空>}"
                fi
            }
            for path in /etc/fstab /etc/fstab.qemu.loongarch64.linux /etc/fstab.ls3a5000; do
                check_vendor_fstab "$path"
            done
            if [ "$fstab_checked" -eq 0 ]; then
                listing=$(debugfs -R "ls -l /etc" "$vendor_img" 2>/dev/null || true)
                while IFS= read -r path; do
                    [ -n "$path" ] && check_vendor_fstab "$path"
                done < <(printf '%s\n' "$listing" | awk '$NF ~ /^fstab/ {print "/etc/" $NF}')
            fi
            if [ "$fstab_checked" -eq 0 ]; then
                say_fail "vendor.img 的 /etc 下找不到 fstab*；无法证明 mount_fstab 用的文件带 vendor_etc_file"
            fi
        else
            say_warn "未找到 vendor.img，跳过 vendor 镜像实测"
        fi
    fi
fi

if [ "$fail" -ne 0 ]; then
    echo "[RESULT] FAIL: $fail 项；先修配置，再只重建 system/vendor 镜像，不要用事后 relabel 掩盖构建缺口" >&2
    exit 1
fi

echo "[RESULT] PASS: 配置与可见镜像标签检查通过"
