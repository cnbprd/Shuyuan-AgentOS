#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 修 linux-6.6 源码树自带的编译错误（manifest 固定版本的三处源码不一致）。
#
# 1) include/linux/page-flags.h：CONFIG_SECURITY_XPM 关闭时，
#    PAGEFLAG_FALSE(XPMReadonly) 只给了一个参数，而 6.6 的宏要求两个：
#      macro "PAGEFLAG_FALSE" requires 2 arguments, but only 1 given
# 2) include/trace/events/mmflags.h：XPM 页标志用 IF_HAVE_PG_ARCH_X 展开，
#    但 PG_xpm_* 枚举只在 CONFIG_SECURITY_XPM 下定义（该符号在本树没有 Kconfig，
#    实际恒为关闭），导致 PG_xpm_readonly/PG_xpm_writetainted 未声明。
#    改用同文件已有的 IF_HAVE_PG_XPM_INTEGRITY 守卫。
# 3) arch/loongarch/kvm/exit.c：CPUCFG_KVM_FEATURE 返回 KVM_FEATURE_IPI，
#    但头文件里只有 KVM_FEATURE_PV_IPI（BIT(1)），属拼写漂移。
# 4) make-efi-image.sh：只调用 mkfs.vfat 格式化 efi.img。宿主没有 dosfstools 时
#    改用 mtools 的 mformat 直接格式化镜像文件（不是块设备），逻辑等价。
#
# 用法：bash scripts/loongarch/fix-6.6-source-build.sh [ROOT]
#   ROOT 默认 /root/oh；同时修源码树与 out/kernel/src_tmp 的已复制副本。

set -e

ROOT="${1:-/root/oh}"

fix_page_flags() {
    local f="$1"
    if [ ! -f "$f" ]; then
        return 0
    fi
    if grep -q 'PAGEFLAG_FALSE(XPMReadonly)' "$f"; then
        cp -a "$f" "$f.before-fix"
        sed -i \
            -e 's/PAGEFLAG_FALSE(XPMReadonly)/PAGEFLAG_FALSE(XPMReadonly, xpm_readonly)/' \
            -e 's/PAGEFLAG_FALSE(XPMWritetainted)/PAGEFLAG_FALSE(XPMWritetainted, xpm_writetainted)/' \
            "$f"
        echo "已修 page-flags：$f"
    fi
}

fix_mmflags() {
    local f="$1"
    if [ ! -f "$f" ]; then
        return 0
    fi
    if grep -q 'IF_HAVE_PG_ARCH_X(xpm_readonly)' "$f"; then
        cp -a "$f" "$f.before-fix"
        sed -i \
            -e 's/IF_HAVE_PG_ARCH_X(xpm_readonly)/IF_HAVE_PG_XPM_INTEGRITY(xpm_readonly)/' \
            -e 's/IF_HAVE_PG_ARCH_X(xpm_writetainted)/IF_HAVE_PG_XPM_INTEGRITY(xpm_writetainted)/' \
            "$f"
        echo "已修 mmflags：$f"
    fi
}

fix_kvm_feature() {
    local f="$1"
    if [ ! -f "$f" ]; then
        return 0
    fi
    if grep -q 'KVM_FEATURE_IPI' "$f"; then
        cp -a "$f" "$f.before-fix"
        sed -i 's/KVM_FEATURE_IPI\b/KVM_FEATURE_PV_IPI/g' "$f"
        echo "已修 KVM feature：$f"
    fi
}

fix_efi_image() {
    local f="$1"
    if [ ! -f "$f" ]; then
        return 0
    fi
    if grep -q 'mformat -F -i efi.img' "$f"; then
        return 0
    fi
    if ! grep -q 'mkfs.vfat -F 32 -n EFI efi.img' "$f"; then
        return 0
    fi
    cp -a "$f" "$f.before-fix"
    python3 - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '    mkfs.vfat -F 32 -n EFI efi.img || error "Failed to create FAT32 filesystem"'
new = '''    if command -v mkfs.vfat >/dev/null 2>&1; then
        mkfs.vfat -F 32 -n EFI efi.img || error "Failed to create FAT32 filesystem"
    else
        # mkfs.vfat 不可用时用 mtools 的 mformat 直接格式化镜像文件（不是块设备）
        mformat -F -i efi.img -v EFI :: || error "Failed to create FAT32 filesystem via mformat"
    fi'''
if old not in s:
    raise SystemExit("efi-image pattern not found")
open(p, "w").write(s.replace(old, new, 1))
PY
    echo "已修 EFI 镜像打包：$f"
}

for BASE in "$ROOT/kernel/linux/linux-6.6" "$ROOT/out/kernel/src_tmp/linux-6.6"; do
    fix_page_flags "$BASE/include/linux/page-flags.h"
    fix_mmflags "$BASE/include/trace/events/mmflags.h"
    fix_kvm_feature "$BASE/arch/loongarch/kvm/exit.c"
done

# make-efi-image.sh 的模板在板级目录，不在内核源码树；build_kernel.sh 会把它复制到 src_tmp。
fix_efi_image "$ROOT/device/board/loongson/ls3a5000/kernel/make-efi-image.sh"
fix_efi_image "$ROOT/out/kernel/src_tmp/linux-6.6/make-efi-image.sh"

echo "下一步：重新执行 ls3a5000_min 的 6.6 构建（内核目标会增量重编受影响的文件）。"
