#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""打包 macOS 版 ShuyuanUsbMaker.app 为 zip（可在 Windows/Linux/macOS 上运行）。

- 从 assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png 生成 .icns；
- 同步 common/shuyuan-verify-image.pl 到 app Resources；
- 生成 downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.0.zip（并在 zip 中保留可执行位），
  同时写入 .sha256 与 release/installer/macos/ 副本。
"""
from __future__ import annotations

import hashlib
import os
import stat
import sys
import tempfile
import zipfile
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
APP_SRC = HERE / "ShuyuanUsbMaker.app"
COMMON_PL = REPO_ROOT / "scripts" / "installer" / "common" / "shuyuan-verify-image.pl"
LOGO = REPO_ROOT / "assets" / "brand" / "logo" / "shuyuan-logo-primary-hero-dark-1024.png"
VERSION = "2.3.0"
OUT_DIR = REPO_ROOT / "downloads" / "usb-maker"
RELEASE_DIR = REPO_ROOT / "release" / "installer" / "macos"

README_TXT = """枢元 OS 安装 U 盘制作工具 — macOS 版 v2.3.0（铸简台）

首次打开（未签名/未公证，Gatekeeper 可能拦截）：
  方法 A：在访达中右键点击 ShuyuanUsbMaker.app → 打开 → 在弹窗中再点“打开”。
  方法 B：在终端执行：
      xattr -dr com.apple.quarantine /Applications/ShuyuanUsbMaker.app
    （若 app 还在“下载”目录，请把路径换成实际路径）

使用（四步白话向导）：
  1. 双击 ShuyuanUsbMaker.app，进入「枢元启动盘制作 · 铸简台」；
  2. 选择 U 盘（只列出外接的整盘 U 盘；只有一个可用盘时默认已选中）；
  3. 选择安装镜像（默认自动找到 release/installer/shuyuan-install-usb.img，约 2.75 GiB，并自动校验）；
  4. 在朱砂确认页点“准 · 开始制作”（默认按钮是“止 · 取消”），在系统授权框输入 macOS 管理员密码；
  5. 等待写入与读回校验完成，看到“第四步 · 制作完成（封验）”后安全拔出 U 盘。

失败兜底（v2.3.0）：
  失败页可选「重试 / 换一个 U 盘 / 保存诊断 / 安全退出」（默认选中“安全退出”）。
  选「保存诊断」会把版本、诊断码、白话原因、原始原因、所选 U 盘身份、镜像路径/SHA-256 与最近日志
  写到本机：~/Library/Application Support/ShuyuanUsbMaker/diag/zhuojian-<时间>.txt（权限 600），
  弹窗只显示保存路径；只写本地、不自动上传，可手动发给客服或开发者。

要求：macOS 11 Big Sur 或更高版本；U 盘 ≥ 4 GiB（建议 16 GB 及以上）。
写入会彻底清空整盘 U 盘，请先备份数据！

