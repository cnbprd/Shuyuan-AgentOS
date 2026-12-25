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
脚本先备份为 flash.sh.bak.shuyuan.<时间戳>.<随机后缀>；已完整打过的文件不会重复改。
若文件含补丁标记但补丁不完整，脚本拒绝静默 SKIP，要求先从备份恢复。

CR-040（D1067）加固：不再按路径 is_file()/read_text()/shutil.copy2()/write_text()
跟随符号链接——从 root 起以 O_DIRECTORY|O_NOFOLLOW 逐级 dirfd 打开到 flash_tool 目录，
flash.sh 以 O_NOFOLLOW 打开并 fstat 只认普通文件；备份以 O_CREAT|O_EXCL|O_NOFOLLOW
+ 随机后缀独占创建（不覆盖已有文件、不跟随链接）；写回用同目录独占临时文件 +
fsync + os.replace（只换目录项不解引用），替换前用 (st_dev, st_ino) 复核目标未被替换。
"""
from __future__ import annotations

import argparse
import difflib
import errno
import os
import secrets
import stat
import sys
import time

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

PATH_PARTS = ("vendor", "loongson", "ls3a5000", "tools", "flash_tool")
TARGET_NAME = "flash.sh"
REQUIRED_OS_FLAGS = ("O_NOFOLLOW", "O_DIRECTORY", "O_CLOEXEC", "O_NONBLOCK", "O_EXCL", "O_CREAT")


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


def write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    while view:
        n = os.write(fd, view)
        if n <= 0:
            raise OSError(errno.EIO, "short write")
        view = view[n:]


def fsync_dir(fd: int) -> None:
    try:
        os.fsync(fd)
    except OSError:
        pass


def open_target_dir(root: str) -> int:
    """从 root 起逐级 O_DIRECTORY|O_NOFOLLOW 打开到 flash_tool 目录；返回 dirfd（调用方关闭）。

    root 本身是调用方给的信任锚点（允许是符号链接）；root 以下的每个路径组件都不跟随链接。
    任一级缺失/非目录/是符号链接即抛 OSError（ELOOP / ENOTDIR / ENOENT）。
    """
    cur = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for comp in PATH_PARTS:
            nxt = os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC | os.O_NOFOLLOW, dir_fd=cur)
            os.close(cur)
            cur = nxt
        return cur
    except BaseException:
        os.close(cur)
        raise


def read_regular_file(dir_fd: int, name: str) -> tuple[bytes, os.stat_result]:
    """在 dir_fd 下以 O_NOFOLLOW|O_NONBLOCK 打开 name，只接受普通文件并读完；返回 (raw, fstat)。"""
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK, dir_fd=dir_fd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError(f"{name} 不是普通文件")
        chunks = []
        while True:
            chunk = os.read(fd, 1 << 20)
            if not chunk:
                break
            chunks.append(chunk)
        return b"".join(chunks), st
    finally:
        os.close(fd)


def create_exclusive(dir_fd: int, prefix: str, suffix: str, attempts: int = 16) -> tuple[int, str]:
    """在 dir_fd 下以 O_CREAT|O_EXCL|O_NOFOLLOW + 随机名独占创建 0600 文件；返回 (fd, name)。"""
    for _ in range(attempts):
        name = f"{prefix}{secrets.token_hex(6)}{suffix}"
        try:
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dir_fd)
            return fd, name
        except FileExistsError:
            continue
    raise OSError(errno.EEXIST, "无法分配独占文件名")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", nargs="?", default="/root/oh", help="OpenHarmony 源码根目录")
    parser.add_argument("--dry-run", action="store_true", help="只打印 diff，不写回")
    args = parser.parse_args()

    lacking = [n for n in REQUIRED_OS_FLAGS if not hasattr(os, n)]
    if lacking:
        print(f"[FAIL] 当前平台缺少安全打开标志 {', '.join(lacking)}，拒绝修补", file=sys.stderr)
        return 1

    target = os.path.join(args.root, *PATH_PARTS, TARGET_NAME)

    dir_fd = None
    try:
        try:
            dir_fd = open_target_dir(args.root)
        except OSError as exc:
            if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                print(f"[FAIL] 路径含符号链接或不是目录（拒绝跟随）：{target}", file=sys.stderr)
            else:
                print(f"[FAIL] 找不到 {target}", file=sys.stderr)
            return 1

        try:
            raw, st = read_regular_file(dir_fd, TARGET_NAME)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                print(f"[FAIL] 目标路径是符号链接（拒绝跟随）：{target}", file=sys.stderr)
            elif exc.errno in (errno.ENOENT, errno.ENOTDIR):
                print(f"[FAIL] 找不到 {target}", file=sys.stderr)
            else:
                print(f"[FAIL] 无法安全打开 {target}：{exc}", file=sys.stderr)
            return 1
        except ValueError as exc:
            print(f"[FAIL] {target}：{exc}（拒绝修补）", file=sys.stderr)
            return 1

        try:
            original = raw.decode("utf-8").replace("\r\n", "\n").replace("\r", "\n")
        except UnicodeDecodeError as exc:
            print(f"[FAIL] 读取失败或不是 UTF-8 文本：{exc}", file=sys.stderr)
            return 1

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
                fromfile=target,
                tofile=target + " (patched)",
            )
            sys.stdout.writelines(diff)
            return 0

        mode = stat.S_IMODE(st.st_mode)
        ident = (st.st_dev, st.st_ino)
        stamp = time.strftime("%Y%m%d-%H%M%S")

        # 1) 独占备份：O_CREAT|O_EXCL|O_NOFOLLOW + 随机后缀，直接写从同一 dirfd 读到的原字节。
        #    旧实现 shutil.copy2(target, flash.sh.bak.shuyuan.<秒级时间戳>) 按路径重开、可预测、
        #    会覆盖已有文件并跟随预置符号链接。
        try:
            bfd, backup_name = create_exclusive(dir_fd, f"{TARGET_NAME}.bak.shuyuan.{stamp}.", "")
        except OSError as exc:
            print(f"[FAIL] 无法创建独占备份文件，未修改目标：{exc}", file=sys.stderr)
            return 1
        try:
            write_all(bfd, raw)
            os.fchmod(bfd, mode)
            os.fsync(bfd)
        except OSError as exc:
            os.close(bfd)
            try:
                os.unlink(backup_name, dir_fd=dir_fd)
            except OSError:
                pass
            print(f"[FAIL] 写备份失败，未修改目标：{exc}", file=sys.stderr)
            return 1
        os.close(bfd)

        # 2) 同目录独占临时文件写新内容 + fsync（不就地截断目标）。
        try:
            tfd, tmp_name = create_exclusive(dir_fd, f".{TARGET_NAME}.shuyuan-", ".tmp")
        except OSError as exc:
            print(f"[FAIL] 无法创建临时文件，未修改目标（备份：{backup_name}）：{exc}", file=sys.stderr)
            return 1
        try:
            write_all(tfd, patched.encode("utf-8"))
            os.fchmod(tfd, mode)
            os.fsync(tfd)
        except OSError as exc:
            os.close(tfd)
            try:
                os.unlink(tmp_name, dir_fd=dir_fd)
            except OSError:
                pass
            print(f"[FAIL] 写临时文件失败，未修改目标（备份：{backup_name}）：{exc}", file=sys.stderr)
            return 1
        os.close(tfd)

        # 3) 替换前复核目标仍是同一普通文件（dev/ino 一致、非符号链接）；
        #    os.replace 只替换目录项本身，不解引用末级符号链接。
        try:
            cur = os.stat(TARGET_NAME, dir_fd=dir_fd, follow_symlinks=False)
        except OSError:
            cur = None
        if cur is None or not stat.S_ISREG(cur.st_mode) or (cur.st_dev, cur.st_ino) != ident:
            try:
                os.unlink(tmp_name, dir_fd=dir_fd)
            except OSError:
                pass
            print(f"[FAIL] 目标在修补期间被替换或变化，未写回（备份：{backup_name}）", file=sys.stderr)
            return 1
        os.replace(tmp_name, TARGET_NAME, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        fsync_dir(dir_fd)

        print(f"[OK] 已备份：{os.path.join(args.root, *PATH_PARTS, backup_name)}")
        print(f"[OK] 已修补：{target}")
        print("[NEXT] bash -n 该文件；不要在本机执行分区/格式化，刷机在目标机上进行")
        return 0
    finally:
        if dir_fd is not None:
            os.close(dir_fd)


if __name__ == "__main__":
    raise SystemExit(main())