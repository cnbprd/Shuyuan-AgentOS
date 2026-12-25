#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# normalize-fat-times.py — pin every in-use FAT directory entry's timestamps in an
# ESP image to one fixed value (D1078: reproducible install-USB image builds).
#
# Why: mtools (mcopy/mlabel) stamp directory entries with the current time, so two
# builds from identical inputs differ only in those date/time fields.  With
# SOURCE_DATE_EPOCH set, build-install-usb-image.sh runs this tool on the staged
# ESP so the finished GPT raw image (GPT + ESP + payload) hashes identically
# across rebuilds.
#
# Usage: normalize-fat-times.py --epoch <seconds since 1970-01-01T00:00:00Z> <image>
#
# Rewritten (only in-use 8.3 entries: files, directories, volume label; deleted
# 0xE5 slots and LFN slots are left alone):
#   byte 13       creation time tenths      -> 0
#   bytes 14..15  creation time             -> fixed (2-second granularity)
#   bytes 16..17  creation date             -> fixed
#   bytes 18..19  last access date          -> fixed
#   bytes 22..23  write time                -> fixed
#   bytes 24..25  write date                -> fixed
# Cluster numbers, sizes, attributes, names and file contents are never touched.
# The whole directory tree is validated and buffered first; the file is rewritten
# only if every check passed (bad BPB, FAT12, out-of-range cluster, chain loop,
# shared directory cluster, truncated image => exit 1, image unchanged).

import argparse
import os
import re
import stat
import struct
import sys
import time

FAT_EPOCH_MIN = 315532800   # 1980-01-01T00:00:00Z
FAT_EPOCH_MAX = 4354819198  # 2107-12-31T23:59:58Z


def die(msg):
    sys.stderr.write("normalize-fat-times: ERROR: %s\n" % msg)
    sys.exit(1)


def epoch_to_fat(epoch):
    if epoch < FAT_EPOCH_MIN or epoch > FAT_EPOCH_MAX:
        die("epoch %d is outside the FAT range %d..%d" % (epoch, FAT_EPOCH_MIN, FAT_EPOCH_MAX))
    try:
        t = time.gmtime(epoch)
    except (OverflowError, OSError, ValueError) as exc:
        die("epoch %d cannot be converted: %s" % (epoch, exc))
    if t.tm_year < 1980 or t.tm_year > 2107:
        die("epoch %d is outside the FAT year range 1980..2107" % epoch)
    fdate = ((t.tm_year - 1980) << 9) | (t.tm_mon << 5) | t.tm_mday
    fsec = t.tm_sec - (t.tm_sec % 2)
    ftime = (t.tm_hour << 11) | (t.tm_min << 5) | (fsec >> 1)
    return fdate, ftime, time.strftime("%Y-%m-%d %H:%M:%S UTC", t)


class FatImage(object):
    def __init__(self, data):
        self.d = data
        if len(data) < 512:
            die("image too small for a FAT boot sector (%d bytes)" % len(data))
        b = data[:512]
        if b[510:512] != b"\x55\xaa":
            die("missing 0x55AA boot signature")
        bps = struct.unpack_from("<H", b, 11)[0]
        spc = b[13]
        reserved = struct.unpack_from("<H", b, 14)[0]
        nfats = b[16]
        root_ent = struct.unpack_from("<H", b, 17)[0]
        tot16 = struct.unpack_from("<H", b, 19)[0]
        fatsz16 = struct.unpack_from("<H", b, 22)[0]
        tot32 = struct.unpack_from("<I", b, 32)[0]
        fatsz32 = struct.unpack_from("<I", b, 36)[0]
        total = tot16 if tot16 else tot32
        fatsz = fatsz16 if fatsz16 else fatsz32
        if bps not in (512, 1024, 2048, 4096):
            die("unsupported bytes-per-sector: %d" % bps)
        if spc == 0 or (spc & (spc - 1)):
            die("invalid sectors-per-cluster: %d" % spc)
        if reserved == 0 or nfats == 0 or total == 0 or fatsz == 0:
            die("incomplete BPB (reserved=%d nfats=%d total=%d fat_size=%d)" % (reserved, nfats, total, fatsz))
        self.bps = bps
        self.spc = spc
        self.fat_off = reserved * bps
        self.fat_bytes = fatsz * bps
        fat32 = root_ent == 0 and fatsz16 == 0
        ent_size = 4 if fat32 else 2
        if self.fat_bytes < 2 * ent_size:
            die("FAT is too small (%d bytes)" % self.fat_bytes)
        root_dir_sectors = (root_ent * 32 + bps - 1) // bps
        self.root_off = self.fat_off + nfats * self.fat_bytes
        self.root_bytes = root_ent * 32
        self.data_off = self.root_off + root_dir_sectors * bps
        if total * bps > len(data):
            die("image truncated: BPB total sectors %d > file size %d" % (total, len(data)))
        if self.fat_off + self.fat_bytes > len(data):
            die("FAT extends past end of image")
        data_sectors = total - self.data_off // bps
        self.clusters = data_sectors // spc
        if self.clusters < 1:
            die("no data clusters")
        if fat32:
            if self.clusters < 65525:
                die("FAT32 BPB but only %d clusters" % self.clusters)
            self.bits = 32
            self.root_cluster = struct.unpack_from("<I", b, 44)[0]
        else:
            if self.clusters >= 65525:
                die("non-FAT32 BPB but %d clusters" % self.clusters)
            if self.clusters < 4085:
                die("FAT12 images are not supported")
            self.bits = 16
            self.root_cluster = 0
        self.max_chain = self.clusters + 2

    def valid_cluster(self, c):
        return 2 <= c < self.max_chain

    def next_cluster(self, c):
        if self.bits == 32:
            off = self.fat_off + c * 4
            if off + 4 > self.fat_off + self.fat_bytes:
                die("cluster %d out of FAT range" % c)
            v = struct.unpack_from("<I", self.d, off)[0] & 0x0FFFFFFF
            if v == 0x0FFFFFF7:
                die("bad-cluster marker at cluster %d" % c)
            if v >= 0x0FFFFFF8:
                return None
            if v < 2:
                die("cluster chain ends in free/reserved cluster %d" % v)
            return v
        off = self.fat_off + c * 2
        if off + 2 > self.fat_off + self.fat_bytes:
            die("cluster %d out of FAT range" % c)
        v = struct.unpack_from("<H", self.d, off)[0]
        if v >= 0xFFF8:
            return None
        if v < 2:
            die("cluster chain ends in free/reserved cluster %d" % v)
        return v

    def chain(self, start, seen):
        out = []
        local = set()
        c = start
        while True:
            if not self.valid_cluster(c):
                die("cluster %d out of range (max %d)" % (c, self.max_chain - 1))
            if c in local:
                die("FAT chain loop at cluster %d" % c)
            if c in seen:
                die("cluster %d is shared by two directories" % c)
            local.add(c)
            seen.add(c)
            out.append(c)
            nxt = self.next_cluster(c)
            if nxt is None:
                return out
            c = nxt

    def cluster_view(self, c):
        off = self.data_off + (c - 2) * self.spc * self.bps
        size = self.spc * self.bps
        if off + size > len(self.d):
            die("cluster %d extends past end of image" % c)
        return off, size


