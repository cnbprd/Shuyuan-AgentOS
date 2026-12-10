#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Build a real OpenHarmony bootpic.zip from one or more PNG frames.

Current /root/oh bootanimation reads:
  /system/etc/graphic/bootpic.zip
  -> config.json  {"FrameRate": 30|60}
  -> image entries, sorted by file name

This script intentionally keeps the zip stored (no compression) and uses
root-level file names, matching the reader's simple lookup.

Usage:
  python3 make_bootpic.py --frame frame.png --out bootpic.zip
  python3 make_bootpic.py --frame frame.png --out bootpic.zip --count 3 --fps 30
"""

import argparse
import json
import struct
import sys
import zipfile
from pathlib import Path


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"not a PNG: {path}")
    width, height = struct.unpack(">II", data[16:24])
    return width, height


def build(frame: Path, out: Path, count: int, fps: int) -> None:
    if count < 2:
        raise ValueError("count must be >= 2: BootPicturePlayer stops at imgVecSize_-1 and may never draw a single frame")
    if fps not in (30, 60):
        raise ValueError("fps must be 30 or 60: CheckFrameRateValid() accepts only {60, 30}")

    width, height = png_size(frame)
    frame_bytes = frame.read_bytes()

    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("config.json", json.dumps({"FrameRate": fps}, ensure_ascii=False).encode("utf-8"))
        for index in range(1, count + 1):
            zf.writestr(f"frame_{index:04d}.png", frame_bytes)

    print(f"wrote {out}")
    print(f"  frame: {frame} ({width}x{height}, {len(frame_bytes)} bytes)")
    print(f"  count: {count}, fps: {fps}, zip: {out.stat().st_size} bytes")
    if width != height:
        print("  WARNING: BootPicturePlayer draws into a square (short side); "
              "this non-square frame will be stretched. Use a square safe frame "
              "or patch InitPicCoordinates()/OnDraw() before visual acceptance.")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--frame", type=Path, default=Path("shuyuan-holo-sphere-1280x720.png"))
    parser.add_argument("--out", type=Path, default=Path("shuyuan-bootpic-test.zip"))
    parser.add_argument("--count", type=int, default=2)
    parser.add_argument("--fps", type=int, default=30)
    args = parser.parse_args()
    try:
        build(args.frame, args.out, args.count, args.fps)
    except Exception as exc:  # noqa: BLE001 - CLI should print a clean error
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
