#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""
幂等修补 3A6000 刷机工具的两个已确认缺陷（只改脚本，不碰磁盘）：

1) partition_device() 只创建分区，不写 GPT 类型码。config 里的 EF00/8300/8305
   不会自动生效，p1 会落成默认 8300，UEFI 找不到 ESP。
2) write_images_to_device() 在 -p 跳过分区时直接 continue，没有推进 part_num，
   后续镜像会写到错误的分区节点。

用法：
  python3 patch-3a6000-flash-tool.py [/root/oh] [--dry-run]

默认路径：/root/oh/vendor/loongson/ls3a5000/tools/flash_tool/flash.sh
脚本先备份为 flash.sh.bak.shuyuan.<时间戳>；已完整打过的文件不会重复改。
若文件含补丁标记但补丁不完整，脚本拒绝静默 SKIP，要求先从备份恢复。
"""
from __future__ import annotations

import argparse
import difflib
import shutil
import sys
import time
from pathlib import Path

SENTINEL = "# [shuyuan-p0] GPT type code"

OLD_TOOLS = "REQUIRED_TOOLS=(fdisk dd jq wipefs sync numfmt mkfs.vfat mkfs.ext4 mount umount mkswap)"
NEW_TOOLS = "REQUIRED_TOOLS=(fdisk dd jq wipefs sync numfmt mkfs.vfat mkfs.ext4 partprobe blockdev mount umount mkswap)"

OLD_TYPE_CHECK = '''        jq -re '.type' <<< "$partition" >/dev/null || error "分区 $index 缺少类型"'''
NEW_TYPE_CHECK = '''        jq -re '.type' <<< "$partition" >/dev/null || error "分区 $index 缺少类型"
        local ptype
        ptype=$(jq -r '.type' <<< "$partition")
        [[ "$ptype" =~ ^[0-9A-Fa-f]{4}$ ]] || error "分区 $index 类型码无效: $ptype（应为 4 位十六进制，如 EF00/8300）"'''

OLD_CREATE = '''        if [[ "$end_sector" == "0" ]]; then
            echo -e "n\\n${part_num}\\n${start_sector}\\n\\n\\nw" | fdisk "$device" >/dev/null 2>&1
        else
            echo -e "n\\n${part_num}\\n${start_sector}\\n${end_sector}\\n\\nw" | fdisk "$device" >/dev/null 2>&1
        fi'''

NEW_CREATE = '''        if [[ "$end_sector" == "0" ]]; then
            echo -e "n\\n${part_num}\\n${start_sector}\\n\\n\\nw" | fdisk "$device" >/dev/null 2>&1 \\
                || error "创建分区 ${part_num} 失败"
        else
            echo -e "n\\n${part_num}\\n${start_sector}\\n${end_sector}\\n\\nw" | fdisk "$device" >/dev/null 2>&1 \\
                || error "创建分区 ${part_num} 失败"
        fi
        # [shuyuan-p0] GPT type code：fdisk 的 n 命令不会读取 config 的 type。
        echo -e "t\\n${part_num}\\n${type}\\nw" | fdisk "$device" >/dev/null 2>&1 \\
            || error "设置分区 ${part_num} 类型 ${type} 失败"'''

OLD_WRITE_HEAD = '''    local part_num=1
    while IFS= read -r partition; do
        local name=$(jq -r '.name' <<< "$partition")
        local part_dev="${device}${part_sep}${part_num}"'''

NEW_WRITE_HEAD = '''    local part_num=0
    while IFS= read -r partition; do
        part_num=$((part_num + 1))
        local name=$(jq -r '.name' <<< "$partition")
        local part_dev="${device}${part_sep}${part_num}"'''

OLD_WRITE_TAIL = '''        ((part_num++))
    done < <(jq -c '.partitions[]' "$config_file")'''
NEW_WRITE_TAIL = '''    done < <(jq -c '.partitions[]' "$config_file")'''


PATCHES = (
    (OLD_TOOLS, NEW_TOOLS, "REQUIRED_TOOLS 增加 partprobe"),
    (OLD_TYPE_CHECK, NEW_TYPE_CHECK, "validate_partition_config 增加类型码校验"),
    (OLD_CREATE, NEW_CREATE, "partition_device 写入 GPT 类型码"),
    (OLD_WRITE_HEAD, NEW_WRITE_HEAD, "write_images 分区号随循环推进"),
    (OLD_WRITE_TAIL, NEW_WRITE_TAIL, "write_images 移除末尾重复自增"),
)


def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"[FAIL] {label}: 期望命中 1 次，实际 {count} 次；脚本版本可能已变，拒绝盲改")
    return text.replace(old, new, 1)


def missing_patches(text: str) -> list[str]:
    """逐项验证补丁最终形态；仅凭 SENTINEL 字符串不能证明补丁完整。"""
    checks = (
        (NEW_TOOLS in text and OLD_TOOLS not in text, "REQUIRED_TOOLS 增加 partprobe"),
        (NEW_TYPE_CHECK in text, "validate_partition_config 增加类型码校验"),
        (NEW_CREATE in text and OLD_CREATE not in text, "partition_device 写入 GPT 类型码"),
        (NEW_WRITE_HEAD in text and OLD_WRITE_HEAD not in text, "write_images 分区号随循环推进"),
        (NEW_WRITE_TAIL in text and OLD_WRITE_TAIL not in text, "write_images 移除末尾重复自增"),
    )
    return [label for ok, label in checks if not ok]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", nargs="?", default="/root/oh", help="OpenHarmony 源码根目录")
    parser.add_argument("--dry-run", action="store_true", help="只打印 diff，不写回")
    args = parser.parse_args()

    target = Path(args.root) / "vendor/loongson/ls3a5000/tools/flash_tool/flash.sh"
    if not target.is_file():
        print(f"[FAIL] 找不到 {target}", file=sys.stderr)
        return 1

    original = target.read_text(encoding="utf-8")
    missing = missing_patches(original)
    if not missing:
        print(f"[SKIP] 已打过补丁：{target}")
        return 0
    if SENTINEL in original:
        print(
            f"[FAIL] 文件含补丁标记但补丁不完整，缺少：{', '.join(missing)}；"
            "拒绝静默 SKIP 或盲改，请从备份恢复后再运行",
            file=sys.stderr,
        )
        return 1

    patched = original
    for old, new, label in PATCHES:
        patched = replace_once(patched, old, new, label)

    if args.dry_run:
        diff = difflib.unified_diff(
            original.splitlines(keepends=True),
            patched.splitlines(keepends=True),
            fromfile=str(target),
            tofile=str(target) + " (patched)",
        )
        sys.stdout.writelines(diff)
        return 0

    stamp = time.strftime("%Y%m%d-%H%M%S")
    backup = target.with_name(f"flash.sh.bak.shuyuan.{stamp}")
    shutil.copy2(target, backup)
    target.write_text(patched, encoding="utf-8")
    print(f"[OK] 已备份：{backup}")
    print(f"[OK] 已修补：{target}")
    print("[NEXT] bash -n 该文件；不要在本机执行分区/格式化，刷机在目标机上进行")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
