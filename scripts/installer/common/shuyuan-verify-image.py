#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""枢元 OS 安装 U 盘镜像校验器（Linux / macOS 共用，纯标准库）。

核心校验项与 Windows 版 ShuyuanUsbMaker.cs 的 ImageValidator 对齐，并额外执行
文件类型/符号链接、sidecar、MBR 0xEE、GPT 保留字段/分区几何与替换检测校验：
  1. 镜像必须是非符号链接的普通文件，大小 >= 4096 且为 512 字节整数倍；
  2. 若存在 <image>.sha256（必须是非符号链接的普通文件），则首行首字段必须为
     64 位十六进制并匹配；存在但不是普通文件/是符号链接时直接拒绝，不静默跳过；
  3. MBR 55AA 签名与至少一个 0xEE 保护分区表项；
  4. GPT 'EFI PART' 主头签名、revision/保留字段、主头 CRC32、主分区表项 CRC32 与布局范围；
  5. 所有非空分区项的唯一 GUID 非零且不重复、LBA 落在可用区内、分区互不重叠，
     且 p1 类型 GUID = EFI System (C12A7328-F81F-11D2-BA4B-00A0C93EC93B)；
  6. alternateLBA = 总扇区数 - 1；备份 GPT 头（MyLBA/AlternateLBA/磁盘 GUID/CRC32）、
     备份分区表项数组（位置/CRC32/与主表逐字节一致）。

镜像与 sidecar 均以 O_NOFOLLOW|O_NONBLOCK 单次打开并以同一 fd 读取，校验前后复核
fstat 身份（dev/ino/size/mtime/ctime）与路径 inode，避免 stat/open/hash/GPT 分步读取
的替换窗口；校验期间文件变化或路径被替换会直接失败。

用法：
  python3 shuyuan-verify-image.py <image>
  python3 shuyuan-verify-image.py <image> --json
