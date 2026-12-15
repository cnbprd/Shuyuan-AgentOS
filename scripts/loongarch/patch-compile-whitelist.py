#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""
幂等补齐 OpenHarmony 构建树的编译白名单（只改 JSON 配置，不碰产物）：

直接跑 gn + ninja 构建 ls3a5000_min 时，shuyuan_baigong / shuyuan_closure_client
的依赖校验会因下列 4 个 target 不在 deps_added_external_part_module 中而失败。
本脚本把这 4 条补进 /root/oh/build/compile_standard_whitelist.json 以及
/root/oh/out/preloader/*/compile_standard_whitelist.json。

用法：
  python3 patch-compile-whitelist.py [/root/oh] [--dry-run]
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ADDED = [
    "//foundation/shuyuan/tools/shuyuan_baigong:shuyuan_baigong",
    "//foundation/shuyuan/tools/shuyuan_baigong:shuyuan_baigong_cfg",
    "//foundation/shuyuan/tools/shuyuan_demo_client:shuyuan_closure_client",
    "//foundation/shuyuan/tools/shuyuan_demo_client:shuyuan_closure_typed_client",
]


def patch(path: Path, dry_run: bool) -> int:
    if not path.is_file():
        return 0
    data = json.loads(path.read_text(encoding="utf-8"))
    deps = data.setdefault("deps_added_external_part_module", [])
    missing = [item for item in ADDED if item not in deps]
    if not missing:
        print(f"[OK]   {path}: 已包含全部 4 条，无需修改")
        return 0
    deps.extend(missing)
    print(f"[PATCH] {path}: 追加 {len(missing)} 条: {', '.join(missing)}")
    if not dry_run:
        path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("oh_root", nargs="?", default="/root/oh")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    root = Path(args.oh_root)
    targets = [root / "build" / "compile_standard_whitelist.json"]
    targets += sorted(root.glob("out/preloader/*/compile_standard_whitelist.json"))
    if not targets[0].is_file():
        print(f"[FAIL] 找不到 {targets[0]}", file=sys.stderr)
        return 1
    changed = sum(patch(p, args.dry_run) for p in targets)
    print(f"[RESULT] 待改/已改文件: {changed}" + ("（dry-run 未写入）" if args.dry_run else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())