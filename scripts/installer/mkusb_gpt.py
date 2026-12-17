#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Create the Shuyuan OS installation USB raw image (GPT: p1 ESP + p2 ext4 payload).

This only writes a regular file (the USB image); it never opens a host block device.
"""
import argparse
import os
import struct
import uuid
import zlib

SECTOR = 512
ESP_TYPE = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
LINUX_FS_TYPE = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
DISK_GUID = uuid.UUID("53485559-5541-4E4F-5344-49534B303031").bytes_le


def entry(name, type_guid, unique_guid, first, last):
    e = bytearray(128)
    e[0:16] = type_guid
    e[16:32] = unique_guid
    struct.pack_into("<QQQ", e, 32, first, last, 0)
    for i, ch in enumerate(name):
        struct.pack_into("<H", e, 56 + i * 2, ord(ch))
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


def copy_into(dst, src_path, offset):
    with open(src_path, "rb") as src:
        dst.seek(offset)
        while True:
            chunk = src.read(8 * 1024 * 1024)
            if not chunk:
                break
            dst.write(chunk)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--esp", required=True)
    ap.add_argument("--payload", required=True)
    ap.add_argument("--esp-mib", type=int, default=512)
    ap.add_argument("--esp-part-name", default="EFI")
    ap.add_argument("--payload-part-name", default="SHUYUAN_PAYLOAD")
    args = ap.parse_args()

    esp_size = os.path.getsize(args.esp)
    payload_size = os.path.getsize(args.payload)
    if payload_size % SECTOR:
        raise SystemExit("payload image size is not sector aligned")
    p1_first = 2048
    p1_last = p1_first + args.esp_mib * 2048 - 1
    if esp_size > (p1_last - p1_first + 1) * SECTOR:
        raise SystemExit("ESP image larger than p1 partition")
    p2_first = p1_last + 1
    p2_last = p2_first + payload_size // SECTOR - 1
    first_usable = 34
    last_usable = p2_last
    total_sec = last_usable + 34
    total_bytes = total_sec * SECTOR

    entries = bytearray(128 * 128)
    entries[0:128] = entry(args.esp_part_name, ESP_TYPE, uuid.UUID(int=0x53590000000000000000000000000001).bytes_le, p1_first, p1_last)
    entries[128:256] = entry(args.payload_part_name, LINUX_FS_TYPE, uuid.UUID(int=0x53590000000000000000000000000002).bytes_le, p2_first, p2_last)
    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    mbr = bytearray(512)
    mbr[446:462] = bytes([0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF]) + struct.pack("<II", 1, min(total_sec - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xaa"

    h1 = header(1, total_sec - 1, first_usable, last_usable, 2, entries_crc)
    h2 = header(total_sec - 1, 1, first_usable, last_usable, total_sec - 33, entries_crc)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "wb") as f:
        f.truncate(total_bytes)
        f.seek(0)
        f.write(mbr)
        f.seek(1 * SECTOR)
        f.write(h1)
        f.seek(2 * SECTOR)
        f.write(entries)
        f.seek((total_sec - 33) * SECTOR)
        f.write(entries)
        f.seek((total_sec - 1) * SECTOR)
        f.write(h2)
        copy_into(f, args.esp, p1_first * SECTOR)
        copy_into(f, args.payload, p2_first * SECTOR)
        f.flush()
        os.fsync(f.fileno())

    print("mkusb: out=%s bytes=%d sectors=%d" % (args.out, total_bytes, total_sec))
    print("mkusb: p1-esp first=%d last=%d (%d MiB)" % (p1_first, p1_last, args.esp_mib))
    print("mkusb: p2-payload first=%d last=%d (%d MiB)" % (p2_first, p2_last, payload_size // (1024 * 1024)))


if __name__ == "__main__":
    main()