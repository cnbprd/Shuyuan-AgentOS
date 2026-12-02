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
# 做法：把补丁里 “+ void *input_dev; 然后 };” 的上下文改成
#   “+ void *input_dev; 然后 struct kref ref;”。幂等，改前备份。
#
# 用法：bash scripts/loongarch/fix-ls3a5000-kernel-patch.sh [PATCH_FILE]

set -e

PATCH_FILE="${1:-/root/oh/kernel/linux/patches/linux-5.10/ls3a5000_patch/hdf.patch}"

if [ ! -f "$PATCH_FILE" ]; then
    echo "补丁不存在：$PATCH_FILE" >&2
    exit 1
fi

python3 - "$PATCH_FILE" <<'PY'
import os
import shutil
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fp:
    text = fp.read()

old = "+\tvoid *input_dev;\n };\n \n #define to_hid_device"
new = "+\tvoid *input_dev;\n \tstruct kref\t\t\tref;\n \n #define to_hid_device"

if new in text:
    print("已修正，无需重复处理：%s" % path)
    raise SystemExit(0)

if old not in text:
    print("未找到预期上下文，请人工核对：%s" % path, file=sys.stderr)
    raise SystemExit(2)

backup = path + ".before-fix"
if not os.path.exists(backup):
    shutil.copy2(path, backup)

with open(path, "w", encoding="utf-8") as fp:
    fp.write(text.replace(old, new, 1))

print("已修正 hid.h 上下文：%s（备份 %s）" % (path, backup))
PY
