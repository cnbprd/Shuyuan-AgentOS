#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 生成最小真机产品 ls3a5000_min：以 QEMU 最小产品为骨架，换掉设备部件，
# 接上龙芯板级 loongson_products（kernel / init cfg / GPU 库）。
#
# 目的：先出“能到 shell + 五层 SA”的真机镜像，不追桌面/ArkUI。
# 幂等：重复执行覆盖生成文件；已有手改请先备份。
#
# 用法：bash scripts/loongarch/make-minimal-board-product.sh [OHOS_ROOT]

set -e

ROOT="${1:-/root/oh}"
SRC="$ROOT/vendor/ohemu/qemu_loongarch64_linux_min/config.json"
DST_DIR="$ROOT/vendor/loongson/ls3a5000_min"
DST="$DST_DIR/config.json"

if [ ! -f "$SRC" ]; then
    echo "QEMU 产品配置不存在：$SRC" >&2
    exit 1
fi

mkdir -p "$DST_DIR"

python3 - "$SRC" "$DST" <<'PY'
import json
import sys

src, dst = sys.argv[1], sys.argv[2]
with open(src, encoding="utf-8") as fp:
    cfg = json.load(fp)

cfg["product_name"] = "ls3a5000_min"
cfg["device_company"] = "loongson"
cfg["board"] = "ls3a5000"
cfg["device_build_path"] = "device/board/loongson/ls3a5000"
cfg["build_selinux"] = True

kept = []
for sub in cfg.get("subsystems", []):
    name = sub.get("subsystem")
    if name in ("device_loongarch64_virt", "loongson_products", "hdf"):
        continue
    kept.append(sub)

kept.append({
    "subsystem": "loongson_products",
    "components": [{"component": "loongson_products", "features": []}],
})
kept.append({
    "subsystem": "hdf",
    "components": [{"component": "hdf_core", "features": []}],
})
# hb 会按产品名自动要求 product_<name> 部件；显式登记，避免
# "find component product_ls3a5000_min failed"。
kept.append({
    "subsystem": "product_ls3a5000_min",
    "components": [{"component": "product_ls3a5000_min", "features": []}],
})
cfg["subsystems"] = kept

with open(dst, "w", encoding="utf-8") as fp:
    json.dump(cfg, fp, ensure_ascii=False, indent=4)
    fp.write("\n")

print("生成：%s" % dst)
print("产品：%s / 板级：%s" % (cfg["product_name"], cfg["device_build_path"]))
print("子系统：%d 个" % len(kept))
print("枢元组件：%d 个" % len(next(s for s in kept if s["subsystem"] == "shuyuan")["components"]))
PY

cat > "$DST_DIR/ohos.build" <<'EOF'
{
  "subsystem": "product_ls3a5000_min",
  "parts": {
    "product_ls3a5000_min": {
      "module_list": [],
      "test_list": [],
      "inner_kits": []
    }
  }
}
EOF

echo "生成：$DST_DIR/ohos.build（产品自有 part，空模块列表）"

echo
echo "下一步："
echo "  cd $ROOT && ./build.sh --product-name ls3a5000_min --no-prebuilt-sdk --load-test-config false \\"
echo "      --gn-args 'linux_kernel_version=\"linux-5.10\"'"
