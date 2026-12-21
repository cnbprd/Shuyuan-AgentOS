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
Stage 2: reboot with ONLY the NVMe target disk; verify target GRUB -> vmlinux.efi
         -> ramdisk.img -> stage1 init mounts nvme0n1p2/p3/p7.
All writes go to regular image files in the release directory; no host block device is opened.
"""
import argparse
import os
import select
import shutil
import struct
import subprocess
import sys
import time
import uuid
import zlib

QEMU = os.environ.get("QEMU_BIN") or shutil.which("qemu-system-loongarch64") or "/usr/local/bin/qemu-system-loongarch64"
EFI_FW = os.environ.get("EFI_FW", "/usr/share/edk2/loongarch64/QEMU_EFI.fd")
GPT_TYPE_ESP = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
GPT_TYPE_LINUX = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
GPT_TYPE_8305 = "B921B045-1DF0-41C3-AF44-4C6F280D3FAE"


def inspect_target_image(target):
    """Host-side verification of the installed target disk (GPT + p7 ext4 + target GRUB)."""
    checks = {}
    with open(target, "rb") as f:
        f.seek(512)
        hdr = f.read(512)
        hdr_ok = len(hdr) == 512 and hdr[:8] == b"EFI PART"
        checks["target_gpt_primary"] = hdr_ok
        if not hdr_ok:
            return checks
        saved = struct.unpack_from("<I", hdr, 16)[0]
        hcopy = bytearray(hdr[:92])
        hcopy[16:20] = b"\x00" * 4
        checks["target_gpt_header_crc"] = (zlib.crc32(bytes(hcopy)) & 0xFFFFFFFF) == saved
        # GPT 规范保留区（偏移 92..511）必须全零；sy-gpt 曾只清 92 字节而把栈垃圾写进去。
        checks["target_gpt_header_reserved_zero"] = hdr[92:] == b"\x00" * (512 - 92)
        backup_lba = struct.unpack_from("<Q", hdr, 32)[0]
        entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
        num = struct.unpack_from("<I", hdr, 80)[0]
        esz = struct.unpack_from("<I", hdr, 84)[0]
        entries_crc = struct.unpack_from("<I", hdr, 88)[0]
        f.seek(entries_lba * 512)
        entries = f.read(num * esz)
        checks["target_gpt_entries_crc"] = (zlib.crc32(entries) & 0xFFFFFFFF) == entries_crc
        f.seek(backup_lba * 512)
        bhdr = f.read(512)
        checks["target_gpt_backup"] = len(bhdr) == 512 and bhdr[:8] == b"EFI PART"
        if len(bhdr) == 512:
            bsaved = struct.unpack_from("<I", bhdr, 16)[0]
            bcopy = bytearray(bhdr[:92])
            bcopy[16:20] = b"\x00" * 4
            checks["target_gpt_backup_crc"] = (zlib.crc32(bytes(bcopy)) & 0xFFFFFFFF) == bsaved
            checks["target_gpt_backup_reserved_zero"] = bhdr[92:] == b"\x00" * (512 - 92)
            b_alt_lba = struct.unpack_from("<Q", bhdr, 32)[0]
            checks["target_gpt_backup_alt_lba"] = b_alt_lba == 1
            b_entries_lba = struct.unpack_from("<Q", bhdr, 72)[0]
            b_num = struct.unpack_from("<I", bhdr, 80)[0]
            b_esz = struct.unpack_from("<I", bhdr, 84)[0]
            b_crc = struct.unpack_from("<I", bhdr, 88)[0]
            b_entries_ok = False
            if b_num > 0 and b_esz >= 128 and b_num * b_esz <= 4 * 1024 * 1024:
                f.seek(b_entries_lba * 512)
                bentries = f.read(b_num * b_esz)
                b_entries_ok = (len(bentries) == b_num * b_esz and
                    (zlib.crc32(bentries) & 0xFFFFFFFF) == b_crc and bentries == entries)
            checks["target_gpt_backup_entries"] = b_entries_ok
        parts = []
        if esz >= 128:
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
            f.seek(p7_first * 512 + 1080)
            checks["target_p7_ext4_magic"] = f.read(2) == b"\x53\xef"
            p1_first, p1_last = parts[0][1], parts[0][2]
            f.seek(p1_first * 512)
            p1 = f.read(min((p1_last - p1_first + 1) * 512, 128 * 1024 * 1024))
            checks["target_p1_grub_nvme_cfg"] = (b"nvme0n1p2" in p1 and b"vmlinux.efi" in p1)
    return checks


def gpt_partitions(img):
    """Return [(type_guid, first_lba, last_lba, name), ...] from the primary GPT."""
    with open(img, "rb") as f:
        f.seek(512)
        hdr = f.read(512)
        if hdr[:8] != b"EFI PART":
            return []
        entries_lba = struct.unpack_from("<Q", hdr, 72)[0]
        num = struct.unpack_from("<I", hdr, 80)[0]
        esz = struct.unpack_from("<I", hdr, 84)[0]
        f.seek(entries_lba * 512)
        entries = f.read(num * esz)
    parts = []
    for i in range(num):
        e = entries[i * esz:(i + 1) * esz]
        if len(e) < 128 or e[:16] == b"\x00" * 16:
            continue
        first, last = struct.unpack_from("<QQ", e, 32)
        name = e[56:128].decode("utf-16le", "replace").split("\x00", 1)[0]
        parts.append((str(uuid.UUID(bytes_le=bytes(e[:16]))).upper(), first, last, name))
    return parts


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
    if not parts:
        checks["usb_log_esp_found"] = False
        return checks
    checks["usb_log_esp_found"] = True
    img_spec = "%s@@%d" % (usb_img, parts[0][1] * 512)

    def run(args):
        return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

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
    with open(log_path, "wb") as logf:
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


def main():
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
    args = ap.parse_args()
    if args.small_disk_check:
        args.target_gib = 4.0

    os.makedirs(args.work_dir, exist_ok=True)
    target = os.path.join(args.work_dir, "target-nvme.img")
    decoy = os.path.join(args.work_dir, "decoy-nvme.img")
    need = int(args.target_gib * 1024 * 1024 * 1024)
    for img in [target] + ([decoy] if args.multi_disk else []):
        if (args.recreate_target or args.small_disk_check or not os.path.exists(img)
                or os.path.getsize(img) != need):
            with open(img, "wb") as f:
                f.truncate(need)
    install_log = os.path.join(args.work_dir, "install-serial.log")
    boot_log = os.path.join(args.work_dir, "target-boot-serial.log")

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

    if args.cancel_check:
        with open(target, "wb") as f:
            f.truncate(need)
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
    post_checks = inspect_target_image(target)
    usb_checks = inspect_usb_logs(args.usb, "")
    if usb_checks.get("usb_log_tools_available") and usb_checks.get("usb_log_esp_found"):
        # 成功安装不写报告包：避免把日志塞进正式安装 U 盘。
        post_checks["usb_no_report_on_success"] = not usb_checks.get("usb_log_dir_exists", False)
    for k, v in post_checks.items():
        print("check %-32s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(post_checks.values()):
        return 1

    print("== stage 2: target-only NVMe boot ==", flush=True)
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
        "nvme_p2_usr_no_fail": ("nvme0n1p2" in text2) and ("Mount device /dev/block/nvme0n1p2 to /usr failed" not in text2),
        "nvme_p3_vendor_no_fail": ("nvme0n1p3" in text2) and ("Mount device /dev/block/nvme0n1p3 to /vendor failed" not in text2),
        "nvme_p7_data_no_fail": ("nvme0n1p7" in text2) and ("Mount device /dev/block/nvme0n1p7 to /data failed" not in text2),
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


if __name__ == "__main__":
    sys.exit(main())