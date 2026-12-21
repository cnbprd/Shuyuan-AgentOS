#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""枢元 OS 安装 U 盘镜像校验器（Linux / macOS 共用，纯标准库）。

校验项与 Windows 版 ShuyuanUsbMaker.cs 的 ImageValidator 保持一致：
  1. 镜像大小 >= 4096 且为 512 字节整数倍；
  2. 若存在 <image>.sha256，则首行首字段必须为 64 位十六进制并匹配；
  3. MBR 55AA 签名；
  4. GPT 'EFI PART' 主头签名、主头 CRC32、主分区表项 CRC32 与布局范围；
  5. p1 类型 GUID = EFI System (C12A7328-F81F-11D2-BA4B-00A0C93EC93B)；
  6. alternateLBA = 总扇区数 - 1；备份 GPT 头（MyLBA/AlternateLBA=1/CRC32）、备份分区表项数组（位置/CRC32/与主表一致）。

用法：
  python3 shuyuan-verify-image.py <image>
  python3 shuyuan-verify-image.py <image> --json
退出码：0 通过；1 校验失败。
"""

import hashlib
import json
import os
import struct
import sys
import zlib

ESP_GUID = bytes([
    0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
    0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B,
])


class VerifyError(Exception):
    pass


def is_hex64(s):
    return len(s) == 64 and all(c in '0123456789abcdefABCDEF' for c in s)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while True:
            b = f.read(1024 * 1024)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def read_exact(f, offset, length):
    f.seek(offset)
    data = f.read(length)
    if len(data) != length:
        raise VerifyError('读取镜像时提前结束')
    return data


def verify_image(path):
    if not path or not os.path.isfile(path):
        raise VerifyError('镜像文件不存在: %s' % path)
    size = os.path.getsize(path)
    if size < 4096:
        if size < 4096:
            with open(path, 'rb') as f:
                head = f.read(4096)
            if b'git-lfs' in head:
                raise VerifyError('镜像疑似 Git LFS 指针，不是真实 raw 镜像')
        raise VerifyError('镜像文件过小，不像 raw 磁盘镜像')
    if size % 512 != 0:
        raise VerifyError('镜像大小不是 512 字节扇区的整数倍')

    expected = None
    has_sidecar = False
    sidecar = path + '.sha256'
    if os.path.isfile(sidecar):
        with open(sidecar, 'r', encoding='utf-8', errors='replace') as sf:
            first = sf.readline().strip()
        parts = first.split()
        if not parts or not is_hex64(parts[0]):
            raise VerifyError('校验文件格式无效（首字段必须是 64 位十六进制 SHA-256）: %s' % sidecar)
        expected = parts[0].lower()
        has_sidecar = True

    actual = sha256_file(path)
    if expected is not None and expected != actual:
        raise VerifyError('镜像 SHA-256 与 .sha256 不一致\n期望: %s\n实际: %s' % (expected, actual))

    total_sectors = size // 512
    with open(path, 'rb') as f:
        mbr = read_exact(f, 0, 512)
        if mbr[510] != 0x55 or mbr[511] != 0xAA:
            raise VerifyError('镜像缺少 MBR 55AA 签名')

        hdr = read_exact(f, 512, 512)
        if hdr[:8] != b'EFI PART':
            raise VerifyError("镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）")

        (header_size,) = struct.unpack_from('<I', hdr, 12)
        (header_crc,) = struct.unpack_from('<I', hdr, 16)
        (my_lba,) = struct.unpack_from('<Q', hdr, 24)
        (alt_lba,) = struct.unpack_from('<Q', hdr, 32)
        (first_usable_lba,) = struct.unpack_from('<Q', hdr, 40)
        (last_usable_lba,) = struct.unpack_from('<Q', hdr, 48)
        (entries_lba,) = struct.unpack_from('<Q', hdr, 72)
        (num_entries,) = struct.unpack_from('<I', hdr, 80)
        (entry_size,) = struct.unpack_from('<I', hdr, 84)
        (entries_crc,) = struct.unpack_from('<I', hdr, 88)

        if header_size < 92 or header_size > 512:
            raise VerifyError('GPT 头 headerSize 异常: %d' % header_size)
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
        if entries_lba + (entries_bytes + 511) // 512 > first_usable_lba:
            raise VerifyError('GPT 主分区表与可用区重叠或越界')
        if first_usable_lba < 2 or last_usable_lba < first_usable_lba or last_usable_lba >= alt_lba:
            raise VerifyError('GPT 头可用 LBA 范围异常')
        entries = read_exact(f, entries_lba * 512, entries_bytes)
        if zlib.crc32(entries) & 0xFFFFFFFF != entries_crc:
            raise VerifyError('GPT 分区表项 CRC32 不符（分区表损坏）')

        if entries[:16] != ESP_GUID:
            raise VerifyError('镜像 p1 不是 EFI System (EF00) 分区')

        if alt_lba != total_sectors - 1:
            raise VerifyError(
                'GPT 主头 alternateLBA=%d 与镜像总扇区 %d 不匹配（镜像可能被截断或有尾部附加数据）'
                % (alt_lba, total_sectors))
        backup = read_exact(f, alt_lba * 512, 512)
        if backup[:8] != b'EFI PART':
            raise VerifyError('镜像末尾缺少 GPT 备份头（镜像可能被截断）')
        (b_header_size,) = struct.unpack_from('<I', backup, 12)
        (b_header_crc,) = struct.unpack_from('<I', backup, 16)
        (b_my_lba,) = struct.unpack_from('<Q', backup, 24)
        (b_alt_lba,) = struct.unpack_from('<Q', backup, 32)
        (b_first_usable_lba,) = struct.unpack_from('<Q', backup, 40)
        (b_last_usable_lba,) = struct.unpack_from('<Q', backup, 48)
        (b_entries_lba,) = struct.unpack_from('<Q', backup, 72)
        (b_num_entries,) = struct.unpack_from('<I', backup, 80)
        (b_entry_size,) = struct.unpack_from('<I', backup, 84)
        (b_entries_crc,) = struct.unpack_from('<I', backup, 88)
        if b_header_size < 92 or b_header_size > 512 or b_my_lba != alt_lba:
            raise VerifyError('GPT 备份头字段异常')
        b_zero = bytearray(backup[:b_header_size])
        b_zero[16:20] = b'\x00\x00\x00\x00'
        if zlib.crc32(bytes(b_zero)) & 0xFFFFFFFF != b_header_crc:
            raise VerifyError('GPT 备份头 CRC32 不符（备份头损坏）')
        if b_alt_lba != 1:
            raise VerifyError('GPT 备份头 alternateLBA 应为 1，实际 %d' % b_alt_lba)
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
    if '--json' in args:
        as_json = True
        args.remove('--json')
    if len(args) != 1 or args[0] in ('-h', '--help'):
        sys.stderr.write('用法: shuyuan-verify-image.py <image> [--json]\n')
        return 2
    try:
        info = verify_image(args[0])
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