退出码：0 通过；1 校验失败；2 参数错误。
"""

import errno
import hashlib
import json
import os
import stat
import struct
import sys
import zlib

ESP_GUID = bytes([
    0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
    0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B,
])
ZERO_GUID = b'\x00' * 16
MAX_SIDECAR_LINE = 4096
USAGE = '用法: shuyuan-verify-image.py <image> [--json]\n'


class VerifyError(Exception):
    pass


def is_hex64(s):
    return len(s) == 64 and all(c in '0123456789abcdefABCDEF' for c in s)


def _identity(st):
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)


def _check_same_identity(f, before, label):
    now = os.fstat(f.fileno())
    if _identity(now) != _identity(before):
        raise VerifyError('%s在读取期间发生变化' % label)


def _check_path_identity(path, before, label):
    try:
        cur = os.stat(path, follow_symlinks=False)
    except FileNotFoundError:
        raise VerifyError('%s路径在校验期间被移除: %s' % (label, path))
    if (cur.st_dev, cur.st_ino) != (before.st_dev, before.st_ino):
        raise VerifyError('%s路径在校验期间被替换: %s' % (label, path))


def _open_regular(path, label, missing_message):
    """只打开普通文件；拒绝符号链接（含悬空）、FIFO、设备与目录。返回 (fh, fstat)。"""
    try:
        lst = os.lstat(path)
    except FileNotFoundError:
        raise VerifyError(missing_message)
    if stat.S_ISLNK(lst.st_mode):
        raise VerifyError('%s不能是符号链接: %s' % (label, path))
    if not stat.S_ISREG(lst.st_mode):
        raise VerifyError('%s不是普通文件: %s' % (label, path))
    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            raise VerifyError('%s不能是符号链接: %s' % (label, path))
        raise
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise VerifyError('%s不是普通文件: %s' % (label, path))
        return os.fdopen(fd, 'rb'), st
    except Exception:
        os.close(fd)
        raise


def _read_sidecar(path):
    """读取 <image>.sha256。返回 (has_sidecar, expected_hex_lower_or_None)。"""
    sidecar = path + '.sha256'
    try:
        os.lstat(sidecar)
    except FileNotFoundError:
        return False, None
    sf, st = _open_regular(sidecar, '校验文件', '校验文件不存在: %s' % sidecar)
    try:
        raw = sf.readline(MAX_SIDECAR_LINE + 2)
        line_len = len(raw) - 1 if raw.endswith(b'\n') else len(raw)
        if line_len > MAX_SIDECAR_LINE:
            raise VerifyError('校验文件首行过长（上限 %d 字节）: %s' % (MAX_SIDECAR_LINE, sidecar))
        _check_same_identity(sf, st, '校验文件')
        _check_path_identity(sidecar, st, '校验文件')
    finally:
        sf.close()
    first = raw.decode('utf-8', 'replace').strip()
    parts = first.split()
    if not parts or not is_hex64(parts[0]):
        raise VerifyError('校验文件格式无效（首字段必须是 64 位十六进制 SHA-256）: %s' % sidecar)
    return True, parts[0].lower()


def sha256_fd(f, before):
    f.seek(0)
    h = hashlib.sha256()
    while True:
        b = f.read(1024 * 1024)
        if not b:
            break
        h.update(b)
    _check_same_identity(f, before, '镜像文件')
    return h.hexdigest()


def read_exact(f, offset, length):
    f.seek(offset)
    data = f.read(length)
    if len(data) != length:
        raise VerifyError('读取镜像时提前结束')
    return data


def _validate_partitions(entries, num_entries, entry_size, first_usable, last_usable):
    if entries[:16] != ESP_GUID:
        raise VerifyError('镜像 p1 不是 EFI System (EF00) 分区')
    seen_unique = set()
    ranges = []
    for i in range(num_entries):
        e = entries[i * entry_size:(i + 1) * entry_size]
        if e[:16] == ZERO_GUID:
            continue
        unique = e[16:32]
        if unique == ZERO_GUID:
            raise VerifyError('GPT 分区项 %d 唯一 GUID 为空' % (i + 1))
        if unique in seen_unique:
            raise VerifyError('GPT 分区项 %d 唯一 GUID 重复' % (i + 1))
        seen_unique.add(unique)
        first_lba, last_lba = struct.unpack_from('<QQ', e, 32)
        if first_lba > last_lba:
            raise VerifyError('GPT 分区项 %d LBA 范围倒置: %d > %d' % (i + 1, first_lba, last_lba))
        if first_lba < first_usable or last_lba > last_usable:
            raise VerifyError(
                'GPT 分区项 %d LBA 超出可用区: %d..%d (可用 %d..%d)'
                % (i + 1, first_lba, last_lba, first_usable, last_usable))
        ranges.append((first_lba, last_lba, i + 1))
    if not ranges:
        raise VerifyError('GPT 没有有效分区项')
    ranges.sort()
    prev_last = None
    for first_lba, last_lba, idx in ranges:
        if prev_last is not None and first_lba <= prev_last:
            raise VerifyError('GPT 分区项 %d 与前一分区重叠' % idx)
        prev_last = last_lba


def verify_image(path):
    if not path:
        raise VerifyError('镜像路径为空')
    f, open_st = _open_regular(path, '镜像文件', '镜像文件不存在: %s' % path)
    try:
        size = open_st.st_size
        if size < 4096:
            f.seek(0)
            head = f.read(4096)
            if b'git-lfs' in head:
                raise VerifyError('镜像疑似 Git LFS 指针，不是真实 raw 镜像')
            raise VerifyError('镜像文件过小，不像 raw 磁盘镜像')
        if size % 512 != 0:
            raise VerifyError('镜像大小不是 512 字节扇区的整数倍')

        has_sidecar, expected = _read_sidecar(path)
        actual = sha256_fd(f, open_st)
        if expected is not None and expected != actual:
            raise VerifyError('镜像 SHA-256 与 .sha256 不一致\n期望: %s\n实际: %s' % (expected, actual))

        total_sectors = size // 512
        mbr = read_exact(f, 0, 512)
        if mbr[510] != 0x55 or mbr[511] != 0xAA:
            raise VerifyError('镜像缺少 MBR 55AA 签名')
        if not any(mbr[446 + 16 * i + 4] == 0xEE for i in range(4)):
            raise VerifyError('镜像 MBR 缺少 0xEE 保护分区表项')

        hdr = read_exact(f, 512, 512)
        if hdr[:8] != b'EFI PART':
            raise VerifyError("镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）")

        (revision,) = struct.unpack_from('<I', hdr, 8)
        (header_size,) = struct.unpack_from('<I', hdr, 12)
        (header_crc,) = struct.unpack_from('<I', hdr, 16)
        (my_lba,) = struct.unpack_from('<Q', hdr, 24)
        (alt_lba,) = struct.unpack_from('<Q', hdr, 32)
        (first_usable_lba,) = struct.unpack_from('<Q', hdr, 40)
        (last_usable_lba,) = struct.unpack_from('<Q', hdr, 48)
        disk_guid = hdr[56:72]
        (entries_lba,) = struct.unpack_from('<Q', hdr, 72)
        (num_entries,) = struct.unpack_from('<I', hdr, 80)
        (entry_size,) = struct.unpack_from('<I', hdr, 84)
        (entries_crc,) = struct.unpack_from('<I', hdr, 88)

        if revision != 0x00010000:
            raise VerifyError('GPT 头 revision 异常: 0x%08x' % revision)
        if header_size < 92 or header_size > 512:
            raise VerifyError('GPT 头 headerSize 异常: %d' % header_size)
        if hdr[20:24] != b'\x00\x00\x00\x00':
            raise VerifyError('GPT 头保留字段非零')
        if my_lba != 1:
            raise VerifyError('GPT 头 myLBA 应为 1，实际 %d' % my_lba)
        if num_entries < 1 or num_entries > 4096 or entry_size < 128 or entry_size > 1024:
            raise VerifyError('镜像 GPT 头字段异常（分区项数量/大小）')
        if entries_lba <= 1 or entries_lba >= total_sectors:
            raise VerifyError('镜像 GPT 分区表位置超出镜像范围')

        hdr_zero = bytearray(hdr[:header_size])
        hdr_zero[16:20] = b'\x00\x00\x00\x00'
        if zlib.crc32(bytes(hdr_zero)) & 0xFFFFFFFF != header_crc:
            raise VerifyError('GPT 主头 CRC32 不符（头损坏）')

        entries_bytes = num_entries * entry_size
        if entries_bytes <= 0 or entries_bytes > 4 * 1024 * 1024:
            raise VerifyError('镜像 GPT 分区表长度异常')
        entries_sectors = (entries_bytes + 511) // 512
        if entries_lba + entries_sectors > first_usable_lba:
            raise VerifyError('GPT 主分区表与可用区重叠或越界')
        if first_usable_lba < 2 or last_usable_lba < first_usable_lba or last_usable_lba >= alt_lba:
            raise VerifyError('GPT 头可用 LBA 范围异常')
        entries = read_exact(f, entries_lba * 512, entries_bytes)
        if zlib.crc32(entries) & 0xFFFFFFFF != entries_crc:
            raise VerifyError('GPT 分区表项 CRC32 不符（分区表损坏）')
        _validate_partitions(entries, num_entries, entry_size, first_usable_lba, last_usable_lba)

        if alt_lba != total_sectors - 1:
            raise VerifyError(
                'GPT 主头 alternateLBA=%d 与镜像总扇区 %d 不匹配（镜像可能被截断或有尾部附加数据）'
                % (alt_lba, total_sectors))
        backup = read_exact(f, alt_lba * 512, 512)
        if backup[:8] != b'EFI PART':
            raise VerifyError('镜像末尾缺少 GPT 备份头（镜像可能被截断）')
        (b_revision,) = struct.unpack_from('<I', backup, 8)
        (b_header_size,) = struct.unpack_from('<I', backup, 12)
        (b_header_crc,) = struct.unpack_from('<I', backup, 16)
        (b_my_lba,) = struct.unpack_from('<Q', backup, 24)
        (b_alt_lba,) = struct.unpack_from('<Q', backup, 32)
        (b_first_usable_lba,) = struct.unpack_from('<Q', backup, 40)
        (b_last_usable_lba,) = struct.unpack_from('<Q', backup, 48)
        b_disk_guid = backup[56:72]
        (b_entries_lba,) = struct.unpack_from('<Q', backup, 72)
        (b_num_entries,) = struct.unpack_from('<I', backup, 80)
        (b_entry_size,) = struct.unpack_from('<I', backup, 84)
        (b_entries_crc,) = struct.unpack_from('<I', backup, 88)
        if b_revision != 0x00010000:
            raise VerifyError('GPT 备份头 revision 异常: 0x%08x' % b_revision)
        if b_header_size < 92 or b_header_size > 512 or b_my_lba != alt_lba:
            raise VerifyError('GPT 备份头字段异常')
        if backup[20:24] != b'\x00\x00\x00\x00':
            raise VerifyError('GPT 备份头保留字段非零')
        b_zero = bytearray(backup[:b_header_size])
        b_zero[16:20] = b'\x00\x00\x00\x00'
        if zlib.crc32(bytes(b_zero)) & 0xFFFFFFFF != b_header_crc:
            raise VerifyError('GPT 备份头 CRC32 不符（备份头损坏）')
        if b_alt_lba != 1:
            raise VerifyError('GPT 备份头 alternateLBA 应为 1，实际 %d' % b_alt_lba)
        if b_disk_guid != disk_guid:
            raise VerifyError('GPT 备份头磁盘 GUID 与主头不一致')
        if b_first_usable_lba != first_usable_lba or b_last_usable_lba != last_usable_lba:
            raise VerifyError('GPT 备份头可用 LBA 范围与主头不一致')
        if b_num_entries != num_entries or b_entry_size != entry_size:
            raise VerifyError('GPT 备份头分区项数量/大小与主头不一致')
        if b_entries_crc != entries_crc:
            raise VerifyError('GPT 备份分区表项 CRC32 与主头不一致')
        backup_entries_bytes = b_num_entries * b_entry_size
        if backup_entries_bytes <= 0 or backup_entries_bytes > 4 * 1024 * 1024:
            raise VerifyError('GPT 备份分区表长度异常')
        backup_entries_sectors = (backup_entries_bytes + 511) // 512
        if b_entries_lba <= b_last_usable_lba or b_entries_lba >= alt_lba:
            raise VerifyError('GPT 备份分区表位置超出镜像范围')
        if b_entries_lba + backup_entries_sectors > alt_lba:
            raise VerifyError('GPT 备份分区表与备份头重叠或越界')
        backup_entries = read_exact(f, b_entries_lba * 512, backup_entries_bytes)
        if zlib.crc32(backup_entries) & 0xFFFFFFFF != b_entries_crc:
            raise VerifyError('GPT 备份分区表项 CRC32 不符（备份分区表损坏）')
        if backup_entries != entries:
            raise VerifyError('GPT 备份分区表项与主分区表不一致')

        _check_same_identity(f, open_st, '镜像文件')
        _check_path_identity(path, open_st, '镜像文件')
    finally:
        f.close()

    return {
        'ok': True,
        'path': os.path.abspath(path),
        'size': size,
        'total_sectors': total_sectors,
        'sha256': actual,
        'has_sidecar': has_sidecar,
        'p1_guid': 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B',
    }


def main(argv):
    args = list(argv[1:])
    as_json = False
    path = None
    end_options = False
    for arg in args:
        if not end_options and arg == '--':
            end_options = True
        elif not end_options and arg == '--json':
            if as_json:
                sys.stderr.write(USAGE)
                return 2
            as_json = True
        elif not end_options and arg in ('-h', '--help'):
            sys.stderr.write(USAGE)
            return 2
        elif not end_options and arg.startswith('-'):
            sys.stderr.write(USAGE)
            return 2
        else:
            if path is not None or arg == '':
                sys.stderr.write(USAGE)
                return 2
            path = arg
    if path is None:
        sys.stderr.write(USAGE)
        return 2
    try:
        info = verify_image(path)
    except VerifyError as e:
        if as_json:
            print(json.dumps({'ok': False, 'error': str(e)}, ensure_ascii=False))
        else:
            sys.stderr.write('[FAIL] %s\n' % e)
        return 1
    except OSError as e:
        if as_json:
            print(json.dumps({'ok': False, 'error': '校验镜像失败: %s' % e}, ensure_ascii=False))
        else:
            sys.stderr.write('[FAIL] 校验镜像失败: %s\n' % e)
        return 1
    if as_json:
        print(json.dumps(info, ensure_ascii=False))
    else:
        print('[OK] 镜像校验通过')
        print('  路径: %s' % info['path'])
        print('  大小: %d bytes (%.2f GiB)' % (info['size'], info['size'] / (1024 ** 3)))
        print('  SHA-256: %s%s' % (info['sha256'], '（已比对 .sha256）' if info['has_sidecar'] else '（无 .sha256 旁路文件）'))
        print('  GPT: 主/备份头与 CRC32 正常; p1 = EFI System (EF00)')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))