#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# normalize-ext4-times.py — pin every in-use inode's timestamps in an ext4 payload
# image to one fixed value (D1079: reproducible install-USB image builds, default
# non-reuse payload path).
#
# Why: mke2fs -d copies the source files' atime/mtime/ctime into the new inodes and
# stamps "now" into crtime, so two payload builds from identical inputs differ in
# those fields.  With SOURCE_DATE_EPOCH set, build-install-usb-image.sh runs mke2fs
# with a fixed filesystem UUID / hash seed and E2FSPROGS_FAKE_TIME (superblock,
# group descriptors and journal then carry fixed values) and afterwards runs this
# tool to pin the inode times.
#
# Usage: normalize-ext4-times.py --epoch <seconds since 1970-01-01T00:00:00Z> \
#            [--debugfs <path>] <image>
#
# Rewritten (only in-use inodes, taken from each block group's inode bitmap):
#   i_atime  (0x08) = epoch    i_atime_extra  (0x8C) = 0
#   i_ctime  (0x0C) = epoch    i_ctime_extra  (0x84) = 0
#   i_mtime  (0x10) = epoch    i_mtime_extra  (0x88) = 0
#   i_crtime (0x90) = epoch    i_crtime_extra (0x94) = 0   (inode_size >= 152)
# Nothing else is rewritten: block pointers, sizes, generation, flags, xattrs,
# directory blocks, bitmaps, superblock and inode checksums are not touched by
# this tool.  The writes are performed by e2fsprogs' debugfs (set_inode_field) so
# the metadata_csum inode CRC32C checksums are recomputed correctly;
# E2FSPROGS_FAKE_TIME=<epoch> is exported to debugfs as well so any superblock
# write time it refreshes stays fixed.
# The edit is transactional: the image is copied to a sibling temp file,
# normalized and verified there, and only then renamed over the original — any
# failure (bad magic, non-ext4, truncated image, missing debugfs, debugfs error,
# post-check mismatch) exits 1 and leaves the original file byte-for-byte
# unchanged.

import argparse
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time

EXT4_MAGIC = 0xEF53
EXT4_EPOCH_MIN = 315532800   # 1980-01-01T00:00:00Z
EXT4_EPOCH_MAX = 4354819198  # 2107-12-31T23:59:58Z
INCOMPAT_64BIT = 0x80
INCOMPAT_META_BG = 0x10
RO_COMPAT_BIGALLOC = 0x200
INODE_CRTIME_MIN_SIZE = 0x98   # i_crtime (0x90) + i_crtime_extra (0x94)


def die(msg):
    sys.stderr.write("normalize-ext4-times: ERROR: %s\n" % msg)
    sys.exit(1)


def _u16(buf, off):
    return struct.unpack_from("<H", buf, off)[0]


def _u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def _pread_exact(fd, offset, size, what):
    out = bytearray()
    while len(out) < size:
        chunk = os.pread(fd, size - len(out), offset + len(out))
        if not chunk:
            die("image truncated while reading %s at offset %d" % (what, offset))
        out += chunk
    return bytes(out)


def _write_all(fd, data):
    view = memoryview(data)
    while len(view):
        written = os.write(fd, view)
        if written <= 0:
            die("short write while staging the normalized copy")
        view = view[written:]


class Ext4Image(object):
    """Layout facts read from the primary superblock (byte offset 1024)."""

    def __init__(self, sb):
        if len(sb) < 1024:
            die("superblock too short (%d bytes)" % len(sb))
        magic = _u16(sb, 0x38)
        if magic != EXT4_MAGIC:
            die("not an ext2/3/4 filesystem: bad superblock magic 0x%04X" % magic)
        log_bs = _u32(sb, 0x18)
        if log_bs > 6:
            die("unsupported block size (log_block_size=%d)" % log_bs)
        self.block_size = 1024 << log_bs
        self.inodes_count = _u32(sb, 0x00)
        blocks_lo = _u32(sb, 0x04)
        self.first_data_block = _u32(sb, 0x14)
        self.blocks_per_group = _u32(sb, 0x20)
        self.inodes_per_group = _u32(sb, 0x28)
        self.inode_size = _u16(sb, 0x58)
        self.feature_incompat = _u32(sb, 0x60)
        self.feature_ro_compat = _u32(sb, 0x64)
        if self.feature_incompat & INCOMPAT_META_BG:
            die("meta_bg filesystems are not supported")
        if self.feature_ro_compat & RO_COMPAT_BIGALLOC:
            die("bigalloc filesystems are not supported")
        self.is64 = bool(self.feature_incompat & INCOMPAT_64BIT)
        self.desc_size = _u16(sb, 0xFE) if self.is64 else 32
        if self.is64 and self.desc_size < 64:
            die("64bit feature is set but group descriptor size is %d" % self.desc_size)
        blocks_hi = _u32(sb, 0x150) if self.is64 else 0
        self.blocks_count = blocks_lo | (blocks_hi << 32)
        if (self.inodes_count < 1 or self.inodes_per_group < 1
                or self.blocks_per_group < 1 or self.blocks_count < 1):
            die("incomplete superblock (inodes=%d inodes_per_group=%d blocks_per_group=%d blocks=%d)"
                % (self.inodes_count, self.inodes_per_group, self.blocks_per_group, self.blocks_count))
        if (self.inode_size < 128 or self.inode_size > self.block_size
                or (self.inode_size & (self.inode_size - 1))):
            die("unsupported inode size: %d" % self.inode_size)
        self.groups = (self.blocks_count + self.blocks_per_group - 1) // self.blocks_per_group
        self.gdt_offset = (self.first_data_block + 1) * self.block_size

    def desc_offset(self, group):
        return self.gdt_offset + group * self.desc_size

    def parse_desc(self, desc):
        bitmap = _u32(desc, 0x04)
        table = _u32(desc, 0x08)
        if self.is64 and self.desc_size >= 64:
            bitmap |= _u32(desc, 0x24) << 32
            table |= _u32(desc, 0x28) << 32
        return bitmap, table


