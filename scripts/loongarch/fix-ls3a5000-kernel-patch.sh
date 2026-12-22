#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 修正 ls3a5000 板级 HDF 内核补丁与当前 linux-5.10 源码的 hid.h 上下文错位。
#
# 现象：patch_hdf.sh 报
#   patching file include/linux/hid.h
#   Hunk #1 FAILED at 622.
# 原因：补丁期望 debug_wait 之后直接是结构体结束，实际源码后面还有
#   struct kref ref; / unsigned int id;，上下文对不上。
#
# 做法：把 include/linux/hid.h 段里 “debug_wait; + void *input_dev; 然后 };”
# 的上下文改成 “+ void *input_dev; 然后 struct kref ref;”。幂等，改前备份。
# 只认 hid.h 段内恰好一处目标上下文；段外伪造、重复或新旧并存时拒绝猜测。
#
# 用法：bash scripts/loongarch/fix-ls3a5000-kernel-patch.sh [PATCH_FILE]

set -e

PATCH_FILE="${1:-/root/oh/kernel/linux/patches/linux-5.10/ls3a5000_patch/hdf.patch}"

if [ -L "$PATCH_FILE" ]; then
    echo "错误：补丁路径是符号链接，拒绝处理：$PATCH_FILE" >&2
    exit 1
fi
if [ ! -f "$PATCH_FILE" ]; then
    echo "补丁不存在：$PATCH_FILE" >&2
    exit 1
fi

python3 - "$PATCH_FILE" <<'PY'
import os
import shutil
import stat
import sys
import tempfile

path = sys.argv[1]


def fail(msg, code=1):
    print("错误：%s" % msg, file=sys.stderr)
    raise SystemExit(code)


if os.path.islink(path) or not os.path.isfile(path):
    fail("补丁路径不是普通文件或为符号链接：%s" % path)

try:
    with open(path, encoding="utf-8", newline="") as fp:
        text = fp.read()
except (OSError, UnicodeDecodeError) as exc:
    fail("读取补丁失败或不是 UTF-8 文本：%s (%s)" % (path, exc))

old = (" \twait_queue_head_t debug_wait;\n"
       "+\tvoid *input_dev;\n"
       " };\n"
       " \n"
       " #define to_hid_device")
new = (" \twait_queue_head_t debug_wait;\n"
       "+\tvoid *input_dev;\n"
       " \tstruct kref\t\t\tref;\n"
       " \n"
       " #define to_hid_device")

header = "diff --git a/include/linux/hid.h b/include/linux/hid.h"
start = text.find(header)
if start == -1:
    fail("未找到 include/linux/hid.h 的 diff 段，请人工核对：%s" % path, 2)
if text.find(header, start + len(header)) != -1:
    fail("include/linux/hid.h 的 diff 段出现多次，拒绝猜测修改：%s" % path)

next_diff = text.find("\ndiff --git ", start + len(header))
section = text[start:] if next_diff == -1 else text[start:next_diff]

if not any(line.startswith("@@ ") and "struct hid_device" in line
           for line in section.splitlines()):
    fail("hid.h diff 段未定位到 struct hid_device hunk，请人工核对：%s" % path, 2)

old_total = text.count(old)
new_total = text.count(new)
old_sec = section.count(old)
new_sec = section.count(new)

if old_total != old_sec or new_total != new_sec:
    fail("hid.h 目标上下文在 hid.h 段外也有出现（old=%d/%d, new=%d/%d），"
         "无法确定应改哪一处，拒绝修改：%s"
         % (old_sec, old_total, new_sec, new_total, path))

if old_sec == 0 and new_sec == 1 and new_total == 1:
    print("已修正，无需重复处理：%s" % path)
    raise SystemExit(0)

if old_sec and new_sec:
    fail("hid.h 段同时存在修复前/后上下文（old=%d, new=%d），"
         "补丁可能被重复追加或只改了一半，拒绝静默跳过：%s"
         % (old_sec, new_sec, path))

if old_sec == 0 and new_sec == 0:
    fail("未找到预期上下文，请人工核对：%s" % path, 2)

if old_sec != 1 or new_sec != 0:
    fail("hid.h 段目标上下文数量异常（old=%d, new=%d），"
         "请人工核对，拒绝只改其中一处：%s" % (old_sec, new_sec, path))

new_text = text.replace(old, new, 1)
if new_text.count(old) != 0 or new_text.count(new) != 1:
    fail("内部校验失败：替换后上下文计数异常，未写入：%s" % path)

backup = path + ".before-fix"
if os.path.islink(backup) or os.path.isdir(backup):
    fail("备份路径是符号链接或目录，拒绝覆盖写入：%s" % backup)
if not os.path.lexists(backup):
    try:
        shutil.copy2(path, backup)
    except OSError as exc:
        fail("创建备份失败，未修改补丁：%s (%s)" % (backup, exc))

directory = os.path.dirname(os.path.abspath(path)) or "."
try:
    mode = stat.S_IMODE(os.stat(path).st_mode)
    fd, tmp = tempfile.mkstemp(prefix=".shuyuan-hdfpatch-", dir=directory)
except OSError as exc:
    fail("创建临时文件失败，未修改补丁：%s (%s)" % (path, exc))

try:
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as fp:
        fp.write(new_text)
        fp.flush()
        os.fsync(fp.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)
    tmp = None
except OSError as exc:
    fail("写入修正后补丁失败：%s (%s)" % (path, exc))
finally:
    if tmp:
        try:
            os.unlink(tmp)
        except OSError:
            pass

print("已修正 hid.h 上下文：%s（备份 %s）" % (path, backup))
PY