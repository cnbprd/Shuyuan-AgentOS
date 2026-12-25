#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""QEMU LoongArch smoke for the yingshi GUI watchdog's FINAL fallback (ui_dead_fatal).

Two scenes (``--scene``) share the same kill -> revive -> dead-fatal mechanics:

``--scene disks`` (default)
    Boots the installer USB with ``sy.ui-kill-test=disks:3`` on its kernel
    cmdline (the host-prepared test USB must carry that parameter in
    boot/grub/grub.cfg).  The init.sh self-test hook kills sy-yingshi-ui three
    times in a row while the installer waits at the disks scene:

      kill #1 -> ui_revive_ui attempt=1/2 -> UI_RESTARTED (redraws disks from state)
      kill #2 -> ui_revive_ui attempt=2/2 -> UI_RESTARTED
      kill #3 -> restarts exhausted -> ui_dead_fatal():
                  SY_UI_DEAD_FATAL scene=disks restarts=2
                  save_report fail "graphical UI exited repeatedly ..." -> SY_LOG_SAVED dir=esp:...
                  safe poweroff -> QEMU exits

``--scene fail``
    Boots a test USB whose payload partition is gone (host copy truncated right
    after the ESP) with ``sy.ui-kill-test=fail:3``.  Payload detection fails,
    fail() shows the boot-failure page (E-MEDIA) and waits for an option; the
    hook kills the UI three times there -> SY_UI_DEAD_FATAL scene=fail restarts=2
    -> failure report on the ESP -> safe poweroff.  The run must never reach the
    disks/confirm/install scenes and must never write anything to the target.

Asserts (serial, QEMU closed loop only):
  - the hook was armed and fired exactly 3 times; two restarts, no third attempt
  - SY_UI_DEAD_FATAL reached with restarts=2, failure report written to the ESP
  - QEMU exits after the poweroff, no install scene / event / SY_INSTALL_OK was reached
  - the blank NVMe target image is untouched (head/tail 1 MiB still all zero)
  - for fail: the boot-failure reason + E-MEDIA code were logged, the fail page
    state was written, and the disks scene was never entered

Never installs anything: the target disk is a blank sparse image in the work dir.
3A6000 real-board behaviour remains unverified.
"""
import argparse
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import qemu_install_smoke as smoke  # noqa: E402
import qemu_gui_smoke as gui  # noqa: E402


def target_untouched(path, window=1024 * 1024):
    """Blank sparse target: first and last 1 MiB must still be all zero bytes."""
    with open(path, "rb") as f:
        head = f.read(window)
        f.seek(0, os.SEEK_END)
        size = f.tell()
        f.seek(max(0, size - window))
        tail = f.read(window)
    return (len(head) == window) and (not any(head)) and (not any(tail))


def execute(args):
    scene = args.scene
    if scene not in ("disks", "fail"):
        raise smoke.SmokeError("--scene must be disks or fail, got %r" % (scene,))
    usb = smoke.validate_regular_file(args.usb, "--usb")
    work = smoke.validate_work_dir(args.work_dir)
    os.makedirs(work, exist_ok=True)
    target = os.path.join(work, "target.img")
    target_bytes = int(args.target_gib * 1024 * 1024 * 1024)
    if args.recreate_target and os.path.exists(target):
        os.unlink(target)
    if not os.path.exists(target) or os.path.getsize(target) != target_bytes:
        # New sparse blank file: this smoke must never reuse an installed target.
        with open(target, "wb") as f:
            f.truncate(target_bytes)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    print("watchdog fatal smoke: scene=%s usb=%s (%d bytes) target=%s (%s GiB)" % (
        scene, args.usb, usb, target, args.target_gib), flush=True)

    sess = gui.QemuSession(gui.build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", args.boot_timeout):
            gui.fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        dead_mark = "SY_UI_DEAD_FATAL scene=%s restarts=2" % scene
        if not sess.wait_for(dead_mark, args.timeout):
            gui.fail("watchdog dead-fatal path (scene=%s) not reached in %ss; serial tail:\n%s" % (
                scene, args.timeout, sess.serial_tail(50)))
        print("%s reached" % dead_mark, flush=True)
        # ui_dead_fatal() must power off by itself; wait for QEMU to exit.
        end = time.time() + args.poweroff_timeout
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["qemu_exited_after_dead_fatal"] = sess.p.poll() is not None
        txt = sess.text()
        checks["selftest_armed"] = "SELFTEST ONLY sy.ui-kill-test armed" in txt
        checks["selftest_three_kills"] = txt.count("SY_UI_SELFTEST_KILL scene=%s " % scene) == 3
        checks["watchdog_restart_attempt_1"] = ("SY_UI_RESTART scene=%s attempt=1" % scene) in txt
        checks["watchdog_restart_attempt_2"] = ("SY_UI_RESTART scene=%s attempt=2" % scene) in txt
        checks["watchdog_restarted_twice"] = txt.count("SY_UI_RESTARTED scene=%s " % scene) == 2
        checks["watchdog_no_third_restart_attempt"] = ("SY_UI_RESTART scene=%s attempt=3" % scene) not in txt
        # 串口实证（已另在宿主挂载该测试 U 盘 ESP 复核）：SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/<id> where=esp:/dev/sda1
        checks["fail_report_saved_to_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in txt) and ("where=esp:" in txt)
        checks["no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["no_install_ok"] = ("SY_INSTALL_OK device=" not in txt) and ("SY_REBOOT_REQUESTED" not in txt)
        checks["no_ui_event_sent"] = "SY_UI_EVENT" not in txt
        checks["target_image_untouched"] = target_untouched(target)
        if scene == "fail":
            # 启卷失败页路径：U 盘缺可挂载的载荷分区 -> E-MEDIA 失败页；绝不进选盘幕。
            checks["boot_fail_logged"] = "SY_INSTALL_FAIL reason=cannot find/ext4-mount payload partition" in txt
            checks["boot_fail_ui_code"] = "SY_INSTALL_FAIL_UI code=E-MEDIA" in txt
            checks["fail_scene_shown"] = "SY_UI_STATE scene=fail " in txt
            checks["never_reached_disks_scene"] = "SY_UI_STATE scene=disks " not in txt
    except gui.GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(60), flush=True)
        return 1
    for k, v in checks.items():
        print("check %-40s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        print("---- stage1 serial tail ----\n" + sess.serial_tail(60), flush=True)
        return 1
    print("WATCHDOG_FATAL_SMOKE_OK scene=%s (dead-fatal fallback; QEMU closed loop only; "
          "3A6000 real-board behaviour unverified)" % scene, flush=True)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--usb", required=True,
                    help="installer USB image whose kernel cmdline carries sy.ui-kill-test=<scene>:3")
    ap.add_argument("--scene", choices=("disks", "fail"), default="disks",
                    help="disks: stop at the disk-selection scene; fail: USB payload partition missing -> boot-failure page")
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--target-gib", type=float, default=4.0)
    ap.add_argument("--recreate-target", action="store_true")
    ap.add_argument("--boot-timeout", type=int, default=180)
    ap.add_argument("--timeout", type=int, default=480)
    ap.add_argument("--poweroff-timeout", type=int, default=60)
    args = ap.parse_args(argv)
    try:
        return execute(args)
    except (gui.GuiSmokeError, smoke.SmokeError) as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("ERROR: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())