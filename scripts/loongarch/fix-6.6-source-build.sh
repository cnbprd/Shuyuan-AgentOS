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
#   写前预检全部已存在目标与备份路径，任一失败零修改；备份已存在时保留，
#   写回使用同目录临时文件 + fsync + 原子替换并保留 mode。

set -e

if [ "$#" -gt 1 ]; then
    echo "用法: fix-6.6-source-build.sh [ROOT]" >&2
    exit 2
fi
if [ "$#" -eq 1 ]; then
    if [ -z "$1" ]; then
        echo "错误：ROOT 路径不能为空" >&2
        exit 2
    fi
    ROOT="$1"
else
    ROOT="/root/oh"
fi

if [ ! -d "$ROOT" ]; then
    echo "错误：ROOT 不存在或不是目录：$ROOT" >&2
    exit 1
fi

python3 - "$ROOT" <<'PY'
import os
import re
import shutil
import stat
import sys
import tempfile

ROOT = sys.argv[1]
TREE1 = os.path.join(ROOT, "kernel/linux/linux-6.6")
TREE2 = os.path.join(ROOT, "out/kernel/src_tmp/linux-6.6")
EFI1 = os.path.join(ROOT, "device/board/loongson/ls3a5000/kernel/make-efi-image.sh")

LEGACY_EFI_LINE = '    mkfs.vfat -F 32 -n EFI efi.img || error "Failed to create FAT32 filesystem"'
EFI_NEW_LINES = [
    "    if command -v mkfs.vfat >/dev/null 2>&1; then",
    '        mkfs.vfat -F 32 -n EFI efi.img || error "Failed to create FAT32 filesystem"',
    "    else",
    "        # mkfs.vfat 不可用时用 mtools 的 mformat 直接格式化镜像文件（不是块设备）",
    '        mformat -F -i efi.img -v EFI :: || error "Failed to create FAT32 filesystem via mformat"',
    "    fi",
]


class TransformError(Exception):
    pass


def fail(msg):
    print("错误：%s" % msg, file=sys.stderr)
    raise SystemExit(1)


def transform_page_flags(raw):
    out = raw.replace(b"PAGEFLAG_FALSE(XPMReadonly)",
                      b"PAGEFLAG_FALSE(XPMReadonly, xpm_readonly)")
    out = out.replace(b"PAGEFLAG_FALSE(XPMWritetainted)",
                      b"PAGEFLAG_FALSE(XPMWritetainted, xpm_writetainted)")
    return out


def transform_mmflags(raw):
    out = raw.replace(b"IF_HAVE_PG_ARCH_X(xpm_readonly)",
                      b"IF_HAVE_PG_XPM_INTEGRITY(xpm_readonly)")
    out = out.replace(b"IF_HAVE_PG_ARCH_X(xpm_writetainted)",
                      b"IF_HAVE_PG_XPM_INTEGRITY(xpm_writetainted)")
    return out


def transform_kvm_feature(raw):
    return re.sub(rb"\bKVM_FEATURE_IPI\b", b"KVM_FEATURE_PV_IPI", raw)


def split_eol(line):
    if line.endswith("\r\n"):
        return line[:-2], "\r\n"
    if line.endswith("\n"):
        return line[:-1], "\n"
    if line.endswith("\r"):
        return line[:-1], "\r"
    return line, ""


def transform_efi_image(raw):
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise TransformError("不是 UTF-8 文本 (%s)" % exc)
    lines = text.splitlines(keepends=True)
    out = []
    patched = 0
    fixed_marker = False
    suspicious_legacy = False
    for line in lines:
        body, eol = split_eol(line)
        if body.rstrip() == LEGACY_EFI_LINE:
            block_eol = eol or "\n"
            for idx, new_line in enumerate(EFI_NEW_LINES):
                if idx < len(EFI_NEW_LINES) - 1:
                    out.append(new_line + block_eol)
                else:
                    out.append(new_line + eol)
            patched += 1
            continue
        stripped = body.strip()
        if stripped.startswith("mformat -F -i efi.img"):
            fixed_marker = True
        if "mkfs.vfat -F 32 -n EFI efi.img" in body:
            suspicious_legacy = True
        out.append(line)
    if patched:
        return "".join(out).encode("utf-8")
    if fixed_marker:
        return raw
    if suspicious_legacy:
        raise TransformError("包含未识别的 mkfs.vfat 调用形态，拒绝猜测修改")
    return raw


