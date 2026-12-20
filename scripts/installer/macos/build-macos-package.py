#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""打包 macOS 版 ShuyuanUsbMaker.app 为 zip（可在 Windows/Linux/macOS 上运行）。

- 从 assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png 生成 .icns；
- 同步 common/shuyuan-verify-image.pl 到 app Resources；
- 生成 downloads/usb-maker/shuyuan-usb-maker-macos-v2.1.1.zip（并在 zip 中保留可执行位），
  同时写入 .sha256 与 release/installer/macos/ 副本。
"""
from __future__ import annotations

import hashlib
import shutil
import sys
import zipfile
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
APP_SRC = HERE / "ShuyuanUsbMaker.app"
COMMON_PL = REPO_ROOT / "scripts" / "installer" / "common" / "shuyuan-verify-image.pl"
LOGO = REPO_ROOT / "assets" / "brand" / "logo" / "shuyuan-logo-primary-hero-dark-1024.png"
VERSION = "2.1.1"
OUT_DIR = REPO_ROOT / "downloads" / "usb-maker"
RELEASE_DIR = REPO_ROOT / "release" / "installer" / "macos"

README_TXT = """枢元 OS 安装 U 盘制作工具 — macOS 版 v2.1.1

首次打开（未签名/未公证，Gatekeeper 可能拦截）：
  方法 A：在访达中右键点击 ShuyuanUsbMaker.app → 打开 → 在弹窗中再点“打开”。
  方法 B：在终端执行：
      xattr -dr com.apple.quarantine /Applications/ShuyuanUsbMaker.app
    （若 app 还在“下载”目录，请把路径换成实际路径）

使用：
  1. 双击 ShuyuanUsbMaker.app；
  2. 阅读启动警告弹窗并选择“我已了解，继续使用”；
  3. 选择 release/installer/shuyuan-install-usb.img（约 2.75 GiB）；
  4. 选择外接 U 盘整盘（diskutil 仅列出 external physical 磁盘）；
  5. 再次确认并输入大写 INSTALL；
  6. 输入 macOS 管理员密码授权写入；
  7. 等待写入与读回 SHA-256 校验完成，看到“制作完成”后安全拔出 U 盘。

要求：macOS 11 Big Sur 或更高版本；U 盘 ≥ 4 GiB（建议 16 GB 及以上）。
写入会彻底清空整盘 U 盘，请先备份数据！

日志：~/Library/Logs/ShuyuanUsbMaker/usb-maker.log
"""


def main() -> int:
    if not LOGO.is_file():
        print("ERROR: missing logo: %s" % LOGO, file=sys.stderr)
        return 1
    if not APP_SRC.is_dir():
        print("ERROR: missing app bundle: %s" % APP_SRC, file=sys.stderr)
        return 1

    # 1) icon
    icns = APP_SRC / "Contents" / "Resources" / "shuyuan-usb-maker.icns"
    im = Image.open(LOGO).convert("RGBA")
    icns.parent.mkdir(parents=True, exist_ok=True)
    im.save(icns, format="ICNS")
    print("[icon] %s (%d bytes)" % (icns, icns.stat().st_size))

    # 2) sync bundled verifier
    dst_pl = APP_SRC / "Contents" / "Resources" / "shuyuan-verify-image.pl"
    shutil.copyfile(COMMON_PL, dst_pl)

    # 3) zip preserving executable bits
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    RELEASE_DIR.mkdir(parents=True, exist_ok=True)
    zip_path = OUT_DIR / ("shuyuan-usb-maker-macos-v%s.zip" % VERSION)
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

    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        add_entry(zf, "ShuyuanUsbMaker.app/", None, 0o755)
        for p in sorted(APP_SRC.rglob("*")):
            rel = p.relative_to(HERE).as_posix()
            if p.is_dir():
                add_entry(zf, rel + "/", None, 0o755)
            else:
                data = p.read_bytes()
                if rel == "ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker":
                    # 统一 LF，避免 Windows 检出 CRLF 影响 macOS 执行。
                    data = data.replace(b"\r\n", b"\n")
                add_entry(zf, rel, data, 0o755 if rel in exec_files else 0o644)
        add_entry(zf, "使用说明.txt", README_TXT.encode("utf-8"), 0o644)

    digest = hashlib.sha256(zip_path.read_bytes()).hexdigest()
    line = "%s  %s\n" % (digest, zip_path.name)
    for p in (OUT_DIR / (zip_path.name + ".sha256"), RELEASE_DIR / (zip_path.name + ".sha256")):
        p.write_bytes(line.encode("ascii"))
    shutil.copy2(zip_path, RELEASE_DIR / zip_path.name)
    print("[ok] %s (%d bytes)" % (zip_path, zip_path.stat().st_size))
    print("[sha256] %s" % digest)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())