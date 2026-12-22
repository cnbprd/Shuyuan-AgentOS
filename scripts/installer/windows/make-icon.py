# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""Generate shuyuan-usb-maker.ico from the Shuyuan primary-logo hero-dark asset.

Source of truth: assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png
(dark background + #F5F7F2 A3 negative-space square ring, single colour mark).

The .ico embeds 16/24/32/48/64/128/256 px frames for Explorer, taskbar and
window title-bar rendering. Requires Pillow (pip install pillow).

Hardening notes:
- Reject arguments other than none / -h / --help.
- Reject symlink/junction components on the logo source path and the output
  path; read the source through a single file descriptor and verify its
  identity before/after decoding (path replacement is rejected).
- Never write the .ico in place: encode into a same-directory temp file,
  reopen it to verify all requested ICO frames, then os.replace() atomically.
  Existing output mode is preserved; failed runs leave the old output intact.
"""
from __future__ import annotations

import os
import stat
import sys
import tempfile
from pathlib import Path

from PIL import Image

SIZES = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
SIZE_SET = set(SIZES)

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
SOURCE = REPO_ROOT / "assets" / "brand" / "logo" / "shuyuan-logo-primary-hero-dark-1024.png"
OUTPUT = HERE / "shuyuan-usb-maker.ico"

USAGE = "usage: make-icon.py [-h|--help]"


class IconError(Exception):
    pass


def _is_link_like(st: os.stat_result) -> bool:
    if stat.S_ISLNK(st.st_mode):
        return True
    attrs = getattr(st, "st_file_attributes", 0)
    flag = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0)
    return bool(flag and (attrs & flag))


def _has_link_component(path: Path, stop: Path) -> bool:
    """Return True if any existing component from path up to stop is a link."""
    cur = path
    while True:
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            pass
        except OSError:
            return True
        else:
            if _is_link_like(st):
                return True
        if cur == stop:
            return False
        parent = cur.parent
        if parent == cur:
            return False
        try:
            cur.relative_to(stop)
        except ValueError:
            return False
        cur = parent


def _identity(st: os.stat_result):
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)


def _check_source_path() -> os.stat_result:
    if _has_link_component(SOURCE, REPO_ROOT):
        raise IconError("logo source path contains a symlink/junction: %s" % SOURCE)
    try:
        st = os.lstat(SOURCE)
    except FileNotFoundError:
        raise IconError("missing logo source: %s" % SOURCE)
    except OSError as exc:
        raise IconError("cannot stat logo source %s: %s" % (SOURCE, exc))
    if not stat.S_ISREG(st.st_mode):
        raise IconError("logo source is not a regular file: %s" % SOURCE)
    if st.st_size <= 0:
        raise IconError("logo source is empty: %s" % SOURCE)
    return st


def _check_output_path() -> os.stat_result | None:
    parent = OUTPUT.parent
    if _has_link_component(parent, REPO_ROOT):
        raise IconError("output directory contains a symlink/junction: %s" % parent)
    try:
        st = os.lstat(OUTPUT)
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise IconError("cannot stat output path %s: %s" % (OUTPUT, exc))
    if _is_link_like(st) or not stat.S_ISREG(st.st_mode):
        raise IconError("output path is not a regular non-symlink file: %s" % OUTPUT)
    try:
        if os.path.samefile(SOURCE, OUTPUT):
            raise IconError("output path is the same file as logo source: %s" % OUTPUT)
    except FileNotFoundError:
        pass
    except OSError as exc:
        raise IconError("cannot compare logo source and output path: %s" % exc)
    return st


def _load_source() -> Image.Image:
    st0 = _check_source_path()
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(str(SOURCE), flags)
    except OSError as exc:
        raise IconError("cannot open logo source %s: %s" % (SOURCE, exc))
    try:
        opened = os.fstat(fd)
        if not stat.S_ISREG(opened.st_mode):
            raise IconError("logo source is not a regular file: %s" % SOURCE)
        if _identity(opened) != _identity(st0):
            raise IconError("logo source changed before opening: %s" % SOURCE)
        with os.fdopen(fd, "rb", closefd=False) as fh:
            with Image.open(fh) as im:
                if im.size != (1024, 1024):
                    raise IconError("expected 1024x1024 source, got %s" % (im.size,))
                image = im.convert("RGBA")
        after = os.fstat(fd)
    finally:
        os.close(fd)
    if _identity(after) != _identity(opened):
        raise IconError("logo source changed while reading: %s" % SOURCE)
    try:
        now = os.lstat(SOURCE)
    except OSError as exc:
        raise IconError("logo source disappeared while reading: %s" % exc)
    if _identity(now) != _identity(after):
        raise IconError("logo source path was replaced while reading: %s" % SOURCE)
    return image


def _default_mode() -> int:
    old = os.umask(0)
    os.umask(old)
    return 0o666 & ~old


def _frames_text(sizes) -> str:
    return ", ".join("%dx%d" % (w, h) for w, h in sorted(sizes))


def generate() -> None:
    out_before = _check_output_path()
    image = _load_source()

    fd, tmp_name = tempfile.mkstemp(
        prefix=".shuyuan-usb-maker.", suffix=".ico.tmp", dir=str(OUTPUT.parent)
    )
    tmp = Path(tmp_name)
    try:
        try:
            with os.fdopen(fd, "wb") as fh:
                image.save(fh, format="ICO", sizes=SIZES)
                fh.flush()
                os.fsync(fh.fileno())
        except Exception:
            try:
                os.close(fd)
            except OSError:
                pass
            raise
        if os.name != "nt":
            mode = stat.S_IMODE(out_before.st_mode) if out_before is not None else _default_mode()
            os.chmod(tmp, mode)
        with Image.open(tmp) as ico:
            fmt = getattr(ico, "format", "")
            embedded = set(ico.info.get("sizes", set()))
        if fmt != "ICO":
            raise IconError("generated file is not an ICO: %s" % tmp)
        missing = [s for s in SIZES if s not in embedded]
        if missing:
            raise IconError(
                "generated ICO is missing frames: %s"
                % ", ".join("%dx%d" % (w, h) for w, h in missing)
            )
        out_now = _check_output_path()
        if (out_before is None) != (out_now is None) or (
            out_before is not None
            and out_now is not None
            and _identity(out_before) != _identity(out_now)
        ):
            raise IconError("output path changed during build: %s" % OUTPUT)
        os.replace(str(tmp), str(OUTPUT))
        tmp = None
    finally:
        if tmp is not None:
            try:
                tmp.unlink()
            except OSError:
                pass

    print(f"[ok] {OUTPUT} ({OUTPUT.stat().st_size} bytes)")
    print("frames: " + _frames_text(embedded))


def main(argv=None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if args:
        if len(args) == 1 and args[0] in ("-h", "--help"):
            print(USAGE)
            return 0
        print("ERROR: unexpected argument(s): %s" % " ".join(args), file=sys.stderr)
        print(USAGE, file=sys.stderr)
        return 2
    try:
        generate()
    except Exception as exc:
        msg = str(exc) or exc.__class__.__name__
        print("ERROR: %s" % msg, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())