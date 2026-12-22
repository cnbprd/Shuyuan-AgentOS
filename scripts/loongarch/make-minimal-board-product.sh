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

DST_OHOS="$DST_DIR/ohos.build"

python3 - "$SRC" "$DST" "$DST_OHOS" <<'PY'
import json
import os
import sys
import tempfile

src, dst, dst_ohos = sys.argv[1:4]


def fail(msg):
    print("error: %s" % msg, file=sys.stderr)
    raise SystemExit(1)


try:
    with open(src, encoding="utf-8") as fp:
        cfg = json.load(fp)
except (OSError, json.JSONDecodeError) as exc:
    fail("读取源产品配置失败或不是合法 JSON：%s (%s)" % (src, exc))

if not isinstance(cfg, dict):
    fail("源产品配置顶层不是 JSON 对象：%s" % src)

subsystems = cfg.get("subsystems")
if not isinstance(subsystems, list) or not subsystems:
    fail("源产品配置 subsystems 不是非空数组：%s" % src)

shuyuan_entries = []
for idx, sub in enumerate(subsystems):
    if not isinstance(sub, dict):
        fail("subsystems[%d] 不是对象：%s" % (idx, src))
    name = sub.get("subsystem")
    if not isinstance(name, str) or not name:
        fail("subsystems[%d].subsystem 不是非空字符串：%s" % (idx, src))
    if name == "shuyuan":
        comps = sub.get("components")
        if not isinstance(comps, list) or not comps:
            fail("shuyuan.components 不是非空数组：%s" % src)
        for cidx, comp in enumerate(comps):
            if (not isinstance(comp, dict)
                    or not isinstance(comp.get("component"), str)
                    or not comp.get("component")):
                fail("shuyuan.components[%d] 不是含 component 非空字符串的对象：%s"
                     % (cidx, src))
        shuyuan_entries.append(sub)

if len(shuyuan_entries) == 0:
    fail("源产品配置缺少 shuyuan 子系统：%s" % src)
if len(shuyuan_entries) != 1:
    fail("源产品配置 shuyuan 子系统数量应为 1，实际 %d：%s"
         % (len(shuyuan_entries), src))

cfg["product_name"] = "ls3a5000_min"
cfg["device_company"] = "loongson"
cfg["board"] = "ls3a5000"
cfg["device_build_path"] = "device/board/loongson/ls3a5000"
cfg["build_selinux"] = True

kept = []
for sub in subsystems:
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

ohos = {
    "subsystem": "product_ls3a5000_min",
    "parts": {
        "product_ls3a5000_min": {
            "module_list": [],
            "test_list": [],
            "inner_kits": [],
        }
    },
}
cfg_text = json.dumps(cfg, ensure_ascii=False, indent=4) + "\n"
ohos_text = json.dumps(ohos, ensure_ascii=False, indent=2) + "\n"

# 所有校验与序列化通过后才创建/写目标；旧版在缺 shuyuan 或 components 异常时
# 先覆盖 config.json 再抛 traceback，留下新 config + 旧 ohos.build 的半成品。
for target in (dst, dst_ohos):
    if os.path.islink(target) or os.path.isdir(target):
        fail("目标路径是符号链接或目录，拒绝写入：%s" % target)

dst_dir = os.path.dirname(dst)
try:
    os.makedirs(dst_dir, exist_ok=True)
except OSError as exc:
    fail("创建输出目录失败：%s (%s)" % (dst_dir, exc))


def stage_text(path, text):
    directory = os.path.dirname(path) or "."
    mode = 0o644
    if os.path.exists(path):
        mode = os.stat(path).st_mode & 0o777
    fd, tmp = tempfile.mkstemp(prefix=".shuyuan-minimal-", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fp:
            fp.write(text)
            fp.flush()
            os.fsync(fp.fileno())
        os.chmod(tmp, mode)
        return tmp
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


tmp_cfg = None
tmp_ohos = None
try:
    tmp_cfg = stage_text(dst, cfg_text)
    tmp_ohos = stage_text(dst_ohos, ohos_text)
    os.replace(tmp_cfg, dst)
    tmp_cfg = None
    os.replace(tmp_ohos, dst_ohos)
    tmp_ohos = None
except OSError as exc:
    fail("写入生成文件失败：%s" % exc)
finally:
    for tmp in (tmp_cfg, tmp_ohos):
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass

print("生成：%s" % dst)
print("产品：%s / 板级：%s" % (cfg["product_name"], cfg["device_build_path"]))
print("子系统：%d 个" % len(kept))
print("枢元组件：%d 个" % len(shuyuan_entries[0]["components"]))
PY

echo "生成：$DST_DIR/ohos.build（产品自有 part，空模块列表）"

echo
echo "下一步："
echo "  cd $ROOT && ./build.sh --product-name ls3a5000_min --no-prebuilt-sdk --load-test-config false \\"
echo "      --gn-args 'linux_kernel_version=\"linux-5.10\"'"
