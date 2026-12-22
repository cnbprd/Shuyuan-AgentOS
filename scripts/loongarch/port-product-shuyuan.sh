#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 把枢元子系统接进某个产品配置（默认龙芯 ls3a5000 真机产品）。
#
# 背景：QEMU 产品 vendor/ohemu/qemu_loongarch64_linux_min/config.json 里列了
# 枢元八个组件；龙芯真机产品 vendor/loongson/ls3a5000/config.json 没有，
# 直接编译出来的真机镜像不会包含五层 SA 与验证客户端。
#
# 幂等：已存在 shuyuan 子系统时只补齐缺失组件，不重复插入；已齐全时不重写、
# 不创建备份；改前备份 .before-shuyuan。写前校验产品配置结构与唯一 shuyuan
# 子系统，失败零修改；写回使用同目录临时文件 + fsync + 原子替换。
#
# 用法：bash scripts/loongarch/port-product-shuyuan.sh [OHOS_ROOT] [PRODUCT_CONFIG]

set -e

OHOS_ROOT="${1:-/root/oh}"
PRODUCT_CFG="${2:-$OHOS_ROOT/vendor/loongson/ls3a5000/config.json}"

if [ -L "$PRODUCT_CFG" ]; then
    echo "错误：产品配置是符号链接，拒绝处理：$PRODUCT_CFG" >&2
    exit 1
fi
if [ ! -f "$PRODUCT_CFG" ]; then
    echo "产品配置不存在：$PRODUCT_CFG" >&2
    exit 1
fi

python3 - "$PRODUCT_CFG" <<'PY'
import json
import os
import shutil
import stat
import sys
import tempfile

path = sys.argv[1]
components = [
    "lingtai",
    "jianguan",
    "heming",
    "lingzhong",
    "jingzhi",
    "shuyuan_init",
    "shuyuan_status",
    "shuyuan_demo_client",
]


def fail(msg):
    print("错误：%s" % msg, file=sys.stderr)
    raise SystemExit(1)


if os.path.islink(path) or not os.path.isfile(path):
    fail("产品配置不是普通文件或为符号链接：%s" % path)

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
    cfg["subsystems"] = subsystems

matches = []
for idx, item in enumerate(subsystems):
    if not isinstance(item, dict):
        fail("subsystems[%d] 不是对象：%s" % (idx, path))
    name = item.get("subsystem")
    if not isinstance(name, str) or not name:
        fail("subsystems[%d].subsystem 不是非空字符串：%s" % (idx, path))
    if name == "shuyuan":
        matches.append(item)

if len(matches) > 1:
    fail("产品配置存在 %d 个 shuyuan 子系统，拒绝猜测修改：%s"
         % (len(matches), path))

if matches:
    target = matches[0]
    if "components" in target:
        existing = target["components"]
        if not isinstance(existing, list):
            fail("shuyuan.components 不是数组：%s" % path)
        for cidx, comp in enumerate(existing):
            if (not isinstance(comp, dict)
                    or not isinstance(comp.get("component"), str)
                    or not comp.get("component")):
                fail("shuyuan.components[%d] 不是含 component 非空字符串的对象：%s"
                     % (cidx, path))
    else:
        existing = []
        target["components"] = existing
else:
    target = {"subsystem": "shuyuan", "components": []}
    existing = target["components"]
    subsystems.append(target)

have = {c["component"] for c in existing}
added = []
for name in components:
    if name not in have:
        existing.append({"component": name, "features": []})
        added.append(name)

print("产品配置：%s" % path)
print("新增组件：%s" % (", ".join(added) if added else "无（已齐全）"))
print("当前 shuyuan 组件数：%d / %d" % (len(existing), len(components)))

if not added:
    raise SystemExit(0)

new_text = json.dumps(cfg, ensure_ascii=False, indent=2) + "\n"
backup = path + ".before-shuyuan"
if os.path.islink(backup) or os.path.isdir(backup):
    fail("备份路径是符号链接或目录，拒绝写入：%s" % backup)
if not os.path.lexists(backup):
    try:
        shutil.copy2(path, backup)
    except OSError as exc:
        fail("创建备份失败，未修改产品配置：%s (%s)" % (backup, exc))

directory = os.path.dirname(os.path.abspath(path)) or "."
try:
    mode = stat.S_IMODE(os.stat(path).st_mode)
    fd, tmp = tempfile.mkstemp(prefix=".shuyuan-port-", dir=directory)
except OSError as exc:
    fail("创建临时文件失败，未修改产品配置：%s (%s)" % (path, exc))

try:
    with os.fdopen(fd, "w", encoding="utf-8") as fp:
        fp.write(new_text)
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
PY

echo
echo "下一步（真机镜像）："
echo "  cd $OHOS_ROOT && ./build.sh --product-name ls3a5000 --no-prebuilt-sdk --load-test-config false"
echo "注意：当前实际真机镜像产品是 ls3a5000_min（--product-name ls3a5000_min，build_selinux=true）；ls3a5000 全量产品当前基线不可编译且 build_selinux=false。"