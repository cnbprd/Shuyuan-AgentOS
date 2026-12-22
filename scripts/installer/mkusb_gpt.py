#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Create the Shuyuan OS installation USB raw image (GPT: p1 ESP + p2 ext4 payload).

This only writes a regular file (the USB image); it never opens a host block device.
"""
import argparse
import os
import stat
import struct
import sys
import tempfile
import uuid
import zlib

SECTOR = 512
ESP_TYPE = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
LINUX_FS_TYPE = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
DISK_GUID = uuid.UUID("53485559-5541-4E4F-5344-49534B303031").bytes_le
MAX_ESP_MIB = 65536
MAX_TOTAL_SECTORS = 0xFFFFFFFF
NAME_FIELD_BYTES = 72
CHUNK = 8 * 1024 * 1024


class MkusbError(Exception):
    pass


def fail(message):
    raise MkusbError(message)


def validate_part_name(value, label):
    if not isinstance(value, str) or value == "":
        fail("%s must be non-empty" % label)
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value):
        fail("%s contains control characters" % label)
    try:
        encoded = value.encode("utf-16-le")
    except UnicodeEncodeError:
        fail("%s is not valid Unicode" % label)
    if len(encoded) > NAME_FIELD_BYTES:
        fail("%s is too long (max 36 UTF-16 code units)" % label)
    return encoded


def name_units(value, label):
    encoded = validate_part_name(value, label)
    return [
        struct.unpack_from("<H", encoded, i)[0]
        for i in range(0, len(encoded), 2)
    ]


def entry(name, type_guid, unique_guid, first, last):
    if not (0 <= first <= last < (1 << 64)):
        fail("invalid partition bounds")
    units = name_units(name, "partition name")
    e = bytearray(128)
    e[0:16] = type_guid
    e[16:32] = unique_guid
    struct.pack_into("<QQQ", e, 32, first, last, 0)
    for i, unit in enumerate(units):
        struct.pack_into("<H", e, 56 + i * 2, unit)
    return bytes(e)


def header(cur, backup, first_usable, last_usable, entry_lba, entries_crc):
    h = bytearray(92)
    h[0:8] = b"EFI PART"
    struct.pack_into("<I", h, 8, 0x00010000)
    struct.pack_into("<I", h, 12, 92)
    struct.pack_into("<QQQQ", h, 24, cur, backup, first_usable, last_usable)
    h[56:72] = DISK_GUID
    struct.pack_into("<Q", h, 72, entry_lba)
    struct.pack_into("<III", h, 80, 128, 128, entries_crc)
    crc = zlib.crc32(bytes(h)) & 0xFFFFFFFF
    struct.pack_into("<I", h, 16, crc)
    return bytes(h) + bytes(512 - 92)


def write_all(fd, data):
    view = memoryview(data)
    while len(view):
        written = os.write(fd, view)
        if written <= 0:
            fail("short write to output image")
        view = view[written:]


def copy_exact_fd(dst_fd, src_fd, offset, size, label):
    os.lseek(dst_fd, offset, os.SEEK_SET)
    remaining = size
    while remaining:
        chunk = os.read(src_fd, min(CHUNK, remaining))
        if not chunk:
            fail("%s image truncated during copy" % label)
        write_all(dst_fd, chunk)
        remaining -= len(chunk)
    if os.read(src_fd, 1):
        fail("%s image changed size during copy" % label)


def validate_output_path(raw):
    if not isinstance(raw, str) or raw == "":
        fail("output path is empty")
    if "\x00" in raw or "\n" in raw or "\r" in raw:
        fail("output path contains invalid characters")
    if (
        raw.endswith("/")
        or raw.endswith(os.sep)
        or raw.endswith("/.")
        or raw.endswith(os.sep + ".")
        or raw.endswith("/..")
        or raw.endswith(os.sep + "..")
    ):
        fail("output path must name a file")
    abs_out = os.path.abspath(raw)
    base = os.path.basename(abs_out)
    if base in ("", ".", ".."):
        fail("invalid output path")
    parent = os.path.dirname(abs_out)
    current = os.sep
    for part in parent.split(os.sep):
        if not part:
            continue
        current = os.path.join(current, part)
        if os.path.islink(current):
            fail("output directory path contains a symbolic link: %s" % current)
        if not os.path.lexists(current):
            break
        if not os.path.isdir(current):
            fail("output directory component is not a directory: %s" % current)
    if os.path.islink(abs_out):
        fail("output path is a symbolic link")
    if os.path.lexists(abs_out):
        st = os.lstat(abs_out)
        if not stat.S_ISREG(st.st_mode):
            fail("output path exists and is not a regular file")
    return abs_out, parent, base


def open_regular_source(path, label):
    if not isinstance(path, str) or path == "":
        fail("%s path is empty" % label)
    if "\x00" in path or "\n" in path or "\r" in path:
        fail("%s path contains invalid characters" % label)
    try:
        lst = os.lstat(path)
    except OSError as exc:
        fail("cannot stat %s: %s" % (label, exc.strerror or exc))
    if stat.S_ISLNK(lst.st_mode):
        fail("%s is a symbolic link" % label)
    if not stat.S_ISREG(lst.st_mode):
        fail("%s is not a regular file" % label)
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        if getattr(exc, "errno", None) == getattr(os, "ELOOP", None):
            fail("%s is a symbolic link" % label)
        fail("cannot open %s: %s" % (label, exc.strerror or exc))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            fail("%s is not a regular file" % label)
        if st.st_size <= 0:
            fail("%s is empty" % label)
        return fd, st.st_size
    except Exception:
        os.close(fd)
        raise


def check_output_not_input(out_path, input_paths):
    if not os.path.lexists(out_path):
        return
    for path, label in input_paths:
        try:
            if os.path.samefile(out_path, path):
                fail("output path is the same file as %s" % label)
        except OSError:
            pass


def prepare_output(raw, input_paths):
    abs_out, parent, base = validate_output_path(raw)
    check_output_not_input(abs_out, input_paths)
    try:
        os.makedirs(parent, exist_ok=True)
    except OSError as exc:
        fail("cannot create output directory: %s" % (exc.strerror or exc))
    if not os.path.isdir(parent):
        fail("output directory is not a directory")
    real_parent = os.path.realpath(parent)
    out_path = os.path.join(real_parent, base)
    if os.path.islink(out_path):
        fail("output path is a symbolic link")
    existing_mode = None
    if os.path.lexists(out_path):
        st = os.lstat(out_path)
        if not stat.S_ISREG(st.st_mode):
            fail("output path exists and is not a regular file")
        existing_mode = stat.S_IMODE(st.st_mode) & 0o777
    check_output_not_input(out_path, input_paths)
    return out_path, real_parent, base, existing_mode


def default_file_mode():
    mask = os.umask(0)
    os.umask(mask)
    return 0o666 & ~mask


def geometry(esp_size, payload_size, esp_mib):
    if esp_size % SECTOR:
        fail("ESP image size is not sector aligned")
    if payload_size % SECTOR:
        fail("payload image size is not sector aligned")
    p1_first = 2048
    p1_last = p1_first + esp_mib * 2048 - 1
    if esp_size > (p1_last - p1_first + 1) * SECTOR:
        fail("ESP image larger than p1 partition")
    p2_first = p1_last + 1
    p2_last = p2_first + payload_size // SECTOR - 1
    first_usable = 34
    last_usable = p2_last
    total_sec = last_usable + 34
    if total_sec > MAX_TOTAL_SECTORS:
        fail("image too large for protective MBR (max %d sectors)" % MAX_TOTAL_SECTORS)
    return p1_first, p1_last, p2_first, p2_last, first_usable, last_usable, total_sec


def run(args):
    if args.esp_mib < 1:
        fail("--esp-mib must be a positive integer")
    if args.esp_mib > MAX_ESP_MIB:
        fail("--esp-mib is too large (max %d MiB)" % MAX_ESP_MIB)
    validate_part_name(args.esp_part_name, "ESP partition name")
    validate_part_name(args.payload_part_name, "payload partition name")
    validate_output_path(args.out)

    esp_fd = None
    payload_fd = None
    tmp_fd = None
    tmp_path = None
    try:
        esp_fd, esp_size = open_regular_source(args.esp, "ESP image")
        payload_fd, payload_size = open_regular_source(args.payload, "payload image")
        p1_first, p1_last, p2_first, p2_last, first_usable, last_usable, total_sec = geometry(
            esp_size, payload_size, args.esp_mib
        )
        total_bytes = total_sec * SECTOR

        entries = bytearray(128 * 128)
        entries[0:128] = entry(
            args.esp_part_name,
            ESP_TYPE,
            uuid.UUID(int=0x53590000000000000000000000000001).bytes_le,
            p1_first,
            p1_last,
        )
        entries[128:256] = entry(
            args.payload_part_name,
            LINUX_FS_TYPE,
            uuid.UUID(int=0x53590000000000000000000000000002).bytes_le,
            p2_first,
            p2_last,
        )
        entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

        mbr = bytearray(512)
        mbr[446:462] = bytes([0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF]) + struct.pack(
            "<II", 1, min(total_sec - 1, 0xFFFFFFFF)
        )
        mbr[510:512] = b"\x55\xaa"

        h1 = header(1, total_sec - 1, first_usable, last_usable, 2, entries_crc)
        h2 = header(total_sec - 1, 1, first_usable, last_usable, total_sec - 33, entries_crc)

        out_path, real_parent, _, existing_mode = prepare_output(
            args.out,
            [(args.esp, "ESP image"), (args.payload, "payload image")],
        )
        try:
            tmp_fd, tmp_path = tempfile.mkstemp(
                prefix=".mkusb-gpt-", suffix=".tmp", dir=real_parent
            )
        except OSError as exc:
            fail("cannot create temporary output: %s" % (exc.strerror or exc))
        mode = existing_mode if existing_mode is not None else default_file_mode()
        try:
            os.fchmod(tmp_fd, mode)
        except OSError as exc:
            fail("cannot set output mode: %s" % (exc.strerror or exc))
        try:
            os.ftruncate(tmp_fd, total_bytes)
        except OSError as exc:
            fail("cannot size output image: %s" % (exc.strerror or exc))
        write_all(tmp_fd, mbr)
        os.lseek(tmp_fd, 1 * SECTOR, os.SEEK_SET)
        write_all(tmp_fd, h1)
        os.lseek(tmp_fd, 2 * SECTOR, os.SEEK_SET)
        write_all(tmp_fd, entries)
        os.lseek(tmp_fd, (total_sec - 33) * SECTOR, os.SEEK_SET)
        write_all(tmp_fd, entries)
        os.lseek(tmp_fd, (total_sec - 1) * SECTOR, os.SEEK_SET)
        write_all(tmp_fd, h2)
        copy_exact_fd(tmp_fd, esp_fd, p1_first * SECTOR, esp_size, "ESP")
        copy_exact_fd(tmp_fd, payload_fd, p2_first * SECTOR, payload_size, "payload")
        st = os.fstat(tmp_fd)
        if st.st_size != total_bytes:
            fail("output image size mismatch")
        try:
            os.fsync(tmp_fd)
        except OSError as exc:
            fail("cannot sync output image: %s" % (exc.strerror or exc))
        os.close(tmp_fd)
        tmp_fd = None
        try:
            os.replace(tmp_path, out_path)
        except OSError as exc:
            fail("cannot replace output image: %s" % (exc.strerror or exc))
        tmp_path = None
        print("mkusb: out=%s bytes=%d sectors=%d" % (out_path, total_bytes, total_sec))
        print("mkusb: p1-esp first=%d last=%d (%d MiB)" % (p1_first, p1_last, args.esp_mib))
        print(
            "mkusb: p2-payload first=%d last=%d (%d MiB)"
            % (p2_first, p2_last, payload_size // (1024 * 1024))
        )
    finally:
        if tmp_fd is not None:
            try:
                os.close(tmp_fd)
            except OSError:
                pass
        if tmp_path is not None:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        if esp_fd is not None:
            try:
                os.close(esp_fd)
            except OSError:
                pass
        if payload_fd is not None:
            try:
                os.close(payload_fd)
            except OSError:
                pass


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--esp", required=True)
    ap.add_argument("--payload", required=True)
    ap.add_argument("--esp-mib", type=int, default=512)
    ap.add_argument("--esp-part-name", default="EFI")
    ap.add_argument("--payload-part-name", default="SHUYUAN_PAYLOAD")
    args = ap.parse_args(argv)
    try:
        run(args)
    except MkusbError as exc:
        print("mkusb: error: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("mkusb: error: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())