TARGETS = [
    ("已修 page-flags", os.path.join(TREE1, "include/linux/page-flags.h"), transform_page_flags),
    ("已修 mmflags", os.path.join(TREE1, "include/trace/events/mmflags.h"), transform_mmflags),
    ("已修 KVM feature", os.path.join(TREE1, "arch/loongarch/kvm/exit.c"), transform_kvm_feature),
    ("已修 page-flags", os.path.join(TREE2, "include/linux/page-flags.h"), transform_page_flags),
    ("已修 mmflags", os.path.join(TREE2, "include/trace/events/mmflags.h"), transform_mmflags),
    ("已修 KVM feature", os.path.join(TREE2, "arch/loongarch/kvm/exit.c"), transform_kvm_feature),
    ("已修 EFI 镜像打包", EFI1, transform_efi_image),
    ("已修 EFI 镜像打包", os.path.join(TREE2, "make-efi-image.sh"), transform_efi_image),
]

found = 0
updates = []
for label, path, transform in TARGETS:
    if not os.path.lexists(path):
        continue
    found += 1
    if os.path.islink(path) or not os.path.isfile(path):
        fail("目标不是普通文件或为符号链接：%s" % path)
    try:
        with open(path, "rb") as fp:
            raw = fp.read()
    except OSError as exc:
        fail("读取目标失败：%s (%s)" % (path, exc))
    try:
        new_raw = transform(raw)
    except TransformError as exc:
        fail("%s：%s" % (path, exc))
    if new_raw == raw:
        continue
    try:
        mode = stat.S_IMODE(os.stat(path).st_mode)
    except OSError as exc:
        fail("读取目标属性失败：%s (%s)" % (path, exc))
    backup = path + ".before-fix"
    backup_needed = False
    if os.path.lexists(backup):
        try:
            bst = os.lstat(backup)
        except OSError as exc:
            fail("检查备份路径失败：%s (%s)" % (backup, exc))
        if stat.S_ISLNK(bst.st_mode) or not stat.S_ISREG(bst.st_mode):
            fail("备份路径是符号链接或非普通文件，拒绝写入：%s" % backup)
    else:
        backup_needed = True
    updates.append({"label": label, "path": path, "new": new_raw,
                    "mode": mode, "backup": backup, "backup_needed": backup_needed})

if found == 0:
    fail("未找到可修复的 linux-6.6 目标文件：%s" % ROOT)

if not updates:
    raise SystemExit(0)

for u in updates:
    if not u["backup_needed"]:
        continue
    try:
        shutil.copy2(u["path"], u["backup"])
    except OSError as exc:
        fail("创建备份失败，未修改目标：%s (%s)" % (u["backup"], exc))

staged = []
try:
    for u in updates:
        directory = os.path.dirname(os.path.abspath(u["path"])) or "."
        try:
            fd, tmp = tempfile.mkstemp(prefix=".shuyuan-fix66-", dir=directory)
        except OSError as exc:
            fail("创建临时文件失败，未修改目标：%s (%s)" % (u["path"], exc))
        staged.append([tmp, u])
        try:
            with os.fdopen(fd, "wb") as fp:
                fp.write(u["new"])
                fp.flush()
                os.fsync(fp.fileno())
            os.chmod(tmp, u["mode"])
        except OSError as exc:
            fail("写入临时文件失败，未修改目标：%s (%s)" % (u["path"], exc))
    for item in staged:
        tmp, u = item
        try:
            os.replace(tmp, u["path"])
        except OSError as exc:
            fail("替换目标失败：%s (%s)" % (u["path"], exc))
        item[0] = None
        print("%s：%s" % (u["label"], u["path"]))
finally:
    for item in staged:
        tmp = item[0]
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
PY

echo "下一步：重新执行 ls3a5000_min 的 6.6 构建（内核目标会增量重编受影响的文件）。"