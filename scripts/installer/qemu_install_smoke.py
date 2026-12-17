#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""QEMU LoongArch installer smoke driver.

Stage 1: boot the installer USB (xHCI usb-storage) with a blank NVMe target disk;
         answer the interactive INSTALL prompt over the serial console.
Stage 2: reboot with ONLY the NVMe target disk; verify target GRUB -> vmlinux.efi
         -> ramdisk.img -> stage1 init mounts nvme0n1p2/p3/p7.
All writes go to regular image files in the release directory; no host block device is opened.
"""
import argparse
import os
import select
import shutil
import subprocess
import sys
import time

QEMU = os.environ.get("QEMU_BIN") or shutil.which("qemu-system-loongarch64") or "/usr/local/bin/qemu-system-loongarch64"
EFI_FW = os.environ.get("EFI_FW", "/usr/share/edk2/loongarch64/QEMU_EFI.fd")


def run_qemu(args, log_path, timeout, send_rules, stop_tokens=()):
    """Run QEMU; stream serial output to log; send inputs when tokens first appear."""
    sent = set()
    chunks = []
    stop_at = None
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
                            stop_at = now + 1.0
                        elif "SY_INSTALL_OK" in text and stop_at is None:
                            stop_at = now + 15.0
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
    args = ap.parse_args()

    os.makedirs(args.work_dir, exist_ok=True)
    target = os.path.join(args.work_dir, "target-nvme.img")
    need = int(args.target_gib * 1024 * 1024 * 1024)
    if args.recreate_target or not os.path.exists(target) or os.path.getsize(target) < need:
        with open(target, "wb") as f:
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
        "-drive", "if=none,id=nvme0,format=raw,file=" + target,
        "-device", "nvme,drive=nvme0,serial=syos0001",
    ]

    print("== stage 1: installer USB boot + interactive INSTALL ==", flush=True)
    text, rc, timed_out = run_qemu(install_args, install_log, args.install_timeout,
                                   [("Type INSTALL to erase", b"INSTALL\n")])
    ok = "SY_INSTALL_OK" in text
    failed = "SY_INSTALL_FAIL" in text
    print("stage1 rc=%s timed_out=%s SY_INSTALL_OK=%s SY_INSTALL_FAIL=%s log=%s" % (rc, timed_out, ok, failed, install_log), flush=True)
    if not ok:
        tail = "\n".join(text.splitlines()[-60:])
        print("---- installer serial tail ----\n" + tail)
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
    print("QEMU_INSTALL_SMOKE_OK (QEMU flow closed loop only; 3A6000 real-board USB boot remains unverified)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())