日志：~/Library/Logs/ShuyuanUsbMaker/usb-maker.log
"""


class BuildError(Exception):
    pass


def fail(message: str) -> None:
    raise BuildError(message)


def default_file_mode() -> int:
    mask = os.umask(0)
    os.umask(mask)
    return 0o666 & ~mask


def existing_mode(path: Path) -> int | None:
    if not os.path.lexists(str(path)):
        return None
    st = os.lstat(str(path))
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        fail("output path is not a regular file: %s" % path)
    return stat.S_IMODE(st.st_mode) & 0o777


def validate_dir_path(path: Path, label: str) -> None:
    """Reject any existing symlink/non-directory component from REPO_ROOT down."""
    try:
        rel = path.relative_to(REPO_ROOT)
    except ValueError:
        fail("%s escapes repository root: %s" % (label, path))
    current = REPO_ROOT
    for part in rel.parts:
        current = current / part
        if not os.path.lexists(str(current)):
            break
        st = os.lstat(str(current))
        if stat.S_ISLNK(st.st_mode):
            fail("%s path contains a symbolic link: %s" % (label, current))
        if not stat.S_ISDIR(st.st_mode):
            fail("%s path component is not a directory: %s" % (label, current))


def ensure_dir(path: Path, label: str) -> None:
    validate_dir_path(path, label)
    try:
        path.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        fail("cannot create %s %s: %s" % (label, path, exc.strerror or exc))
    st = os.lstat(str(path))
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        fail("%s is not a real directory: %s" % (label, path))


def validate_input_file(path: Path, label: str) -> int:
    try:
        st = os.lstat(str(path))
    except FileNotFoundError:
        fail("missing %s: %s" % (label, path))
    except OSError as exc:
        fail("cannot stat %s %s: %s" % (label, path, exc.strerror or exc))
    if stat.S_ISLNK(st.st_mode):
        fail("%s is a symbolic link: %s" % (label, path))
    if not stat.S_ISREG(st.st_mode):
        fail("%s is not a regular file: %s" % (label, path))
    if st.st_size <= 0:
        fail("%s is empty: %s" % (label, path))
    return st.st_size


def validate_app_tree(app_dir: Path) -> list[Path]:
    files: list[Path] = []
    for root, dirs, names in os.walk(str(app_dir), topdown=True, followlinks=False):
        for name in dirs:
            p = Path(root) / name
            st = os.lstat(str(p))
            if stat.S_ISLNK(st.st_mode):
                fail("app bundle contains a symbolic link: %s" % p)
            if not stat.S_ISDIR(st.st_mode):
                fail("app bundle contains a non-directory entry: %s" % p)
        for name in names:
            p = Path(root) / name
            st = os.lstat(str(p))
            if stat.S_ISLNK(st.st_mode):
                fail("app bundle contains a symbolic link: %s" % p)
            if not stat.S_ISREG(st.st_mode):
                fail("app bundle contains a special file: %s" % p)
            if st.st_size <= 0:
                fail("app bundle contains an empty file: %s" % p)
            files.append(p)
    return files


def validate_target_file(path: Path, label: str, protected: list[tuple[Path, str]]) -> None:
    if not os.path.lexists(str(path)):
        return
    st = os.lstat(str(path))
    if stat.S_ISLNK(st.st_mode):
        fail("%s is a symbolic link: %s" % (label, path))
    if not stat.S_ISREG(st.st_mode):
        fail("%s exists and is not a regular file: %s" % (label, path))
    for other, other_label in protected:
        if other == path:
            continue
        try:
            if os.path.samefile(str(path), str(other)):
                fail("%s is the same file as %s: %s" % (label, other_label, path))
        except OSError:
            pass


def read_regular_file(path: Path, label: str) -> bytes:
    # Windows 上 os.open 默认文本模式会把 0x1A 当 EOF、把 CRLF 折叠，必须显式 O_BINARY。
    flags = (os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
             | getattr(os, "O_BINARY", 0))
    try:
        fd = os.open(str(path), flags)
    except OSError as exc:
        fail("cannot open %s %s: %s" % (label, path, exc.strerror or exc))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            fail("%s is not a regular file: %s" % (label, path))
        if st.st_size <= 0:
            fail("%s is empty: %s" % (label, path))
        chunks = []
        total = 0
        while True:
            data = os.read(fd, 65536)
            if not data:
                break
            chunks.append(data)
            total += len(data)
        if total <= 0:
            fail("%s is empty: %s" % (label, path))
        return b"".join(chunks)
    finally:
        os.close(fd)


def fsync_file(path: Path) -> None:
    try:
        fd = os.open(str(path), os.O_RDWR)
    except OSError:
        fd = os.open(str(path), os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def set_temp_mode(path: Path, mode: int) -> None:
    try:
        os.chmod(str(path), mode)
    except OSError as exc:
        fail("cannot set mode on temporary file: %s" % (exc.strerror or exc))


def make_temp_file(directory: Path, prefix: str, suffix: str) -> Path:
    try:
        fd, name = tempfile.mkstemp(prefix=prefix, suffix=suffix, dir=str(directory))
    except OSError as exc:
        fail("cannot create temporary file in %s: %s" % (directory, exc.strerror or exc))
    os.close(fd)
    return Path(name)


def write_temp_bytes(directory: Path, prefix: str, suffix: str, data: bytes, mode: int) -> Path:
    tmp = make_temp_file(directory, prefix, suffix)
    try:
        with open(str(tmp), "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        set_temp_mode(tmp, mode)
        return tmp
    except Exception:
        try:
            os.unlink(str(tmp))
        except OSError:
            pass
        raise


def write_temp_copy(source: Path, directory: Path, prefix: str, suffix: str, mode: int) -> Path:
    tmp = make_temp_file(directory, prefix, suffix)
    try:
        with open(str(source), "rb") as src, open(str(tmp), "wb") as dst:
            while True:
                data = src.read(1024 * 1024)
                if not data:
                    break
                dst.write(data)
            dst.flush()
            os.fsync(dst.fileno())
        if os.path.getsize(str(source)) != os.path.getsize(str(tmp)):
            fail("copied file size mismatch: %s" % tmp)
        set_temp_mode(tmp, mode)
        return tmp
    except Exception:
        try:
            os.unlink(str(tmp))
        except OSError:
            pass
        raise


def execute() -> int:
    # ---- 0) read-only preflight: never touch app/outputs before every check passes ----
    validate_input_file(LOGO, "logo")
    try:
        app_st = os.lstat(str(APP_SRC))
    except FileNotFoundError:
        fail("missing app bundle: %s" % APP_SRC)
    except OSError as exc:
        fail("cannot stat app bundle %s: %s" % (APP_SRC, exc.strerror or exc))
    if stat.S_ISLNK(app_st.st_mode):
        fail("app bundle is a symbolic link: %s" % APP_SRC)
    if not stat.S_ISDIR(app_st.st_mode):
        fail("app bundle is not a directory: %s" % APP_SRC)
    validate_input_file(COMMON_PL, "verifier source")

    app_files = validate_app_tree(APP_SRC)
    protected_inputs: list[tuple[Path, str]] = [(LOGO, "logo"), (COMMON_PL, "verifier source")]
    protected_inputs.extend((p, "app bundle file") for p in app_files)

    icns = APP_SRC / "Contents" / "Resources" / "shuyuan-usb-maker.icns"
    dst_pl = APP_SRC / "Contents" / "Resources" / "shuyuan-verify-image.pl"
    validate_dir_path(icns.parent, "app Resources directory")
    validate_target_file(icns, "icon output", protected_inputs)
    validate_target_file(dst_pl, "verifier output", protected_inputs)
    try:
        if os.path.lexists(str(icns)) and os.path.lexists(str(dst_pl)) and os.path.samefile(str(icns), str(dst_pl)):
            fail("icon output and verifier output are the same file: %s" % icns)
    except OSError:
        pass

    zip_name = "shuyuan-usb-maker-macos-v%s.zip" % VERSION
    zip_path = OUT_DIR / zip_name
    sha_out = OUT_DIR / (zip_name + ".sha256")
    release_zip = RELEASE_DIR / zip_name
    release_sha = RELEASE_DIR / (zip_name + ".sha256")
    validate_dir_path(OUT_DIR, "downloads output directory")
    validate_dir_path(RELEASE_DIR, "release output directory")
    outputs = [
        (zip_path, "zip output"),
        (sha_out, "sha256 output"),
        (release_zip, "release zip output"),
        (release_sha, "release sha256 output"),
    ]
    if len({p for p, _ in outputs}) != len(outputs):
        fail("output paths collide: %s" % ", ".join(str(p) for p, _ in outputs))
    checked_outputs: list[tuple[Path, str]] = list(protected_inputs)
    for p, label in outputs:
        validate_target_file(p, label, checked_outputs)
        checked_outputs.append((p, label))

    # 2) prepare image and write icon/verifier/outputs via same-dir temps + atomic replace
    icns_mode = existing_mode(icns) if os.path.lexists(str(icns)) else None
    if icns_mode is None:
        icns_mode = default_file_mode()
    dst_pl_mode = existing_mode(dst_pl) if os.path.lexists(str(dst_pl)) else None
    if dst_pl_mode is None:
        dst_pl_mode = default_file_mode()
    zip_mode = existing_mode(zip_path) if os.path.lexists(str(zip_path)) else None
    if zip_mode is None:
        zip_mode = default_file_mode()
    release_zip_mode = existing_mode(release_zip) if os.path.lexists(str(release_zip)) else None
    if release_zip_mode is None:
        release_zip_mode = zip_mode
    sha_out_mode = existing_mode(sha_out) if os.path.lexists(str(sha_out)) else None
    if sha_out_mode is None:
        sha_out_mode = default_file_mode()
    release_sha_mode = existing_mode(release_sha) if os.path.lexists(str(release_sha)) else None
    if release_sha_mode is None:
        release_sha_mode = default_file_mode()

    try:
        im = Image.open(LOGO).convert("RGBA")
    except Exception as exc:
        fail("cannot read logo image: %s" % exc)

    ensure_dir(icns.parent, "app Resources directory")

    # 1) icon: save to a same-directory temp file, then atomically replace
    tmp_icon = make_temp_file(icns.parent, ".shuyuan-icns-", ".tmp")
    try:
        try:
            im.save(str(tmp_icon), format="ICNS")
        except Exception as exc:
            fail("cannot generate ICNS: %s" % exc)
        st = os.lstat(str(tmp_icon))
        if not stat.S_ISREG(st.st_mode) or st.st_size <= 0:
            fail("generated ICNS is empty: %s" % tmp_icon)
        fsync_file(tmp_icon)
        set_temp_mode(tmp_icon, icns_mode)
        os.replace(str(tmp_icon), str(icns))
        tmp_icon = None
    finally:
        if tmp_icon is not None:
            try:
                os.unlink(str(tmp_icon))
            except OSError:
                pass
    print("[icon] %s (%d bytes)" % (icns, os.lstat(str(icns)).st_size))

    # 2) sync bundled verifier atomically
    verifier_data = read_regular_file(COMMON_PL, "verifier source")
    tmp_pl = write_temp_bytes(dst_pl.parent, ".shuyuan-verifier-", ".tmp", verifier_data, dst_pl_mode)
    try:
        os.replace(str(tmp_pl), str(dst_pl))
        tmp_pl = None
    finally:
        if tmp_pl is not None:
            try:
                os.unlink(str(tmp_pl))
            except OSError:
                pass

    # 3) zip preserving executable bits
    ensure_dir(OUT_DIR, "downloads output directory")
    ensure_dir(RELEASE_DIR, "release output directory")
    exec_files = {
        "ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker",
        "ShuyuanUsbMaker.app/Contents/Resources/shuyuan-verify-image.pl",
    }

    def add_entry(zf: zipfile.ZipFile, arcname: str, data: bytes | None, mode: int) -> None:
        zi = zipfile.ZipInfo(arcname)
        zi.create_system = 3  # Unix：让 unzip/Archive Utility 按 external_attr 还原可执行位
        zi.date_time = (2026, 12, 19, 0, 0, 0)
        zi.external_attr = ((mode & 0o7777) << 16) | (0x10 if data is None else 0)
        zi.compress_type = zipfile.ZIP_STORED if data is None else zipfile.ZIP_DEFLATED
        zf.writestr(zi, b"" if data is None else data)

    tmp_zip = make_temp_file(OUT_DIR, ".shuyuan-macos-", ".tmp.zip")
    tmp_sha_out = None
    tmp_release_zip = None
    tmp_release_sha = None
    try:
        with zipfile.ZipFile(str(tmp_zip), "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            add_entry(zf, "ShuyuanUsbMaker.app/", None, 0o755)
            for p in sorted(APP_SRC.rglob("*")):
                if os.path.islink(str(p)):
                    fail("app bundle contains a symbolic link: %s" % p)
                st = os.lstat(str(p))
                rel = p.relative_to(HERE).as_posix()
                if stat.S_ISDIR(st.st_mode):
                    add_entry(zf, rel + "/", None, 0o755)
                elif stat.S_ISREG(st.st_mode):
                    data = read_regular_file(p, "app bundle file")
                    if rel == "ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker":
                        # 统一 LF，避免 Windows 检出 CRLF 影响 macOS 执行。
                        data = data.replace(b"\r\n", b"\n")
                    add_entry(zf, rel, data, 0o755 if rel in exec_files else 0o644)
                else:
                    fail("app bundle contains a special file: %s" % p)
            add_entry(zf, "使用说明.txt", README_TXT.encode("utf-8"), 0o644)
        fsync_file(tmp_zip)
        set_temp_mode(tmp_zip, zip_mode)
        h = hashlib.sha256()
        with open(str(tmp_zip), "rb") as f:
            while True:
                data = f.read(1024 * 1024)
                if not data:
                    break
                h.update(data)
        digest = h.hexdigest()
        line = "%s  %s\n" % (digest, zip_name)
        tmp_sha_out = write_temp_bytes(OUT_DIR, ".shuyuan-macos-sha-", ".tmp", line.encode("ascii"), sha_out_mode)
        tmp_release_zip = write_temp_copy(tmp_zip, RELEASE_DIR, ".shuyuan-macos-rel-", ".tmp.zip", release_zip_mode)
        tmp_release_sha = write_temp_bytes(RELEASE_DIR, ".shuyuan-macos-relsha-", ".tmp", line.encode("ascii"), release_sha_mode)

        # 发布前再次拒绝符号链接/非普通目标；os.replace 原子覆盖普通目标。
        for p, label in outputs:
            validate_target_file(p, label, checked_outputs)
        os.replace(str(tmp_zip), str(zip_path))
        tmp_zip = None
        os.replace(str(tmp_sha_out), str(sha_out))
        tmp_sha_out = None
        os.replace(str(tmp_release_zip), str(release_zip))
        tmp_release_zip = None
        os.replace(str(tmp_release_sha), str(release_sha))
        tmp_release_sha = None
    finally:
        for tmp in (tmp_zip, tmp_sha_out, tmp_release_zip, tmp_release_sha):
            if tmp is not None:
                try:
                    os.unlink(str(tmp))
                except OSError:
                    pass

    print("[ok] %s (%d bytes)" % (zip_path, os.lstat(str(zip_path)).st_size))
    print("[sha256] %s" % digest)
    return 0


def main(argv: list[str] | None = None) -> int:
    if argv is None:
        argv = sys.argv[1:]
    if argv:
        print("ERROR: no arguments are accepted", file=sys.stderr)
        return 2
    try:
        return execute()
    except BuildError as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("ERROR: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1
    except Exception as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())