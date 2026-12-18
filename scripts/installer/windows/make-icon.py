# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Generate shuyuan-usb-maker.ico from the Shuyuan primary-logo hero-dark asset.

Source of truth: assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png
(dark background + #F5F7F2 A3 negative-space square ring, single colour mark).

The .ico embeds 16/24/32/48/64/128/256 px frames for Explorer, taskbar and
window title-bar rendering. Requires Pillow (pip install pillow).
"""
from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image

SIZES = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
SOURCE = REPO_ROOT / "assets" / "brand" / "logo" / "shuyuan-logo-primary-hero-dark-1024.png"
OUTPUT = HERE / "shuyuan-usb-maker.ico"


def main() -> int:
    if not SOURCE.is_file():
        print(f"ERROR: missing logo source: {SOURCE}", file=sys.stderr)
        return 1
    image = Image.open(SOURCE).convert("RGBA")
    if image.size != (1024, 1024):
        print(f"ERROR: expected 1024x1024 source, got {image.size}", file=sys.stderr)
        return 1
    image.save(OUTPUT, format="ICO", sizes=SIZES)
    with Image.open(OUTPUT) as ico:
        embedded = sorted(ico.info.get("sizes", set()))
    print(f"[ok] {OUTPUT} ({OUTPUT.stat().st_size} bytes)")
    print("frames: " + ", ".join(f"{w}x{h}" for w, h in embedded))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())