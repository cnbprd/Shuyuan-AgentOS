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
# 幂等：已存在 shuyuan 子系统时只补齐缺失组件，不重复插入；改前备份 .before-shuyuan。
#
# 用法：bash scripts/loongarch/port-product-shuyuan.sh [OHOS_ROOT] [PRODUCT_CONFIG]

set -e

OHOS_ROOT="${1:-/root/oh}"
PRODUCT_CFG="${2:-$OHOS_ROOT/vendor/loongson/ls3a5000/config.json}"

if [ ! -f "$PRODUCT_CFG" ]; then
    echo "产品配置不存在：$PRODUCT_CFG" >&2
    exit 1
fi

python3 - "$PRODUCT_CFG" <<'PY'
import json
import os
import shutil
import sys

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

with open(path, encoding="utf-8") as fp:
    cfg = json.load(fp)

backup = path + ".before-shuyuan"
if not os.path.exists(backup):
    shutil.copy2(path, backup)

subsystems = cfg.setdefault("subsystems", [])
target = None
for item in subsystems:
    if item.get("subsystem") == "shuyuan":
        target = item
        break

if target is None:
    target = {"subsystem": "shuyuan", "components": []}
    subsystems.append(target)

have = {c.get("component") for c in target.get("components", [])}
added = []
for name in components:
    if name not in have:
        target.setdefault("components", []).append({"component": name, "features": []})
        added.append(name)

with open(path, "w", encoding="utf-8") as fp:
    json.dump(cfg, fp, ensure_ascii=False, indent=2)
    fp.write("\n")

print("产品配置：%s" % path)
print("新增组件：%s" % (", ".join(added) if added else "无（已齐全）"))
print("当前 shuyuan 组件数：%d / %d" % (len(target.get("components", [])), len(components)))
PY

echo
echo "下一步（真机镜像）："
echo "  cd $OHOS_ROOT && ./build.sh --product-name ls3a5000 --no-prebuilt-sdk --load-test-config false"
echo "注意：当前实际真机镜像产品是 ls3a5000_min（--product-name ls3a5000_min，build_selinux=true）；ls3a5000 全量产品当前基线不可编译且 build_selinux=false。"
