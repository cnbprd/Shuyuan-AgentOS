#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""
幂等补齐 OpenHarmony 构建树的编译白名单（只改 JSON 配置，不碰产物）：

直接跑 gn + ninja 构建 ls3a5000_min 时，shuyuan_baigong / shuyuan_closure_client
的依赖校验会因下列 4 个 target 不在 deps_added_external_part_module 中而失败。
本脚本把这 4 条补进 /root/oh/build/compile_standard_whitelist.json 以及
/root/oh/out/preloader/*/compile_standard_whitelist.json。

写前先校验全部目标（普通文件、合法 JSON 对象、deps 数组且元素均为字符串），
任一目标异常时不修改任何文件；写回使用同目录临时文件 + fsync + os.replace 原子替换。

用法：
  python3 patch-compile-whitelist.py [/root/oh] [--dry-run]
"""
from __future__ import annotations

import argparse
import json
import os
import stat
import sys
import tempfile
from pathlib import Path

ADDED = [
    "//foundation/shuyuan/tools/shuyuan_baigong:shuyuan_baigong",
    "//foundation/shuyuan/tools/shuyuan_baigong:shuyuan_baigong_cfg",
    "//foundation/shuyuan/tools/shuyuan_demo_client:shuyuan_closure_client",
    "//foundation/shuyuan/tools/shuyuan_demo_client:shuyuan_closure_typed_client",
]


def prepare(path: Path):
    """校验单个目标并计算待写内容；不触碰磁盘。"""
    if path.is_symlink():
        raise ValueError("目标路径是符号链接，拒绝写入")
    if not path.is_file():
        raise ValueError("目标路径不是普通文件，拒绝写入")
    try:
        raw = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise ValueError(f"读取失败或不是 UTF-8 文本：{exc}") from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ValueError(f"不是合法 JSON：{exc}") from exc
    if not isinstance(data, dict):
        raise ValueError("顶层不是 JSON 对象")
    if "deps_added_external_part_module" in data:
        deps = data["deps_added_external_part_module"]
        if not isinstance(deps, list):
            raise ValueError("deps_added_external_part_module 不是数组")
        if any(not isinstance(item, str) for item in deps):
            raise ValueError("deps_added_external_part_module 含非字符串项")
    else:
        deps = []
        data["deps_added_external_part_module"] = deps

    missing = [item for item in ADDED if item not in deps]
    new_text = None
    if missing:
        deps.extend(missing)
        new_text = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    return path, missing, new_text


def stage_text(path: Path, text: str) -> str:
    """把新内容写到同目录临时文件，保留原 mode；返回临时文件路径。"""
    directory = str(path.parent) or "."
    mode = stat.S_IMODE(os.stat(path).st_mode)
    fd, tmp = tempfile.mkstemp(prefix=".shuyuan-whitelist-", dir=directory)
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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("oh_root", nargs="?", default="/root/oh")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    root = Path(args.oh_root)
    targets = [root / "build" / "compile_standard_whitelist.json"]
    targets += sorted(root.glob("out/preloader/*/compile_standard_whitelist.json"))
    if not os.path.lexists(targets[0]):
        print(f"[FAIL] 找不到 {targets[0]}", file=sys.stderr)
        return 1

    plans = []
    for path in targets:
        try:
            plans.append(prepare(path))
        except (ValueError, OSError) as exc:
            print(f"[FAIL] {path}: {exc}", file=sys.stderr)
            return 1

    changed = 0
    for path, missing, _new_text in plans:
        if not missing:
            print(f"[OK]   {path}: 已包含全部 4 条，无需修改")
        else:
            changed += 1
            print(f"[PATCH] {path}: 追加 {len(missing)} 条: {', '.join(missing)}")

    if not args.dry_run and changed:
        staged = []
        try:
            for path, missing, new_text in plans:
                if missing:
                    staged.append((path, stage_text(path, new_text)))
        except OSError as exc:
            for _path, tmp in staged:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
            print(f"[FAIL] 写入临时文件失败，未修改任何目标：{exc}", file=sys.stderr)
            return 1

        for idx, (path, tmp) in enumerate(staged):
            try:
                os.replace(tmp, path)
            except OSError as exc:
                for _p, remain in staged[idx:]:
                    try:
                        os.unlink(remain)
                    except OSError:
                        pass
                print(f"[FAIL] 替换目标失败：{path} ({exc})", file=sys.stderr)
                return 1

    print(f"[RESULT] 待改/已改文件: {changed}" + ("（dry-run 未写入）" if args.dry_run else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())