def open_image(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as exc:
        die("cannot open %s: %s" % (path, exc.strerror or exc))
    try:
        st = os.fstat(fd)
    except OSError as exc:
        os.close(fd)
        die("cannot stat %s: %s" % (path, exc.strerror or exc))
    if not stat.S_ISREG(st.st_mode):
        os.close(fd)
        die("not a regular file: %s" % path)
    return fd, st


def load_image(fd, size):
    if size < 2048:
        die("image too small for an ext4 superblock (%d bytes)" % size)
    sb = _pread_exact(fd, 1024, 1024, "superblock")
    img = Ext4Image(sb)
    gdt_end = img.gdt_offset + img.groups * img.desc_size
    if gdt_end > size:
        die("image truncated: group descriptors end at %d but file is %d bytes" % (gdt_end, size))
    fs_end = img.blocks_count * img.block_size
    if fs_end > size:
        die("image truncated: filesystem blocks cover %d bytes but file is %d bytes" % (fs_end, size))
    return img


def collect_in_use_inodes(fd, img):
    inodes = []
    for g in range(img.groups):
        desc = _pread_exact(fd, img.desc_offset(g), img.desc_size, "group descriptor %d" % g)
        bitmap_block, table_block = img.parse_desc(desc)
        if bitmap_block < 1 or bitmap_block >= img.blocks_count:
            die("group %d has invalid inode bitmap block %d" % (g, bitmap_block))
        if table_block < 1 or table_block >= img.blocks_count:
            die("group %d has invalid inode table block %d" % (g, table_block))
        bmp = _pread_exact(fd, bitmap_block * img.block_size, img.block_size, "inode bitmap %d" % g)
        base = g * img.inodes_per_group + 1
        limit = min(img.inodes_per_group, img.inodes_count - base + 1)
        for i in range(limit):
            if bmp[i >> 3] & (1 << (i & 7)):
                inodes.append(base + i)
    return inodes


def read_inode(fd, img, ino):
    if ino < 1 or ino > img.inodes_count:
        die("inode %d out of range 1..%d" % (ino, img.inodes_count))
    g = (ino - 1) // img.inodes_per_group
    idx = (ino - 1) % img.inodes_per_group
    desc = _pread_exact(fd, img.desc_offset(g), img.desc_size, "group descriptor %d" % g)
    _, table_block = img.parse_desc(desc)
    off = table_block * img.block_size + idx * img.inode_size
    return _pread_exact(fd, off, img.inode_size, "inode %d" % ino)


def inode_time_fields(inode, inode_size):
    """Return [(name, value_off, extra_off, value, extra)] for one inode."""
    out = [("atime", 0x08, 0x8C, _u32(inode, 0x08), _u32(inode, 0x8C)),
           ("ctime", 0x0C, 0x84, _u32(inode, 0x0C), _u32(inode, 0x84)),
           ("mtime", 0x10, 0x88, _u32(inode, 0x10), _u32(inode, 0x88))]
    if inode_size >= INODE_CRTIME_MIN_SIZE:
        out.append(("crtime", 0x90, 0x94, _u32(inode, 0x90), _u32(inode, 0x94)))
    return out


def build_debugfs_script(inodes, epoch, inode_size):
    fields = ["atime", "ctime", "mtime"]
    if inode_size >= INODE_CRTIME_MIN_SIZE:
        fields.append("crtime")
    lines = []
    for ino in inodes:
        for name in fields:
            lines.append("set_inode_field <%d> %s @%d" % (ino, name, epoch))
    return "\n".join(lines) + "\n"


def verify_normalized(path, epoch, expect_inodes):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as exc:
        die("cannot open normalized copy: %s" % (exc.strerror or exc))
    try:
        st = os.fstat(fd)
        img = load_image(fd, st.st_size)
        inodes = collect_in_use_inodes(fd, img)
        if inodes != expect_inodes:
            die("inode set changed during normalization (%d -> %d)"
                % (len(expect_inodes), len(inodes)))
        bad = 0
        first_bad = None
        for ino in inodes:
            for name, _voff, _eoff, value, extra in inode_time_fields(read_inode(fd, img, ino), img.inode_size):
                if value != epoch or extra != 0:
                    bad += 1
                    if first_bad is None:
                        first_bad = "inode %d %s=%d extra=%d" % (ino, name, value, extra)
        if bad:
            die("verification failed after debugfs: %d timestamp field(s) not pinned (first: %s)"
                % (bad, first_bad))
        return img, inodes
    finally:
        os.close(fd)


def main():
    ap = argparse.ArgumentParser(
        prog="normalize-ext4-times.py",
        description="Pin every in-use inode timestamp of an ext4 image to one epoch.",
    )
    ap.add_argument("--epoch", required=True, help="seconds since 1970-01-01T00:00:00Z (1980..2107)")
    ap.add_argument("--debugfs", default=None, help="debugfs binary (default: from PATH)")
    ap.add_argument("image", help="ext4 image file, rewritten atomically")
    args = ap.parse_args()
    ep = args.epoch
    if not re.match(r"^[0-9]{1,10}$", ep):
        die("--epoch must be a decimal integer in 1980..2107 range: %r" % ep)
    if len(ep) > 1 and ep[0] == "0":
        die("--epoch must not have leading zeros: %r" % ep)
    epoch = int(ep)
    if epoch < EXT4_EPOCH_MIN or epoch > EXT4_EPOCH_MAX:
        die("epoch %d is outside the supported range %d..%d" % (epoch, EXT4_EPOCH_MIN, EXT4_EPOCH_MAX))
    stamp = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(epoch))
    debugfs = args.debugfs or shutil.which("debugfs")
    if not debugfs:
        die("debugfs not found (install e2fsprogs or pass --debugfs)")

    image = os.path.abspath(args.image)
    directory = os.path.dirname(image)
    fd, st = open_image(image)
    tmp_path = None
    tmp_fd = None
    cfd = -1
    cpath = None
    try:
        img = load_image(fd, st.st_size)
        inodes = collect_in_use_inodes(fd, img)
        if not inodes:
            die("no in-use inodes found")

        tmp_path = os.path.join(directory, ".%s.norm-ext4.%d.tmp" % (os.path.basename(image), os.getpid()))
        try:
            tmp_fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except OSError as exc:
            die("cannot create temporary file next to %s: %s" % (image, exc.strerror or exc))
        copied = 0
        while copied < st.st_size:
            chunk = os.pread(fd, min(8 << 20, st.st_size - copied), copied)
            if not chunk:
                die("short read while staging the normalized copy at offset %d" % copied)
            _write_all(tmp_fd, chunk)
            copied += len(chunk)
        try:
            os.fsync(tmp_fd)
            os.fchmod(tmp_fd, stat.S_IMODE(st.st_mode))
            os.fchown(tmp_fd, st.st_uid, st.st_gid)
        except OSError:
            pass
        os.close(tmp_fd)
        tmp_fd = None

        script = build_debugfs_script(inodes, epoch, img.inode_size)
        try:
            cfd, cpath = tempfile.mkstemp(prefix="norm-ext4-cmds.", suffix=".txt")
            _write_all(cfd, script.encode("ascii"))
            os.close(cfd)
            cfd = -1
        except OSError as exc:
            die("cannot write debugfs command file: %s" % (exc.strerror or exc))
        env = dict(os.environ)
        env["E2FSPROGS_FAKE_TIME"] = str(epoch)
        try:
            proc = subprocess.run([debugfs, "-w", "-f", cpath, tmp_path],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
        except OSError as exc:
            die("cannot run debugfs: %s" % (exc.strerror or exc))
        if proc.returncode != 0:
            tail = proc.stdout.decode("utf-8", "replace").strip().splitlines()[-3:]
            die("debugfs failed with rc=%d: %s" % (proc.returncode, " | ".join(tail)))

        verify_normalized(tmp_path, epoch, inodes)
        os.replace(tmp_path, image)
        tmp_path = None
        print("normalize-ext4-times: ext4, %d groups, %d in-use inodes, normalized times -> %s (epoch %d)"
              % (img.groups, len(inodes), stamp, epoch))
    finally:
        if cfd >= 0:
            os.close(cfd)
        if cpath is not None:
            try:
                os.unlink(cpath)
            except OSError:
                pass
        if tmp_fd is not None:
            os.close(tmp_fd)
        if tmp_path is not None:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        os.close(fd)


if __name__ == "__main__":
    main()