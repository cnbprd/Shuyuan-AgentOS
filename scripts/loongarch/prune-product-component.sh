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
# 幂等：组件已不存在时直接返回；改前备份 .before-prune。
#
# 用法：bash scripts/loongarch/prune-product-component.sh <CONFIG_JSON> <COMPONENT>

set -e

CFG="${1:?用法: prune-product-component.sh <CONFIG_JSON> <COMPONENT>}"
COMPONENT="${2:?缺少组件名}"

if [ ! -f "$CFG" ]; then
    echo "配置不存在：$CFG" >&2
    exit 1
fi

python3 - "$CFG" "$COMPONENT" <<'PY'
import json
import os
import shutil
import sys

path, component = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fp:
    cfg = json.load(fp)

removed = 0
for subsystem in cfg.get("subsystems", []):
    comps = subsystem.get("components", [])
    kept = [c for c in comps if c.get("component") != component]
    removed += len(comps) - len(kept)
    subsystem["components"] = kept

if removed == 0:
    print("%s 中未找到 %s，无需裁剪" % (path, component))
    raise SystemExit(0)

backup = path + ".before-prune"
if not os.path.exists(backup):
    shutil.copy2(path, backup)

with open(path, "w", encoding="utf-8") as fp:
    json.dump(cfg, fp, ensure_ascii=False, indent=2)
    fp.write("\n")

print("已从 %s 移除 %d 处组件 %s（备份 %s）" % (path, removed, component, backup))
PY