def collect_entries(data, fat):
    """Return list of (absolute_offset, 32-byte entry) for every in-use 8.3 slot."""
    out = []
    seen = set()
    subdirs = []

    def scan(buf, base):
        pos = 0
        while pos + 32 <= len(buf):
            e = buf[pos:pos + 32]
            first = e[0]
            if first == 0x00:
                break
            if first == 0xE5:
                pos += 32
                continue
            attr = e[11]
            if attr == 0x0F:      # long-file-name slot: no timestamps, skip
                pos += 32
                continue
            out.append((base + pos, e))
            name = e[0:11]
            if (attr & 0x10) and name not in (b".          ", b"..         "):
                cl = struct.unpack_from("<H", e, 26)[0]      # DIR_FstClusLO
                if fat.bits == 32:
                    cl |= (struct.unpack_from("<H", e, 20)[0] & 0x0FFF) << 16  # DIR_FstClusHI
                if cl == 0:
                    die("directory entry at offset %d has cluster 0" % (base + pos))
                subdirs.append(cl)
            pos += 32

    if fat.bits == 32:
        subdirs.append(fat.root_cluster)
    else:
        scan(data[fat.root_off:fat.root_off + fat.root_bytes], fat.root_off)
    while subdirs:
        start = subdirs.pop(0)
        if not fat.valid_cluster(start):
            die("directory start cluster %d out of range" % start)
        for c in fat.chain(start, seen):
            off, size = fat.cluster_view(c)
            scan(data[off:off + size], off)
    return out


def apply_epoch(data, entries, fdate, ftime):
    for off, e in entries:
        if off + 32 > len(data):
            die("directory entry at offset %d extends past end of image" % off)
        patch = bytearray(e)
        patch[13] = 0
        struct.pack_into("<HH", patch, 14, ftime, fdate)  # creation time, creation date
        struct.pack_into("<H", patch, 18, fdate)          # last access date
        struct.pack_into("<HH", patch, 22, ftime, fdate)  # write time, write date
        data[off:off + 32] = bytes(patch)


def main():
    ap = argparse.ArgumentParser(
        prog="normalize-fat-times.py",
        description="Pin all in-use FAT directory-entry timestamps of an ESP image to one epoch.",
    )
    ap.add_argument("--epoch", required=True, help="seconds since 1970-01-01T00:00:00Z (1980..2107)")
    ap.add_argument("image", help="FAT16/FAT32 image file, rewritten in place")
    args = ap.parse_args()
    ep = args.epoch
    if not re.match(r"^[0-9]{1,10}$", ep):
        die("--epoch must be a decimal integer in 1980..2107 range: %r" % ep)
    if len(ep) > 1 and ep[0] == "0":
        die("--epoch must not have leading zeros: %r" % ep)
    epoch = int(ep)
    fdate, ftime, stamp = epoch_to_fat(epoch)
    try:
        fd = os.open(args.image, os.O_RDWR | os.O_NOFOLLOW)
    except OSError as exc:
        die("cannot open %s: %s" % (args.image, exc))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            die("not a regular file: %s" % args.image)
        with os.fdopen(fd, "r+b") as f:
            fd = -1
            data = bytearray(f.read())
            fat = FatImage(bytes(data))
            entries = collect_entries(bytes(data), fat)
            if not entries:
                die("no directory entries found")
            apply_epoch(data, entries, fdate, ftime)
            f.seek(0)
            f.write(data)
            f.truncate()
            f.flush()
    finally:
        if fd >= 0:
            os.close(fd)
    print("normalize-fat-times: FAT%d, %d clusters, normalized %d entries -> %s (epoch %d)"
          % (fat.bits, fat.clusters, len(entries), stamp, epoch))


if __name__ == "__main__":
    main()