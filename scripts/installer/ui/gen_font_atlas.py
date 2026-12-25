#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Generate the embedded CJK/ASCII glyph atlas for the Yingshi UI.

The generated header contains crisp 8-bit coverage bitmaps at two sizes
(body + title), so the freestanding framebuffer renderer needs no font
engine, no libc and no runtime file lookups.

Usage:
  gen_font_atlas.py --source ui/sy-yingshi-ui.c --source init.sh \
      --out ui/sy-yingshi-font.h
  gen_font_atlas.py --check --source ui/sy-yingshi-ui.c --source init.sh \
      --out ui/sy-yingshi-font.h
Set SY_FONT_PATH to a TTF/OTF/TTC font (default: Microsoft YaHei if present,
then SimHei, then DejaVu Sans for ASCII-only smoke builds).

--check 只审计不重写（不需要 Pillow）：按当前源码重新收集所需字符，逐码点核对
--out 指向的已提交 sy-yingshi-font.h；缺任何一个字形就列出来并以退出码 1 失败。
D1086 在 init.sh 里加了 4Kn 拒绝文案却没重跑本脚本，D1092 用 E-DISK-4KN 失败页
实测到 17 个字缺字形渲染成 “?”——build-yingshi-initramfs.sh 现在先跑 --check。
"""
import argparse
import os
import re
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:  # --check 模式不需要 Pillow；只有真正渲染图集时才要求
    Image = ImageDraw = ImageFont = None

SIZES = (("small", 30, 46), ("large", 54, 82))
PAD = 4
DEFAULT_EXTRA = "，。：；、！？（）【】《》“”‘’…—·「」『』／　"
FONT_CANDIDATES = (
    os.environ.get("SY_FONT_PATH", ""),
    "/mnt/c/Windows/Fonts/msyh.ttc",
    "/mnt/c/Windows/Fonts/simhei.ttf",
    "/mnt/c/Windows/Fonts/simsun.ttc",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
)


def find_font():
    for path in FONT_CANDIDATES:
        if path and os.path.isfile(path):
            return path
    raise SystemExit("ERROR: no usable font found (set SY_FONT_PATH)")


def collect_c_strings(text):
    out = []
    i = 0
    n = len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j + 1
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if text[i] == '"':
            j = i + 1
            buf = []
            while j < n:
                c = text[j]
                if c == "\\" and j + 1 < n:
                    esc = text[j + 1]
                    buf.append({"n": "\n", "t": "\t", "r": "\r"}.get(esc, esc))
                    j += 2
                    continue
                if c == '"':
                    break
                buf.append(c)
                j += 1
            out.append("".join(buf))
            i = j + 1
            continue
        if text[i] == "'":
            j = i + 1
            while j < n and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            i = j + 1
            continue
        i += 1
    return out


def collect_shell_text(text):
    out = []
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        # Drop inline comments that start after whitespace; UI text has no '#'.
        cut = re.search(r"\s#", line)
        if cut:
            line = line[:cut.start()]
        out.append(line)
    return out


def collect_chars(paths, charset_files):
    chars = set(chr(c) for c in range(0x20, 0x7F))
    chars.update(DEFAULT_EXTRA)
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read()
        if path.endswith((".c", ".h")):
            chunks = collect_c_strings(text)
        else:
            chunks = collect_shell_text(text)
        for chunk in chunks:
            for ch in chunk:
                if ord(ch) >= 0x20 and ch != "\x7f":
                    chars.add(ch)
    for path in charset_files:
        with open(path, encoding="utf-8") as f:
            for ch in f.read():
                if ord(ch) >= 0x20 and ch != "\x7f":
                    chars.add(ch)
    # Fallback glyphs and digits/units used in dynamic disk labels.
    for ch in "0123456789.GBMiB?□？":
        chars.add(ch)
    chars.discard("\n")
    chars.discard("\r")
    return chars


def render_size(font_path, chars, px, line_h):
    font = ImageFont.truetype(font_path, px, index=0)
    entries = []
    bitmap = bytearray()
    for cp in sorted(ord(c) for c in chars):
        ch = chr(cp)
        adv = max(0, int(round(font.getlength(ch))))
        if ch == " ":
            entries.append((cp, 0, 0, 0, 0, 0, adv))
            continue
        canvas = Image.new("L", (px * 2 + PAD * 2, line_h), 0)
        draw = ImageDraw.Draw(canvas)
        draw.text((PAD, PAD), ch, font=font, fill=255)
        bbox = canvas.getbbox()
        if not bbox:
            entries.append((cp, 0, 0, 0, 0, 0, adv))
            continue
        x0, y0, x1, y1 = bbox
        crop = canvas.crop(bbox)
        w, h = crop.size
        off = len(bitmap)
        bitmap.extend(crop.tobytes())
        entries.append((cp, off, w, h, x0 - PAD, y0 - PAD, adv))
    return entries, bytes(bitmap)


def emit_size(name, entries, bitmap, out):
    out.append("static const sy_glyph_t sy_%s_glyphs[%d] = {" % (name, len(entries)))
    for cp, off, w, h, xoff, yoff, adv in entries:
        out.append("  {0x%XU,%dU,%dU,%dU,%d,%d,%dU}," % (cp, off, w, h, xoff, yoff, adv))
    out.append("};")
    out.append("static const unsigned char sy_%s_bitmap[%d] = {" % (name, max(1, len(bitmap))))
    if bitmap:
        for i in range(0, len(bitmap), 24):
            out.append("  " + ",".join("%d" % b for b in bitmap[i:i + 24]) + ",")
    else:
        out.append("  0")
    out.append("};")
    out.append("#define SY_%s_GLYPH_COUNT %dU" % (name.upper(), len(entries)))


def audit_header(path, chars):
    """Return (missing_chars, header_codepoint_count) for an existing atlas header."""
    if not os.path.isfile(path):
        return sorted(c for c in chars if c not in " \t"), 0
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    cps = set(int(m, 16) for m in re.findall(r"\{0x([0-9A-F]+)U,", text))
    missing = sorted(c for c in chars if ord(c) not in cps and c not in " \t")
    return missing, len(cps)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", action="append", default=[])
    ap.add_argument("--charset", action="append", default=[])
    ap.add_argument("--out", required=True)
    ap.add_argument("--check", action="store_true",
                    help="audit --out against the chars required by --source/--charset; never rewrites")
    args = ap.parse_args(argv)
    for path in args.source + args.charset:
        if not os.path.isfile(path):
            raise SystemExit("ERROR: missing source file: %s" % path)
    if args.check:
        chars = collect_chars(args.source, args.charset)
        missing, n = audit_header(args.out, chars)
        if missing:
            sys.stderr.write("ERROR: font atlas stale: %s lacks %d glyph(s): %s\n" %
                             (args.out, len(missing), "".join(missing)))
            return 1
        print("FONT_ATLAS_CHECK_OK header=%s glyphs=%d required=%d" %
              (os.path.basename(args.out), n, len(chars)))
        return 0
    if ImageFont is None:
        sys.stderr.write("ERROR: Pillow is required to generate the font atlas\n")
        return 2
    font_path = find_font()
    chars = collect_chars(args.source, args.charset)
    out = []
    out.append("/* Generated by gen_font_atlas.py — do not edit by hand. */")
    out.append("/* Source font: %s (bitmap subset only; no font data embedded). */" % os.path.basename(font_path))
    out.append("#ifndef SY_YINGSHI_FONT_H")
    out.append("#define SY_YINGSHI_FONT_H")
    out.append("typedef struct sy_glyph { unsigned int cp; unsigned int off; unsigned short w, h; short xoff, yoff; unsigned short adv; } sy_glyph_t;")
    stats = []
    for name, px, line_h in SIZES:
        entries, bitmap = render_size(font_path, chars, px, line_h)
        emit_size(name, entries, bitmap, out)
        stats.append("%s: glyphs=%d bitmap=%d line_h=%d px=%d" % (name, len(entries), len(bitmap), line_h, px))
    out.append("#endif")
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    tmp = args.out + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    os.replace(tmp, args.out)
    missing, _n = audit_header(args.out, chars)
    if missing:
        sys.stderr.write("ERROR: generated atlas still lacks %d glyph(s): %s\n" %
                         (len(missing), "".join(missing)))
        return 1
    print("FONT_ATLAS_OK font=%s chars=%d %s size=%d" %
          (font_path, len(chars), "; ".join(stats), os.path.getsize(args.out)))
    return 0


if __name__ == "__main__":
    sys.exit(main())