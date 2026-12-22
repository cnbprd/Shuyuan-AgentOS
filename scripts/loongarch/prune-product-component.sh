#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 从产品配置（或其 inherit 文件）里裁掉源码树不存在的组件。
#
# 背景：vendor/loongson/ls3a5000 继承 productdefine/common/inherit/chipset_common.json，
# 其中 global/font_manager 在本基线的 manifest 里没有对应仓库（global_font_manager），
# 预加载会报 "find component font_manager failed"。
#
# 这是打通真机首启的临时裁剪，不是长期方案；字体服务要单独补仓库。
# 幂等：组件已不存在时直接返回，不重写、不创建备份；改前备份 .before-prune。
# 写前校验产品配置结构与子系统/组件项，失败零修改；写回使用同目录临时文件 +
# fsync + 原子替换并保留原 mode。
#
# 用法：bash scripts/loongarch/prune-product-component.sh <CONFIG_JSON> <COMPONENT>

set -e

if [ "$#" -ne 2 ]; then
    echo "用法: prune-product-component.sh <CONFIG_JSON> <COMPONENT>" >&2
    exit 2
fi

CFG="$1"
COMPONENT="$2"

if [ -z "$CFG" ]; then
    echo "错误：配置路径不能为空" >&2
    exit 2
fi
if [ -z "$COMPONENT" ]; then
    echo "错误：组件名不能为空" >&2
    exit 2
fi
if [ -L "$CFG" ]; then
    echo "错误：配置路径是符号链接，拒绝处理：$CFG" >&2
    exit 1
fi
if [ ! -f "$CFG" ]; then
    echo "配置不存在：$CFG" >&2
    exit 1
fi

python3 - "$CFG" "$COMPONENT" <<'PY'
import json
import os
import shutil
import stat
import sys
import tempfile

path, component = sys.argv[1], sys.argv[2]


def fail(msg):
    print("错误：%s" % msg, file=sys.stderr)
    raise SystemExit(1)


if os.path.islink(path) or not os.path.isfile(path):
    fail("配置不是普通文件或为符号链接：%s" % path)

try:
    with open(path, encoding="utf-8") as fp:
        raw = fp.read()
except UnicodeDecodeError as exc:
    fail("产品配置不是 UTF-8 文本：%s (%s)" % (path, exc))
except OSError as exc:
    fail("读取产品配置失败：%s (%s)" % (path, exc))
try:
    cfg = json.loads(raw)
except json.JSONDecodeError as exc:
    fail("产品配置不是合法 JSON：%s (%s)" % (path, exc))

if not isinstance(cfg, dict):
    fail("产品配置顶层不是 JSON 对象：%s" % path)

if "subsystems" in cfg:
    subsystems = cfg["subsystems"]
    if not isinstance(subsystems, list):
        fail("产品配置 subsystems 不是数组：%s" % path)
else:
    subsystems = []

for idx, item in enumerate(subsystems):
    if not isinstance(item, dict):
        fail("subsystems[%d] 不是对象：%s" % (idx, path))
    name = item.get("subsystem")
    if not isinstance(name, str) or not name:
        fail("subsystems[%d].subsystem 不是非空字符串：%s" % (idx, path))
    if "components" in item:
        comps = item["components"]
        if not isinstance(comps, list):
            fail("subsystems[%d].components 不是数组：%s" % (idx, path))
        for cidx, comp in enumerate(comps):
            if (not isinstance(comp, dict)
                    or not isinstance(comp.get("component"), str)
                    or not comp.get("component")):
                fail("subsystems[%d].components[%d] 不是含 component 非空字符串的对象：%s"
                     % (idx, cidx, path))

removed = 0
for item in subsystems:
    if "components" not in item:
        continue
    comps = item["components"]
    kept = [c for c in comps if c["component"] != component]
    if len(kept) != len(comps):
        item["components"] = kept
        removed += len(comps) - len(kept)

if removed == 0:
    print("%s 中未找到 %s，无需裁剪" % (path, component))
    raise SystemExit(0)

try:
    payload = (json.dumps(cfg, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
except UnicodeEncodeError as exc:
    fail("产品配置包含无法编码为 UTF-8 的字符，未修改文件：%s (%s)" % (path, exc))

backup = path + ".before-prune"
if os.path.lexists(backup):
    try:
        bst = os.lstat(backup)
    except OSError as exc:
        fail("检查备份路径失败，未修改产品配置：%s (%s)" % (backup, exc))
    if stat.S_ISLNK(bst.st_mode) or not stat.S_ISREG(bst.st_mode):
        fail("备份路径是符号链接或非普通文件，拒绝写入：%s" % backup)
else:
    try:
        shutil.copy2(path, backup)
    except OSError as exc:
        fail("创建备份失败，未修改产品配置：%s (%s)" % (backup, exc))

directory = os.path.dirname(os.path.abspath(path)) or "."
try:
    mode = stat.S_IMODE(os.stat(path).st_mode)
    fd, tmp = tempfile.mkstemp(prefix=".shuyuan-prune-", dir=directory)
except OSError as exc:
    fail("创建临时文件失败，未修改产品配置：%s (%s)" % (path, exc))

try:
    with os.fdopen(fd, "wb") as fp:
        fp.write(payload)
        fp.flush()
        os.fsync(fp.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)
    tmp = None
except OSError as exc:
    fail("写入产品配置失败：%s (%s)" % (path, exc))
finally:
    if tmp:
        try:
            os.unlink(tmp)
        except OSError:
            pass

print("已从 %s 移除 %d 处组件 %s（备份 %s）" % (path, removed, component, backup))
PY
