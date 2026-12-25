#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""QEMU LoongArch installer smoke driver.

Stage 1: boot the installer USB (xHCI usb-storage) with a blank NVMe target disk;
         answer the interactive INSTALL prompt over the serial console.
         With --multi-disk, attach two NVMe disks and choose candidate [2] to verify
         the multi-disk selection branch leaves the other disk untouched.
         With --cancel-check, answer the confirmation prompt with CANCEL and verify
         the installer aborts without partitioning or writing the target disk.
         With --small-disk-check, attach a 4 GiB target disk and verify the
         preflight capacity check fails before INSTALL/partitioning.
         With --4kn-check, attach a 10 GiB NVMe target with logical_block_size=4096
         (4Kn) and verify the LBA preflight refuses it before INSTALL/partitioning
         with zero bytes written to the target.
Stage 2: reboot with ONLY the NVMe target disk; verify target GRUB -> vmlinux.efi
         -> ramdisk.img -> stage1 init mounts nvme0n1p2/p3/p7.
All writes go to regular image files in the work directory; no host block device is opened.
"""
import argparse
import math
import os
import select
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zlib

QEMU = os.environ.get("QEMU_BIN")
if QEMU is None:
    QEMU = shutil.which("qemu-system-loongarch64") or "/usr/local/bin/qemu-system-loongarch64"
EFI_FW = os.environ.get("EFI_FW")
if EFI_FW is None:
    EFI_FW = "/usr/share/edk2/loongarch64/QEMU_EFI.fd"
GPT_TYPE_ESP = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
GPT_TYPE_LINUX = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
GPT_TYPE_8305 = "B921B045-1DF0-41C3-AF44-4C6F280D3FAE"
MAX_TARGET_GIB = 1024.0
MAX_GPT_ENTRIES = 1024
MAX_GPT_ENTRY_SIZE = 4096
MAX_GPT_ENTRIES_BYTES = 4 * 1024 * 1024
MTOOLS_TIMEOUT = 15.0


class SmokeError(Exception):
    pass


def fail(message):
    raise SmokeError(message)


def _read_at(f, offset, size, file_size):
    if offset < 0 or size < 0 or offset > file_size or size > file_size - offset:
        return None
    try:
        f.seek(offset)
        data = f.read(size)
    except (OSError, ValueError, OverflowError):
        return None
    if len(data) != size:
        return None
    return data


def inspect_target_image(target, diskname="nvme0n1"):
    """Host-side verification of the installed target disk (GPT + p7 ext4 + target GRUB).

    diskname is the Linux block-device basename of the installed disk; the target
    grub.cfg must reference <diskname>p2/p3/p7 (multi-disk installs retarget it)."""
    checks = {}
    try:
        with open(target, "rb") as f:
            file_size = os.fstat(f.fileno()).st_size
            hdr = _read_at(f, 512, 512, file_size)
            hdr_ok = hdr is not None and hdr[:8] == b"EFI PART"
            checks["target_gpt_primary"] = hdr_ok
            if not hdr_ok:
                return checks
            hdr_size = struct.unpack_from("<I", hdr, 12)[0]
            saved = struct.unpack_from("<I", hdr, 16)[0]
            hcopy = bytearray(hdr[:92])
            hcopy[16:20] = b"\x00" * 4
            checks["target_gpt_header_crc"] = (
                hdr_size == 92 and (zlib.crc32(bytes(hcopy)) & 0xFFFFFFFF) == saved
            )
            # GPT 规范保留区（偏移 92..511）必须全零；sy-gpt 曾只清 92 字节而把栈垃圾写进去。
            checks["target_gpt_header_reserved_zero"] = hdr[92:] == b"\x00" * (512 - 92)
            backup_lba = struct.unpack_from("<Q", hdr, 32)[0]
            entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
            num = struct.unpack_from("<I", hdr, 80)[0]
            esz = struct.unpack_from("<I", hdr, 84)[0]
            entries_crc = struct.unpack_from("<I", hdr, 88)[0]
            geom_ok = (
                1 <= num <= MAX_GPT_ENTRIES
                and 128 <= esz <= MAX_GPT_ENTRY_SIZE
                and num * esz <= MAX_GPT_ENTRIES_BYTES
                and entries_lba >= 2
            )
            entries = None
            if geom_ok:
                entries = _read_at(f, entries_lba * 512, num * esz, file_size)
            checks["target_gpt_entries_crc"] = (
                entries is not None
                and (zlib.crc32(entries) & 0xFFFFFFFF) == entries_crc
            )
            bhdr = None
            if backup_lba >= 1:
                bhdr = _read_at(f, backup_lba * 512, 512, file_size)
            checks["target_gpt_backup"] = bhdr is not None and bhdr[:8] == b"EFI PART"
            if bhdr is not None:
                b_hdr_size = struct.unpack_from("<I", bhdr, 12)[0]
                bsaved = struct.unpack_from("<I", bhdr, 16)[0]
                bcopy = bytearray(bhdr[:92])
                bcopy[16:20] = b"\x00" * 4
                checks["target_gpt_backup_crc"] = (
                    b_hdr_size == 92
                    and (zlib.crc32(bytes(bcopy)) & 0xFFFFFFFF) == bsaved
                )
                checks["target_gpt_backup_reserved_zero"] = bhdr[92:] == b"\x00" * (512 - 92)
                b_alt_lba = struct.unpack_from("<Q", bhdr, 32)[0]
                checks["target_gpt_backup_alt_lba"] = b_alt_lba == 1
                b_entries_lba = struct.unpack_from("<Q", bhdr, 72)[0]
                b_num = struct.unpack_from("<I", bhdr, 80)[0]
                b_esz = struct.unpack_from("<I", bhdr, 84)[0]
                b_crc = struct.unpack_from("<I", bhdr, 88)[0]
                b_entries_ok = False
                if (
                    1 <= b_num <= MAX_GPT_ENTRIES
                    and 128 <= b_esz <= MAX_GPT_ENTRY_SIZE
                    and b_num * b_esz <= MAX_GPT_ENTRIES_BYTES
                    and b_entries_lba >= 1
                ):
                    bentries = _read_at(f, b_entries_lba * 512, b_num * b_esz, file_size)
                    b_entries_ok = (
                        bentries is not None
                        and entries is not None
                        and (zlib.crc32(bentries) & 0xFFFFFFFF) == b_crc
                        and bentries == entries
                    )
                checks["target_gpt_backup_entries"] = b_entries_ok
            parts = []
            if entries is not None and esz >= 128:
                for i in range(num):
                    e = entries[i * esz:(i + 1) * esz]
                    if len(e) < 128 or e[:16] == b"\x00" * 16:
                        continue
                    first, last = struct.unpack_from("<QQ", e, 32)
                    name = e[56:128].decode("utf-16le", "replace").split("\x00", 1)[0]
                    parts.append((str(uuid.UUID(bytes_le=bytes(e[:16]))).upper(), first, last, name))
            expected = [GPT_TYPE_ESP] + [GPT_TYPE_LINUX] * 5 + [GPT_TYPE_8305]
            checks["target_gpt_7_partitions"] = len(parts) == 7
            checks["target_gpt_type_codes"] = len(parts) >= 7 and [p[0] for p in parts[:7]] == expected
            checks["target_p7_name"] = len(parts) >= 7 and parts[6][3] == "p7"
            if len(parts) >= 7:
                p7_first, p7_last = parts[6][1], parts[6][2]
                magic = None
                if p7_first <= p7_last and p7_first * 512 + 1080 <= file_size:
                    magic = _read_at(f, p7_first * 512 + 1080, 2, file_size)
                checks["target_p7_ext4_magic"] = magic == b"\x53\xef"
                p1_first, p1_last = parts[0][1], parts[0][2]
                p1 = None
                if p1_first <= p1_last:
                    length = min((p1_last - p1_first + 1) * 512, 128 * 1024 * 1024)
                    p1 = _read_at(f, p1_first * 512, length, file_size)
                dn = diskname.encode("ascii")
                grub_ok = (
                    p1 is not None
                    and all((dn + ("p%d" % n).encode()) in p1 for n in (2, 3, 7))
                    and b"vmlinux.efi" in p1
                )
                if diskname != "nvme0n1":
                    # 改写后不得残留旧盘名，否则可能挂到另一块盘的数据分区。
                    grub_ok = grub_ok and (b"nvme0n1p" not in p1)
                checks["target_p1_grub_nvme_cfg"] = grub_ok
        return checks
    except (OSError, ValueError, struct.error, OverflowError):
        checks.setdefault("target_gpt_primary", False)
        return checks


def gpt_partitions(img):
    """Return [(type_guid, first_lba, last_lba, name), ...] from the primary GPT."""
    try:
        with open(img, "rb") as f:
            file_size = os.fstat(f.fileno()).st_size
            hdr = _read_at(f, 512, 512, file_size)
            if hdr is None or hdr[:8] != b"EFI PART":
                return []
            hdr_size = struct.unpack_from("<I", hdr, 12)[0]
            if hdr_size != 92:
                return []
            entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
            num = struct.unpack_from("<I", hdr, 80)[0]
            esz = struct.unpack_from("<I", hdr, 84)[0]
            if not (
                1 <= num <= MAX_GPT_ENTRIES
                and 128 <= esz <= MAX_GPT_ENTRY_SIZE
                and num * esz <= MAX_GPT_ENTRIES_BYTES
                and entries_lba >= 2
            ):
                return []
            entries = _read_at(f, entries_lba * 512, num * esz, file_size)
            if entries is None:
                return []
            total_sectors = file_size // 512
            parts = []
            for i in range(num):
                e = entries[i * esz:(i + 1) * esz]
                if len(e) < 128 or e[:16] == b"\x00" * 16:
                    continue
                first, last = struct.unpack_from("<QQ", e, 32)
                if first > last or last >= total_sectors:
                    return []
                name = e[56:128].decode("utf-16le", "replace").split("\x00", 1)[0]
                parts.append((str(uuid.UUID(bytes_le=bytes(e[:16]))).upper(), first, last, name))
            return parts
    except (OSError, ValueError, struct.error, OverflowError):
        return []


def inspect_usb_logs(usb_img, expect_reason):
    """Read the installer failure report from the USB ESP (FAT32) with mtools.

    The installer must leave /SY-LOGS/<report-id>/{meta,install.log,dmesg,probe}.txt
    on the ESP so a Windows host can collect and upload it.
    """
    checks = {}
    mdir = shutil.which("mdir")
    mcopy = shutil.which("mcopy")
    checks["usb_log_tools_available"] = bool(mdir and mcopy)
    if not checks["usb_log_tools_available"]:
        return checks
    parts = gpt_partitions(usb_img)
    checks["usb_log_esp_found"] = bool(parts) and parts[0][0] == GPT_TYPE_ESP
    if not checks["usb_log_esp_found"]:
        return checks
    img_spec = "%s@@%d" % (usb_img, parts[0][1] * 512)

    def run(args):
        try:
            return subprocess.run(
                args,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                timeout=MTOOLS_TIMEOUT,
            )
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(args, 124, b"")
        except OSError:
            return subprocess.CompletedProcess(args, 127, b"")

    listing = run([mdir, "-i", img_spec, "::/SY-LOGS"])
    text = listing.stdout.decode("utf-8", "replace")
    checks["usb_log_dir_exists"] = listing.returncode == 0
    if not checks["usb_log_dir_exists"]:
        return checks
    dirs = [ln.split()[-1] for ln in text.splitlines() if "<DIR>" in ln]
    dirs = [d for d in dirs if d not in (".", "..")]
    checks["usb_log_report_present"] = len(dirs) >= 1
    if not dirs:
        return checks

    base = "::/SY-LOGS/%s/" % sorted(dirs)[-1]
    for name in ("meta.txt", "install.log", "dmesg.txt", "probe.txt"):
        r = run([mcopy, "-i", img_spec, base + name, "-"])
        checks["usb_log_%s" % name.replace(".", "_")] = (r.returncode == 0 and len(r.stdout) > 0)
    meta = run([mcopy, "-i", img_spec, base + "meta.txt", "-"]).stdout.decode("utf-8", "replace")
    checks["usb_log_meta_result_fail"] = "result=fail" in meta
    if expect_reason:
        checks["usb_log_meta_reason_matches"] = expect_reason in meta
    log = run([mcopy, "-i", img_spec, base + "install.log", "-"]).stdout.decode("utf-8", "replace")
    checks["usb_log_install_log_has_fail"] = "SY_INSTALL_FAIL" in log and (
        (expect_reason in log) if expect_reason else True)
    return checks


def run_qemu(args, log_path, timeout, send_rules, stop_tokens=()):
    """Run QEMU; stream serial output to log; send inputs when tokens first appear."""
    sent = set()
    chunks = []
    stop_at = None
    fail_seen = False
    start = time.time()
    timed_out = False
    flags = (os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
             | getattr(os, "O_NONBLOCK", 0))
    log_fd = os.open(log_path, flags, 0o666)
    if not stat.S_ISREG(os.fstat(log_fd).st_mode):
        os.close(log_fd)
        fail("serial log path is not a regular file: %s" % log_path)
    with os.fdopen(log_fd, "wb") as logf:
        p = subprocess.Popen([QEMU] + args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
        os.set_blocking(p.stdout.fileno(), False)
        try:
            while True:
                now = time.time()
                if now - start > timeout or (stop_at is not None and now > stop_at):
                    timed_out = stop_at is None
                    break
                r, _, _ = select.select([p.stdout], [], [], 0.25)
                if r:
                    try:
                        data = os.read(p.stdout.fileno(), 65536)
                    except BlockingIOError:
                        data = b""
                    if data:
                        logf.write(data)
                        logf.flush()
                        chunks.append(data)
                        text = b"".join(chunks).decode("utf-8", "replace")
                        for token, reply in send_rules:
                            if token in text and token not in sent:
                                sent.add(token)
                                try:
                                    p.stdin.write(reply)
                                    p.stdin.flush()
                                except Exception:
                                    pass
                        # 安装器失败/成功令牌：失败立即收尾，成功留 15 秒等 poweroff 退出。
                        if "SY_INSTALL_FAIL" in text:
                            if not fail_seen:
                                fail_seen = True
                                # 失败后安装器要写失败报告（ESP/载荷 + sync），
                                # 等它打印 SY_LOG_SAVED 再收尾，最多等 25 秒。
                                stop_at = now + 25.0
                        elif "Kernel panic" in text and stop_at is None:
                            # 初始化脚本/内核先崩时不要空等 install-timeout。
                            stop_at = now + 2.0
                        elif "SY_INSTALL_OK" in text and stop_at is None:
                            stop_at = now + 15.0
                        if fail_seen and "SY_LOG_SAVED" in text and now + 2.0 < stop_at:
                            stop_at = now + 2.0
                        # 阶段二只需要验证到 init second stage（此前 p2/p3/p7 已挂载），
                        # 留 3 秒收尾后提前停 QEMU，避免空等完整 boot-timeout。
                        if stop_at is None and any(tok in text for tok in stop_tokens):
                            stop_at = now + 3.0
                if p.poll() is not None:
                    # drain remaining
                    while True:
                        try:
                            data = os.read(p.stdout.fileno(), 65536)
                        except Exception:
                            data = b""
                        if not data:
                            break
                        logf.write(data)
                        chunks.append(data)
                    break
        finally:
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait()
            try:
                p.stdin.close()
            except Exception:
                pass
            p.stdout.close()
    text = b"".join(chunks).decode("utf-8", "replace")
    return text, p.returncode, timed_out


def validate_regular_file(path, label, allow_comma=True, require_nonempty=True):
    if not isinstance(path, str) or path == "":
        fail("%s path is empty" % label)
    if any(ch in path for ch in "\x00\n\r"):
        fail("%s path contains invalid characters" % label)
    if not allow_comma and "," in path:
        fail("%s path must not contain commas (QEMU drive option)" % label)
    try:
        st = os.lstat(path)
    except OSError as exc:
        fail("cannot stat %s: %s" % (label, exc.strerror or exc))
    if stat.S_ISLNK(st.st_mode):
        fail("%s is a symbolic link" % label)
    if not stat.S_ISREG(st.st_mode):
        fail("%s is not a regular file" % label)
    if require_nonempty and st.st_size <= 0:
        fail("%s is empty" % label)
    return st.st_size


def validate_work_dir(raw):
    if not isinstance(raw, str) or raw == "":
        fail("--work-dir path is empty")
    if any(ch in raw for ch in "\x00\n\r"):
        fail("--work-dir path contains invalid characters")
    if "," in raw:
        fail("--work-dir path must not contain commas (QEMU drive option)")
    abs_path = os.path.abspath(raw)
    current = os.sep
    for part in abs_path.split(os.sep):
        if not part:
            continue
        current = os.path.join(current, part)
        if os.path.islink(current):
            fail("work directory path contains a symbolic link: %s" % current)
        if not os.path.lexists(current):
            break
        if not os.path.isdir(current):
            fail("work directory path component is not a directory: %s" % current)
    return abs_path


def validate_scratch_path(path, label, protected):
    if os.path.lexists(path):
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode):
            fail("%s is a symbolic link" % label)
        if not stat.S_ISREG(st.st_mode):
            fail("%s exists and is not a regular file" % label)
        for other, other_label in protected:
            try:
                if os.path.samefile(path, other):
                    fail("%s is the same file as %s" % (label, other_label))
            except OSError:
                pass


def default_file_mode():
    mask = os.umask(0)
    os.umask(mask)
    return 0o666 & ~mask


def create_disk_image(path, need, work_dir):
    existing_mode = None
    if os.path.lexists(path):
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode):
            fail("disk image is a symbolic link: %s" % path)
        if not stat.S_ISREG(st.st_mode):
            fail("disk image is not a regular file: %s" % path)
        existing_mode = stat.S_IMODE(st.st_mode) & 0o777
    fd = None
    tmp_path = None
    try:
        try:
            fd, tmp_path = tempfile.mkstemp(prefix=".sy-qemu-disk-", suffix=".tmp", dir=work_dir)
        except OSError as exc:
            fail("cannot create temporary disk image: %s" % (exc.strerror or exc))
        mode = existing_mode if existing_mode is not None else default_file_mode()
        try:
            os.fchmod(fd, mode)
            os.ftruncate(fd, need)
            os.fsync(fd)
            os.close(fd)
            fd = None
            os.replace(tmp_path, path)
            tmp_path = None
        except OSError as exc:
            fail("cannot create disk image %s: %s" % (path, exc.strerror or exc))
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if tmp_path is not None:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def validate_runtime_tools():
    if not isinstance(QEMU, str) or QEMU == "" or any(ch in QEMU for ch in "\x00\n\r"):
        fail("QEMU executable path is empty or invalid")
    resolved = shutil.which(QEMU)
    if not resolved:
        fail("QEMU executable not found or not executable: %s" % QEMU)
    validate_regular_file(EFI_FW, "EFI firmware", allow_comma=True)


def execute(args):
    if not math.isfinite(args.target_gib) or args.target_gib <= 0 or args.target_gib > MAX_TARGET_GIB:
        fail("--target-gib must be a finite number in (0, %s]" % MAX_TARGET_GIB)
    if args.install_timeout <= 0:
        fail("--install-timeout must be positive")
    if args.boot_timeout <= 0:
        fail("--boot-timeout must be positive")
    if args.small_disk_check:
        args.target_gib = 4.0
    need = int(args.target_gib * 1024 * 1024 * 1024)
    if need < 512 or need % 512:
        fail("target disk size must be at least 512 bytes and 512-byte aligned")

    usb_size = validate_regular_file(args.usb, "USB image", allow_comma=False)
    if usb_size % 512:
        fail("USB image size is not 512-byte aligned")
    validate_runtime_tools()
    work_dir = validate_work_dir(args.work_dir)
    try:
        os.makedirs(work_dir, exist_ok=True)
    except OSError as exc:
        fail("cannot create work directory: %s" % (exc.strerror or exc))
    if os.path.islink(work_dir) or not os.path.isdir(work_dir):
        fail("work directory is not a real directory: %s" % work_dir)

    target = os.path.join(work_dir, "target-nvme.img")
    decoy = os.path.join(work_dir, "decoy-nvme.img")
    install_log = os.path.join(work_dir, "install-serial.log")
    boot_log = os.path.join(work_dir, "target-boot-serial.log")
    disk_paths = [target] + ([decoy] if args.multi_disk else [])
    protected = [(args.usb, "USB image")]
    for img in disk_paths:
        validate_scratch_path(img, "disk image", protected)
        protected.append((img, "disk image"))
    for log_path in (install_log, boot_log):
        validate_scratch_path(log_path, "serial log", protected)
        protected.append((log_path, "serial log"))

    force_blank = (args.recreate_target or args.small_disk_check or args.cancel_check
                   or args.fourkn_check)
    for img in disk_paths:
        need_create = force_blank or not os.path.exists(img) or os.path.getsize(img) != need
        if need_create:
            create_disk_image(img, need, work_dir)
        elif os.path.islink(img) or not stat.S_ISREG(os.lstat(img).st_mode):
            fail("disk image is not a regular file: %s" % img)

    base = [
        "-M", "virt", "-smp", "3", "-m", "1024", "-cpu", "la464-loongarch-cpu",
        "-bios", EFI_FW, "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot",
    ]
    install_args = base + [
        "-device", "qemu-xhci,id=xhci",
        "-drive", "if=none,id=usbstick,format=raw,file=" + args.usb,
        "-device", "usb-storage,drive=usbstick,bus=xhci.0",
    ]
    if args.small_disk_check:
        install_args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + target,
            "-device", "nvme,drive=nvme0,serial=syos0001",
        ]
        print("== small-disk-check: 4 GiB target must fail capacity preflight ==", flush=True)
        text, rc, timed_out = run_qemu(install_args, install_log, min(args.install_timeout, 180),
                                       [("Type INSTALL to erase", b"INSTALL\n")])
        failed = "SY_INSTALL_FAIL" in text
        print("small rc=%s timed_out=%s SY_INSTALL_FAIL=%s log=%s" % (rc, timed_out, failed, install_log), flush=True)
        with open(target, "rb") as f:
            head = f.read(16 * 1024 * 1024)
            f.seek(-4096, os.SEEK_END)
            tail4k = f.read(4096)
        checks = {
            "small_fail_reason": "SY_INSTALL_FAIL reason=target too small:" in text,
            "small_no_install_ok": "SY_INSTALL_OK" not in text,
            "small_no_install_prompt": "Type INSTALL to erase" not in text,
            "small_no_partitioning": "partitioning /dev/" not in text,
            "small_target_untouched_zero": (not any(head)) and (not any(tail4k)),
            "small_power_down": "reboot: Power down" in text,
        }
        checks.update(inspect_usb_logs(args.usb, "target too small:"))
        for k, v in checks.items():
            print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
        if not all(checks.values()):
            tail = "\n".join(text.splitlines()[-80:])
            print("---- installer serial tail ----\n" + tail)
            return 1
        print("QEMU_INSTALL_SMALL_DISK_CHECK_OK (QEMU flow closed loop only; 3A6000 real-board USB boot remains unverified)", flush=True)
        return 0

    if args.fourkn_check:
        # QEMU nvme 支持 logical_block_size=4096：让内核看到 4Kn 命名空间，
        # 验证 init.sh 的 LBA 预检在请求清盘确认之前就拒绝，且盘头一字节未写。
        install_args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + target,
            "-device", "nvme,drive=nvme0,serial=syos0001,logical_block_size=4096,physical_block_size=4096",
        ]
        print("== 4kn-check: 4Kn (4096-byte LBA) target must fail LBA preflight before INSTALL ==", flush=True)
        text, rc, timed_out = run_qemu(install_args, install_log, min(args.install_timeout, 600), [])
        failed = "SY_INSTALL_FAIL" in text
        print("4kn rc=%s timed_out=%s SY_INSTALL_FAIL=%s log=%s" % (rc, timed_out, failed, install_log), flush=True)
        with open(target, "rb") as f:
            head = f.read(16 * 1024 * 1024)
            f.seek(-4096, os.SEEK_END)
            tail4k = f.read(4096)
        checks = {
            "fourkn_fail_reason": ("SY_INSTALL_FAIL reason=target /dev/nvme0n1 logical_block_size=4096 unsupported"
                                   in text),
            "fourkn_lba_logged": "target /dev/nvme0n1 logical_block_size=4096 unsupported" in text,
            "fourkn_no_install_ok": "SY_INSTALL_OK" not in text,
            "fourkn_no_install_prompt": "Type INSTALL to erase" not in text,
            "fourkn_no_partitioning": "partitioning /dev/" not in text,
            "fourkn_no_sy_gpt": "sy-gpt:" not in text,
            "fourkn_target_untouched_zero": (not any(head)) and (not any(tail4k)),
            "fourkn_power_down": "reboot: Power down" in text,
        }
        checks.update(inspect_usb_logs(args.usb, "logical_block_size=4096"))
        for k, v in checks.items():
            print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
        if not all(checks.values()):
            tail = "\n".join(text.splitlines()[-80:])
            print("---- installer serial tail ----\n" + tail)
            return 1
        print("QEMU_INSTALL_4KN_CHECK_OK (QEMU flow closed loop only; 3A6000 real-board USB boot remains unverified)", flush=True)
        return 0

    if args.cancel_check:
        install_args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + target,
            "-device", "nvme,drive=nvme0,serial=syos0001",
        ]
        print("== cancel-check: installer USB boot + reject confirmation ==", flush=True)
        text, rc, timed_out = run_qemu(install_args, install_log, args.install_timeout,
                                       [("Type INSTALL to erase", b"CANCEL\n")])
        failed = "SY_INSTALL_FAIL" in text
        print("cancel rc=%s timed_out=%s SY_INSTALL_FAIL=%s log=%s" % (rc, timed_out, failed, install_log), flush=True)
        with open(target, "rb") as f:
            head = f.read(16 * 1024 * 1024)
            f.seek(-4096, os.SEEK_END)
            tail4k = f.read(4096)
        checks = {
            "cancel_fail_reason": "SY_INSTALL_FAIL reason=user did not type INSTALL (cancelled)" in text,
            "cancel_no_install_ok": "SY_INSTALL_OK" not in text,
            "cancel_no_partitioning": "partitioning /dev/" not in text,
            "cancel_target_untouched_zero": (not any(head)) and (not any(tail4k)),
            "cancel_power_down": "reboot: Power down" in text,
        }
        checks.update(inspect_usb_logs(args.usb, "user did not type INSTALL (cancelled)"))
        for k, v in checks.items():
            print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
        if not all(checks.values()):
            tail = "\n".join(text.splitlines()[-80:])
            print("---- installer serial tail ----\n" + tail)
            return 1
        print("QEMU_INSTALL_CANCEL_CHECK_OK (QEMU flow closed loop only; 3A6000 real-board USB boot remains unverified)", flush=True)
        return 0

    if args.multi_disk:
        install_args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + decoy,
            "-device", "nvme,drive=nvme0,serial=syos0000",
            "-drive", "if=none,id=nvme1,format=raw,file=" + target,
            "-device", "nvme,drive=nvme1,serial=syos0001",
        ]
        send_rules = [("Select target NVMe disk", b"2\n"), ("Type INSTALL to erase", b"INSTALL\n")]
    else:
        install_args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + target,
            "-device", "nvme,drive=nvme0,serial=syos0001",
        ]
        send_rules = [("Type INSTALL to erase", b"INSTALL\n")]

    mode = "multi-disk" if args.multi_disk else "single-disk"
    print("== stage 1: installer USB boot + interactive INSTALL (%s) ==" % mode, flush=True)
    text, rc, timed_out = run_qemu(install_args, install_log, args.install_timeout, send_rules)
    ok = "SY_INSTALL_OK" in text
    failed = "SY_INSTALL_FAIL" in text
    print("stage1 rc=%s timed_out=%s SY_INSTALL_OK=%s SY_INSTALL_FAIL=%s log=%s" % (rc, timed_out, ok, failed, install_log), flush=True)
    if not ok:
        tail = "\n".join(text.splitlines()[-60:])
        print("---- installer serial tail ----\n" + tail)
        return 1
    if args.multi_disk:
        md_checks = {
            "multi_disk_both_listed": ("candidate target: /dev/nvme0n1" in text and
                                       "candidate target: /dev/nvme1n1" in text),
            "multi_disk_selected_second": "selected target: /dev/nvme1n1" in text,
            "multi_disk_grub_retargeted": ("sy-efi-grub: patched=6 p2=2 p3=2 p7=2 verify=ok" in text),
        }
        for k, v in md_checks.items():
            print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
        if not all(md_checks.values()):
            tail = "\n".join(text.splitlines()[-60:])
            print("---- installer serial tail ----\n" + tail)
            return 1
        installed = []
        untouched = []
        for img in (decoy, target):
            if inspect_target_image(img).get("target_gpt_primary"):
                installed.append(img)
            else:
                untouched.append(img)
        one_checks = {
            "multi_disk_only_one_installed": len(installed) == 1,
        }
        if len(untouched) == 1:
            with open(untouched[0], "rb") as f:
                head = f.read(16 * 1024 * 1024)
                f.seek(-4096, os.SEEK_END)
                tail4k = f.read(4096)
            one_checks["multi_disk_untouched_zero"] = not any(head) and not any(tail4k)
        else:
            one_checks["multi_disk_untouched_zero"] = False
        for k, v in one_checks.items():
            print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
        if not all(one_checks.values()):
            return 1
        target = installed[0]
    print("== post-install host checks on target image ==", flush=True)
    post_checks = inspect_target_image(target, "nvme1n1" if args.multi_disk else "nvme0n1")
    usb_checks = inspect_usb_logs(args.usb, "")
    if usb_checks.get("usb_log_tools_available") and usb_checks.get("usb_log_esp_found"):
        # 成功安装不写报告包：避免把日志塞进正式安装 U 盘。
        post_checks["usb_no_report_on_success"] = not usb_checks.get("usb_log_dir_exists", False)
    for k, v in post_checks.items():
        print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(post_checks.values()):
        return 1

    print("== stage 2: target-only NVMe boot ==", flush=True)
    # 多盘安装到 nvme1n1 且 grub.cfg 已按目标盘改写：二阶段启动保持同样的盘序
    # （nvme0=诱饵，nvme1=目标），否则目标盘会枚举成 nvme0n1 与 grub.cfg 不符。
    boot_disk = "nvme1n1" if args.multi_disk else "nvme0n1"
    if args.multi_disk:
        boot_args = base + [
            "-drive", "if=none,id=nvme0,format=raw,file=" + decoy,
            "-device", "nvme,drive=nvme0,serial=syos0000",
            "-drive", "if=none,id=nvme1,format=raw,file=" + target,
            "-device", "nvme,drive=nvme1,serial=syos0001",
        ]
    else:
        boot_args = base + [
            "-drive", "if=none,id=nvme0,format=raw,file=" + target,
            "-device", "nvme,drive=nvme0,serial=syos0001",
        ]
    text2, rc2, timed_out2 = run_qemu(boot_args, boot_log, args.boot_timeout, [],
                                      stop_tokens=["Start init second stage"])
    print("stage2 rc=%s timed_out=%s log=%s" % (rc2, timed_out2, boot_log), flush=True)
    checks = {
        "kernel_6_6_76": "Linux version 6.6.76" in text2,
        "target_grub_or_kernel_loaded": ("Loading Linux" in text2) or ("Linux version 6.6.76" in text2),
        "nvme_p2_usr_no_fail": ((boot_disk + "p2") in text2) and
                                (("Mount device /dev/block/" + boot_disk + "p2 to /usr failed") not in text2),
        "nvme_p3_vendor_no_fail": ((boot_disk + "p3") in text2) and
                                  (("Mount device /dev/block/" + boot_disk + "p3 to /vendor failed") not in text2),
        "nvme_p7_data_no_fail": ((boot_disk + "p7") in text2) and
                                (("Mount device /dev/block/" + boot_disk + "p7 to /data failed") not in text2),
        "second_stage_reached": "Start init second stage" in text2,
    }
    for k, v in checks.items():
        print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        tail = "\n".join(text2.splitlines()[-80:])
        print("---- target boot serial tail ----\n" + tail)
        return 1
    print("QEMU_INSTALL_SMOKE_OK (%s; QEMU flow closed loop only; 3A6000 real-board USB boot remains unverified)" % mode, flush=True)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--usb", required=True)
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--target-gib", type=float, default=10.0)
    ap.add_argument("--recreate-target", action="store_true")
    ap.add_argument("--install-timeout", type=int, default=1800)
    ap.add_argument("--boot-timeout", type=int, default=180)
    mode_group = ap.add_mutually_exclusive_group()
    mode_group.add_argument("--multi-disk", action="store_true",
                            help="attach two NVMe disks, select candidate 2, verify the first disk is untouched")
    mode_group.add_argument("--cancel-check", action="store_true",
                            help="answer INSTALL prompt with CANCEL, verify installer aborts without writing target")
    mode_group.add_argument("--small-disk-check", action="store_true",
                            help="attach a 4 GiB target disk, verify capacity preflight fails before INSTALL/partitioning")
    mode_group.add_argument("--4kn-check", dest="fourkn_check", action="store_true",
                            help="attach a logical_block_size=4096 NVMe target, verify the LBA preflight fails before INSTALL/partitioning with the target untouched")
    args = ap.parse_args(argv)
    try:
        return execute(args)
    except SmokeError as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("ERROR: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())