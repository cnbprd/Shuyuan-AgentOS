#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""D1081：GPT 镜像校验一致性 fixture 生成器（纯标准库）。

生成一组 1 MiB（2048 扇区）的 GPT + UEFI 最小镜像：1 个合法基线 + 若干单点故障变异，
用于五端校验器（Windows exe --check-image / common python / common perl /
Linux 铸简台 --check-image / macOS 铸简台 --check-image）的 accept/reject 一致性回归。

用法：python3 gen-gpt-fixtures.py <out-dir>
输出：<out-dir>/<name>.img（部分带 .img.sha256）、<out-dir>/manifest.tsv（name<TAB>accept|reject<TAB>desc）
"""
import hashlib
import os
import struct
import sys
import zlib

SECTOR = 512
TOTAL = 2048
FIRST_USABLE = 34
LAST_USABLE = TOTAL - 34          # 2014
ENTRIES_LBA = 2
BACKUP_ENTRIES_LBA = TOTAL - 33   # 2015
BACKUP_HDR_LBA = TOTAL - 1        # 2047
NUM_ENTRIES = 128
ENTRY_SIZE = 128
DISK_GUID = bytes(range(0x10, 0x20))

ESP_GUID = bytes([0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
                  0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B])
LINUX_GUID = bytes([0xAF, 0x3D, 0xC6, 0x0F, 0x83, 0x84, 0x72, 0x47,
                    0x8E, 0x79, 0x3D, 0x69, 0xD8, 0x47, 0x7D, 0xE4])
UNIQ1 = bytes([0x11] * 16)
UNIQ2 = bytes([0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x44, 0x44,
               0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55])


def crc32(b):
    return zlib.crc32(b) & 0xFFFFFFFF


def make_entry(type_guid, unique, first, last, name):
    e = bytearray(ENTRY_SIZE)
    e[0:16] = type_guid
    e[16:32] = unique
    struct.pack_into('<QQQ', e, 32, first, last, 0)
    nm = name.encode('utf-16-le')[:72]
    e[56:56 + len(nm)] = nm
    return e


def make_entries(p1_type=ESP_GUID, p1_unique=UNIQ1, p1_first=64, p1_last=1024,
                 p2_type=LINUX_GUID, p2_unique=UNIQ2, p2_first=1025, p2_last=LAST_USABLE):
    arr = bytearray(NUM_ENTRIES * ENTRY_SIZE)
    arr[0:ENTRY_SIZE] = make_entry(p1_type, p1_unique, p1_first, p1_last, 'EFI System')
    arr[ENTRY_SIZE:2 * ENTRY_SIZE] = make_entry(p2_type, p2_unique, p2_first, p2_last, 'payload')
    return bytes(arr)


def make_header(my_lba, alt_lba, first_usable, last_usable, disk_guid, entries_lba,
                entries_crc, revision=0x00010000, header_size=92, reserved=b'\x00\x00\x00\x00',
                header_crc=None, num_entries=NUM_ENTRIES, entry_size=ENTRY_SIZE,
                sig=b'EFI PART'):
    h = bytearray(512)
    h[0:8] = sig
    struct.pack_into('<IIII', h, 8, revision, header_size, 0, 0)
    h[20:24] = reserved
    struct.pack_into('<QQQQ', h, 24, my_lba, alt_lba, first_usable, last_usable)
    h[56:72] = disk_guid
    struct.pack_into('<Q', h, 72, entries_lba)
    struct.pack_into('<III', h, 80, num_entries, entry_size, entries_crc)
    if header_crc is None:
        hc = bytearray(h[:header_size])
        hc[16:20] = b'\x00\x00\x00\x00'
        header_crc = crc32(bytes(hc))
    struct.pack_into('<I', h, 16, header_crc)
    return bytes(h)


def make_mbr(lba_count=TOTAL, sig=(0x55, 0xAA), ee=True, slot=0):
    m = bytearray(512)
    if ee:
        off = 446 + 16 * slot
        m[off] = 0x00
        m[off + 1:off + 4] = b'\x00\x02\x00'
        m[off + 4] = 0xEE
        m[off + 5:off + 8] = b'\xff\xff\xff'
        struct.pack_into('<II', m, off + 8, 1, lba_count - 1)
    if sig is not None:
        m[510], m[511] = sig
    return bytes(m)


class Spec(object):
    def __init__(self):
        self.entries = make_entries()
        ec = crc32(self.entries)
        self.p = dict(my_lba=1, alt_lba=TOTAL - 1, first_usable=FIRST_USABLE,
                      last_usable=LAST_USABLE, disk_guid=DISK_GUID,
                      entries_lba=ENTRIES_LBA, entries_crc=ec)
        self.b = dict(my_lba=TOTAL - 1, alt_lba=1, first_usable=FIRST_USABLE,
                      last_usable=LAST_USABLE, disk_guid=DISK_GUID,
                      entries_lba=BACKUP_ENTRIES_LBA, entries_crc=ec)
        self.p_kw = {}
        self.b_kw = {}
        self.b_entries = None
        self.mbr = make_mbr()
        self.extra = b''
        self.cut = 0

    def render(self):
        img = bytearray(TOTAL * SECTOR)
        img[0:512] = self.mbr
        img[512:1024] = make_header(**dict(self.p, **self.p_kw))
        ent_off = ENTRIES_LBA * SECTOR
        img[ent_off:ent_off + len(self.entries)] = self.entries
        bent = self.entries if self.b_entries is None else self.b_entries
        boff = BACKUP_ENTRIES_LBA * SECTOR
        img[boff:boff + len(bent)] = bent
        img[BACKUP_HDR_LBA * SECTOR:(BACKUP_HDR_LBA + 1) * SECTOR] = make_header(**dict(self.b, **self.b_kw))
        if self.cut:
            img = img[:len(img) - self.cut * SECTOR]
        return bytes(img) + self.extra


def with_entries(s, entries, sync_backup_crc=True):
    s.entries = bytes(entries)
    ec = crc32(s.entries)
    s.p['entries_crc'] = ec
    if sync_backup_crc:
        s.b['entries_crc'] = ec
    return s


def sidecar_for(data, name):
    return (hashlib.sha256(data).hexdigest() + '  ' + name + '\n').encode('ascii')


def cases():
    """返回 [(name, expect_accept, desc, builder)]；builder() -> (bytes, sidecar_bytes_or_None, symlink_target_or_None)"""
    out = []

    def simple(name, accept, desc, fn):
        out.append((name, accept, desc, fn))

    def s_base():
        return Spec()

    # ---- 应当接受 ----
    simple('00-base', True, '合法 GPT 基线：2048 扇区，p1 ESP(64..1024) + p2 Linux(1025..2014)，主/备头与分区表自洽', lambda: (Spec().render(), None, None))

    def b01():
        s = Spec(); data = s.render()
        return (data, sidecar_for(data, '01-sidecar-ok.img'), None)
    simple('01-sidecar-ok', True, '合法基线 + 同名 .sha256 摘要匹配', b01)

    def b02():
        s = Spec(); s.mbr = make_mbr(slot=1); return (s.render(), None, None)
    simple('02-mbr-ee-slot2', True, '0xEE 保护分区表项放在 MBR 第 2 个槽位（任意槽位均合法）', b02)

    # ---- 主头 / MBR ----
    def b10():
        s = Spec(); s.mbr = make_mbr(sig=(0x00, 0x00)); return (s.render(), None, None)
    simple('10-mbr-sig', False, 'MBR 510/511 不是 55AA', b10)

    def b11():
        s = Spec(); s.mbr = make_mbr(ee=False); return (s.render(), None, None)
    simple('11-mbr-no-ee', False, 'MBR 四个分区槽位都没有 0xEE 保护项（Windows 旧版未查）', b11)

    def b12():
        s = Spec(); s.p_kw['revision'] = 0x00010001; return (s.render(), None, None)
    simple('12-gpt-revision', False, 'GPT 主头 revision=0x00010001（Windows 旧版未查）', b12)

    def b13():
        s = Spec(); s.p_kw['reserved'] = b'\x01\x00\x00\x00'; return (s.render(), None, None)
    simple('13-gpt-reserved', False, 'GPT 主头保留字段（offset 20..23）非零（Windows 旧版未查）', b13)

    def b14():
        s = Spec(); s.p_kw['header_crc'] = 0xDEADBEEF; return (s.render(), None, None)
    simple('14-primary-header-crc', False, 'GPT 主头 CRC32 写坏', b14)

    def b15():
        s = Spec(); s.p['entries_crc'] = crc32(s.entries) ^ 0xFFFFFFFF; return (s.render(), None, None)
    simple('15-primary-entries-crc', False, '主头里的分区表项 CRC32 与分区表不符', b15)

    def b16():
        s = Spec(); with_entries(s, make_entries(p1_type=LINUX_GUID)); return (s.render(), None, None)
    simple('16-p1-not-esp', False, 'p1 类型 GUID 不是 EFI System (EF00)', b16)

    def b17():
        s = Spec(); with_entries(s, make_entries(p1_unique=b'\x00' * 16)); return (s.render(), None, None)
    simple('17-unique-zero', False, 'p1 唯一 GUID 全零（Windows 旧版未查）', b17)

    def b18():
        s = Spec(); with_entries(s, make_entries(p2_unique=UNIQ1)); return (s.render(), None, None)
    simple('18-unique-dup', False, 'p2 唯一 GUID 与 p1 重复（Windows 旧版未查）', b18)

    def b19():
        s = Spec(); with_entries(s, make_entries(p1_first=1024, p1_last=64)); return (s.render(), None, None)
    simple('19-lba-inverted', False, 'p1 first_lba(1024) > last_lba(64)（Windows 旧版未查）', b19)

    def b20():
        s = Spec(); with_entries(s, make_entries(p2_last=LAST_USABLE + 1)); return (s.render(), None, None)
    simple('20-lba-outside-usable', False, 'p2 last_lba(2015) 超出可用区上界 2014（Windows 旧版未查）', b20)

    def b21():
        s = Spec(); with_entries(s, make_entries(p2_first=1000)); return (s.render(), None, None)
    simple('21-overlap', False, 'p2 first_lba(1000) 与 p1(64..1024) 重叠（Windows 旧版未查）', b21)

    def b22():
        s = Spec()
        e = bytearray(NUM_ENTRIES * ENTRY_SIZE)
        with_entries(s, e)
        return (s.render(), None, None)
    simple('22-no-partitions', False, '所有分区项为空（p1 不是 EF00）', b22)

    def b23():
        s = Spec(); s.p['alt_lba'] = TOTAL - 2; return (s.render(), None, None)
    simple('23-alt-mismatch', False, '主头 alternateLBA=2046 与镜像总扇区 2048 不匹配', b23)

    def b24():
        s = Spec(); s.b_kw['sig'] = b'EFI PARX'; return (s.render(), None, None)
    simple('24-backup-sig', False, '镜像末扇区不是 GPT 备份头（签名坏）', b24)

    def b25():
        s = Spec(); s.b_kw['header_crc'] = 0x12345678; return (s.render(), None, None)
    simple('25-backup-header-crc', False, 'GPT 备份头 CRC32 写坏', b25)

    def b26():
        s = Spec(); s.b['alt_lba'] = 2; return (s.render(), None, None)
    simple('26-backup-alt-lba', False, '备份头 alternateLBA=2（应为 1）', b26)

    def b27():
        s = Spec(); s.b['first_usable'] = 36; return (s.render(), None, None)
    simple('27-backup-usable', False, '备份头 first_usable=36 与主头 34 不一致', b27)

    def b28():
        s = Spec(); s.b_kw['num_entries'] = 64; return (s.render(), None, None)
    simple('28-backup-num-entries', False, '备份头 num_entries=64 与主头 128 不一致', b28)

    def b29():
        s = Spec(); s.b['entries_crc'] = crc32(s.entries) ^ 0xFF; return (s.render(), None, None)
    simple('29-backup-entries-crc-field', False, '备份头 entries_crc 字段与主头不一致', b29)

    def b30():
        s = Spec()
        be = bytearray(s.entries)
        be[ENTRY_SIZE + 56] = 0x40   # 修改备份表 p2 名称首字节
        s.b_entries = bytes(be)
        return (s.render(), None, None)
    simple('30-backup-array-tamper', False, '备份分区表项数组与主表不一致（CRC 也对不上）', b30)

    def b31():
        s = Spec(); s.b_kw['disk_guid'] = bytes(range(0x30, 0x40)); return (s.render(), None, None)
    simple('31-backup-disk-guid', False, '备份头磁盘 GUID 与主头不一致（Windows 旧版未查）', b31)

    def b32():
        s = Spec(); s.b_kw['revision'] = 0x00010001; return (s.render(), None, None)
    simple('32-backup-revision', False, '备份头 revision=0x00010001（Windows 旧版未查）', b32)

    def b33():
        s = Spec(); s.b_kw['reserved'] = b'\x02\x00\x00\x00'; return (s.render(), None, None)
    simple('33-backup-reserved', False, '备份头保留字段非零（Windows 旧版未查）', b33)

    def b34():
        s = Spec(); s.cut = 1; return (s.render(), None, None)
    simple('34-truncated', False, '截断最后 1 个扇区（备份头丢失）', b34)

    def b35():
        s = Spec(); s.extra = b'X' * 100; return (s.render(), None, None)
    simple('35-size-not-512', False, '镜像尾部多 100 字节（不是 512 整数倍）', b35)

    def b36():
        return (b'\x00' * 2048, None, None)
    simple('36-too-small', False, '镜像 2048 字节（< 4096，过小）', b36)

    def b37():
        s = Spec(); data = s.render()
        return (data, (b'0' * 64 + b'  x\n'), None)
    simple('37-sidecar-mismatch', False, '同名 .sha256 摘要与镜像不符', b37)

    def b38():
        s = Spec(); data = s.render()
        return (data, b'not-a-sha256\n', None)
    simple('38-sidecar-badformat', False, '同名 .sha256 首字段不是 64 位十六进制', b38)

    def b39():
        s = Spec(); with_entries(s, make_entries(p1_first=33)); return (s.render(), None, None)
    simple('39-p1-first-below-usable', False, 'p1 first_lba(33) < first_usable(34)（Windows 旧版未查）', b39)

    simple('40-symlink-valid', False, '指向合法基线的符号链接（Windows 旧版跟随链接放行）', lambda: (None, None, '00-base.img'))

    def b41():
        s = Spec(); data = s.render()
        return (data, ('link', '01-sidecar-ok.img.sha256'), None)
    simple('41-sidecar-symlink', False, '同名 .sha256 是指向合法摘要文件的符号链接（Windows 旧版跟随链接放行）', b41)

    def b42():
        s = Spec(); data = s.render()
        line = hashlib.sha256(data).hexdigest() + ' ' + ('a' * 5000) + '\n'
        return (data, line.encode('ascii'), None)
    simple('42-sidecar-long-line', False, '同名 .sha256 首行 5065 字节（>4096 上限；Windows 旧版放行）', b42)

    simple('43-hardlink-valid', True, '指向合法基线的硬链接（不是符号链接，应正常通过）', lambda: (None, None, None, '00-base.img'))
    return out


def main(argv):
    if len(argv) != 2:
        sys.stderr.write('用法: gen-gpt-fixtures.py <out-dir>\n')
        return 2
    outdir = argv[1]
    if not os.path.isdir(outdir):
        os.makedirs(outdir)
    rows = []
    for name, accept, desc, fn in cases():
        row = fn()
        data, sidecar, link = row[0], row[1], row[2]
        hardlink = row[3] if len(row) > 3 else None
        path = os.path.join(outdir, name + '.img')
        if os.path.lexists(path):
            os.remove(path)
        sc_path = path + '.sha256'
        if os.path.lexists(sc_path):
            os.remove(sc_path)
        if link is not None:
            os.symlink(link, path)
        elif hardlink is not None:
            os.link(os.path.join(outdir, hardlink), path)
        else:
            with open(path, 'wb') as f:
                f.write(data)
        if isinstance(sidecar, tuple):
            os.symlink(sidecar[1], sc_path)
        elif sidecar is not None:
            with open(sc_path, 'wb') as f:
                f.write(sidecar)
        rows.append((name, 'accept' if accept else 'reject', desc))
        print('%-30s %-6s %s' % (name, 'accept' if accept else 'reject', desc))
    with open(os.path.join(outdir, 'manifest.tsv'), 'w', encoding='utf-8') as f:
        for name, exp, desc in rows:
            f.write('%s\t%s\t%s\n' % (name, exp, desc))
    acc = sum(1 for r in rows if r[1] == 'accept')
    print('TOTAL=%d accept=%d reject=%d dir=%s' % (len(rows), acc, len(rows) - acc, outdir))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))