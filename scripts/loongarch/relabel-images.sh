#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 给已构建的 QEMU LoongArch 镜像补 SELinux 标签，产出可直接 enforcing 启动的一组镜像。
# 背景：产品构建路径没有把 file_contexts 应用到 system.img / vendor.img，
#       镜像里系统文件全是 unlabeled，enforcing 下 init 连 sa_main 的 entrypoint 都过不去。
#       本脚本是对照实验的固化版本：rdump 保结构 → e2fsdroid 重打标签 → 可选切 enforcing。
#
# 用法：
#   bash relabel-images.sh <OUT_DIR> <DST_DIR> [--enforce] [--native-cfg <cfg 文件>]
#   OUT_DIR   构建输出目录，例如 /root/oh/out/qemu-loongarch64-linux
#   DST_DIR   产物目录，脚本会生成 <DST_DIR>/packages/phone/images/
#   --enforce 把 SELINUX= 改成 enforcing，并用构建产物的 policy.31 覆盖镜像内策略
#   --native-cfg 额外把验证客户端 cfg 放进 /system/etc/init/（需与 --enforce 配套）
set -euo pipefail

OUT_DIR=${1:?用法: relabel-images.sh <OUT_DIR> <DST_DIR> [--enforce] [--native-cfg CFG]}
DST_DIR=${2:?用法: relabel-images.sh <OUT_DIR> <DST_DIR> [--enforce] [--native-cfg CFG]}
shift 2

ENFORCE=0
NATIVE_CFG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --enforce) ENFORCE=1; shift ;;
        --native-cfg) NATIVE_CFG=${2:?--native-cfg 需要文件路径}; shift 2 ;;
        *) echo "error: 未知参数 $1" >&2; exit 1 ;;
    esac
done

SRC_IMG=$OUT_DIR/packages/phone/images
FC=$OUT_DIR/obj/base/security/selinux_adapter/file_contexts.bin
POLICY=$OUT_DIR/obj/base/security/selinux_adapter/policy.31
E2=$OUT_DIR/clang_x64/thirdparty/e2fsprogs/e2fsdroid
export LD_LIBRARY_PATH=$OUT_DIR/clang_x64/thirdparty/selinux:$OUT_DIR/clang_x64/thirdparty/pcre2

for f in "$SRC_IMG/system.img" "$FC" "$E2"; do
    [ -e "$f" ] || { echo "error: 缺少 $f" >&2; exit 1; }
done
if [ "$ENFORCE" -eq 1 ] && [ ! -f "$POLICY" ]; then
    echo "error: --enforce 需要 $POLICY（先编 build_policy）" >&2
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
DST_IMG=$DST_DIR/packages/phone/images
mkdir -p "$DST_IMG"

# repack <源镜像> <目标镜像> <挂载点>
# 挂载点只影响 file_contexts 的匹配前缀，不影响镜像内布局：
#   system 的树内已有 system/ 前缀 → -a /；vendor 内容直接落在根 → -a /vendor
repack() {
    local src=$1 dst=$2 mountpoint=$3 root
    root=$WORK/root-$(basename "$dst")
    rm -rf "$root"
    mkdir -p "$root"
    debugfs -R "rdump / $root" "$src" >/dev/null 2>&1
    rm -rf "$root/lost+found"

    if [ "$(basename "$dst")" = "system.img" ] && [ "$ENFORCE" -eq 1 ]; then
        sed -i 's/^SELINUX=.*/SELINUX=enforcing/' "$root/system/etc/selinux/config"
        cp -f "$POLICY" "$root/system/etc/selinux/targeted/policy/policy.31"
        if [ -n "$NATIVE_CFG" ]; then
            cp -f "$NATIVE_CFG" "$root/system/etc/init/shuyuan_native.cfg"
        fi
    fi

    rm -f "$dst"
    truncate -s 100M "$dst"
    mke2fs -q -t ext4 -b 4096 -O ^has_journal -I 256 -m 0 "$dst" 25600 >/dev/null
    "$E2" -e -S "$FC" -f "$root" -a "$mountpoint" "$dst" >"$WORK/$(basename "$dst").log" 2>&1
    echo "repack $(basename "$dst") -> $dst"
}

repack "$SRC_IMG/system.img" "$DST_IMG/system.img" /
if [ -f "$SRC_IMG/vendor.img" ]; then
    repack "$SRC_IMG/vendor.img" "$DST_IMG/vendor.img" /vendor
fi
for f in updater.img userdata.img ramdisk.img vmlinuz.efi; do
    cp -f "$SRC_IMG/$f" "$DST_IMG/$f"
done

echo "=== 抽样校验"
for p in /system/bin/sa_main /bin/init; do
    printf 'system%s -> ' "$p"
    debugfs -R "ea_list $p" "$DST_IMG/system.img" 2>/dev/null | sed -n '2p'
done
printf 'vendor/etc/fstab -> '
debugfs -R "ea_list /etc/fstab.qemu.loongarch64.linux" "$DST_IMG/vendor.img" 2>/dev/null | sed -n '2p'
if [ "$ENFORCE" -eq 1 ]; then
    printf 'config -> '
    debugfs -R "cat /system/etc/selinux/config" "$DST_IMG/system.img" 2>/dev/null | grep -i '^SELINUX' || true
fi
echo "done: $DST_IMG"
