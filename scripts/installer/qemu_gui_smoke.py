#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""QEMU LoongArch graphical installer (营室) end-to-end smoke driver.

Stage 1 boots the installer USB with a blank NVMe target disk, a bochs-display
framebuffer, a USB keyboard and a USB tablet.  It drives the four-act graphical
flow entirely through QMP injected input events (no serial typing):

  1. 营室启卷 (boot)  -> waits until init hands over to the disk-select scene
  2. 疆界勘定 (disks) -> Tab moves focus to 「一键立国」, Enter opens confirm;
                         on confirm Enter must NOT confirm (default focus is 止),
                         then a real pointer click on 「准 / 继续」 proceeds
  3. 铸基 (install)    -> progress monotic, install log overlay opens/closes
  4. 大政归位 (done)   -> Tab/Enter on 「立即重启」 requests reboot via sy-reboot

Stage 2 boots ONLY the NVMe target disk and verifies the target GRUB reaches
the second-stage init (p2/p3/p7 mounts).

All writes go to regular image files in the work directory; no host block
device is opened.  QEMU closed-loop evidence only: 3A6000 real-board USB boot
and installation remain unverified.

可选 --ui-kill-test disks,confirm,done：仅用于验证营室 init.sh 的“图形前端存活看门狗”
（GUI 进程崩溃/被杀后自动重启并重绘当前幕）。该开关只加断言，不修改镜像：
被引导的安装盘 grub.cfg 内核命令行需带同名参数 sy.ui-kill-test=<同样列表>，
init.sh 到达对应幕的等待点时自行 kill -9 图形前端（测试钩子，正常启动不出现）。
列表项可写 scene 或 scene:N（N=1..9，同一幕连杀 N 次；默认 1）；
disks 与 confirm 幕的重启会等 SY_UI_RESTARTED scene=<幕> 出现后再继续注入输入：
confirm 幕重启后由新前端按 /run/sy-ui.state 重绘确认页，Enter 仍必须返回（默认焦点【止】），
随后第二次 Tab+Enter 后鼠标点【准】才进入 install 幕。
看门狗重启预算按幕独立（每幕 UI_RESTART_MAX=2）：跨幕累计杀 3 次以上（旧全局预算 2 次
必进 ui_dead_fatal）仍应全部恢复并走完四幕——例如 --ui-kill-test disks,confirm,done 或
--ui-kill-test disks:2,done:1；额外断言每幕首次重启都是 attempt=1。

可选 --ui-kill-done-fatal：仅用于验证看门狗兜底 ui_dead_fatal 的 done 分支
（安装已写后校验通过：记 SY_INSTALL_OK_UI_DEAD、不写失败报告、不自动重启、安全关机）。
被引导的安装盘 grub.cfg 内核命令行需带 sy.ui-kill-test=done:3（done 幕连杀 3 次 →
重启用尽）。该模式下走完四幕到 done 后不再做 Tab/Enter 重启，也不跑 stage2。

可选 --small-disk-check / --4kn-check（图形负向冒烟，两者互斥，也不与 --ui-kill-* 同用）：
  接入一块预检必须拒绝的目标盘（4 GiB 小盘 / 10 GiB logical_block_size=4096 的 4Kn 盘），
  在 disks 幕 Tab+Enter 点「一键立国」；init.sh 的容量/LBA 预检必须在清盘确认之前失败并切到
  图形失败幕（E-DISK-SMALL / E-DISK-4KN）。断言：SY_UI_STATE scene=fail 状态行、
  SY_INSTALL_FAIL / SY_INSTALL_FAIL_UI code、SY_LOG_SAVED（失败报告写进 U 盘 ESP）、
  无 confirm 页 / partitioning / sy-gpt: / SY_INSTALL_OK、目标盘零写入、USB 报告 meta=result=fail。
  随后在失败幕按 Enter（默认焦点【重新检测】）验证 option=redetect → init.sh exec /init 重新检测
  回到 disks 幕并再次失败；再 Tab 到【安全退出】按 Enter 验证 option=exit → user chose safe exit
  → QEMU 掉电退出。该模式不安装、不跑 stage2。
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import qemu_install_smoke as smoke  # noqa: E402

QEMU = os.environ.get("QEMU_BIN") or shutil.which("qemu-system-loongarch64") or "/usr/local/bin/qemu-system-loongarch64"
EFI_FW = os.environ.get("EFI_FW") or "/usr/share/edk2/loongarch64/QEMU_EFI.fd"

# 1280x800 layout constants mirrored from sy-yingshi-ui.c layout_build().
SCREEN_W = 1280
SCREEN_H = 800


class GuiSmokeError(Exception):
    pass


class _DoneFatalHandled(Exception):
    """Internal: the --ui-kill-done-fatal branch already collected its checks."""


def fail(msg):
    raise GuiSmokeError(msg)


def wait_restarts(sess, scene, count, timeout):
    """Wait until the serial shows `count` SY_UI_RESTARTED lines for `scene` (scene:N kills)."""
    needle = "SY_UI_RESTARTED scene=%s " % scene
    end = time.time() + timeout
    while time.time() < end:
        if sess.text().count(needle) >= count:
            return True
        time.sleep(0.25)
    return sess.text().count(needle) >= count


class QemuSession:
    """Run QEMU with a QMP socket, serial capture thread and helper waits."""

    def __init__(self, args, log_path, sock_path):
        self.log_path = log_path
        self.sock_path = sock_path
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        self.p = subprocess.Popen([QEMU] + args, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  bufsize=0)
        self.chunks = []
        self.lock = threading.Lock()
        self.logf = open(log_path, "wb")
        self.reader = threading.Thread(target=self._read_loop, daemon=True)
        self.reader.start()
        self.qmp = None

    def _read_loop(self):
        while True:
            try:
                b = self.p.stdout.read(4096)
            except Exception:
                break
            if not b:
                break
            with self.lock:
                self.chunks.append(b)
            self.logf.write(b)
            self.logf.flush()

    def text(self):
        with self.lock:
            return b"".join(self.chunks).decode("utf-8", "replace")

    def mark(self):
        with self.lock:
            return len(self.chunks)

    def text_since(self, mark):
        with self.lock:
            return b"".join(self.chunks[mark:]).decode("utf-8", "replace")

    def wait_for(self, needle, timeout, mark=0):
        end = time.time() + timeout
        while time.time() < end:
            if needle in self.text_since(mark):
                return True
            if self.p.poll() is not None:
                return needle in self.text_since(mark)
            time.sleep(0.25)
        return False

    def wait_scene(self, scene, timeout, mark=0):
        return self.wait_for("SY_UI_STATE scene=%s " % scene, timeout, mark)

    def connect_qmp(self, timeout=15):
        end = time.time() + timeout
        while True:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(self.sock_path)
                break
            except OSError:
                if time.time() > end:
                    raise
                time.sleep(0.2)
        self.qmp = Qmp(s)

    def screendump(self, path):
        if os.path.exists(path):
            os.unlink(path)
        r = self.qmp.cmd("screendump", {"filename": path})
        if "return" not in r:
            fail("screendump failed: %r" % (r,))
        return path

    def stop(self, timeout=10):
        if self.p.poll() is None:
            self.p.terminate()
            try:
                self.p.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                self.p.kill()
                self.p.wait()
        try:
            self.logf.close()
        except Exception:
            pass

    def serial_tail(self, n=40):
        lines = [ln for ln in self.text().splitlines() if ln.strip()]
        return "\n".join(lines[-n:])


class Qmp:
    def __init__(self, sock):
        self.s = sock
        self.f = sock.makefile("rwb")
        self._readline()
        self.cmd("qmp_capabilities")

    def _readline(self):
        line = self.f.readline()
        if not line:
            raise GuiSmokeError("QMP connection closed")
        return json.loads(line.decode())

    def cmd(self, execute, arguments=None):
        msg = {"execute": execute}
        if arguments is not None:
            msg["arguments"] = arguments
        self.f.write((json.dumps(msg) + "\n").encode())
        self.f.flush()
        while True:
            r = self._readline()
            if "return" in r or "error" in r:
                return r

    def events(self, events):
        r = self.cmd("input-send-event", {"events": events})
        if "return" not in r:
            fail("input-send-event failed: %r" % (r,))
        return r

    def key(self, qcode, hold=0.12):
        self.events([{"type": "key", "data": {"down": True, "key": {"type": "qcode", "data": qcode}}}])
        time.sleep(hold)
        self.events([{"type": "key", "data": {"down": False, "key": {"type": "qcode", "data": qcode}}}])

    def _abs(self, px, py):
        self.events([
            {"type": "abs", "data": {"axis": "x", "value": 0}},
            {"type": "abs", "data": {"axis": "y", "value": 0}},
        ])
        time.sleep(0.05)
        self.events([
            {"type": "abs", "data": {"axis": "x", "value": px}},
            {"type": "abs", "data": {"axis": "y", "value": py}},
        ])

    def move_mouse(self, x, y, w=SCREEN_W, h=SCREEN_H):
        px = max(1, min(32766, int(round((x - 0.5) * 32767.0 / (w - 1)))))
        py = max(1, min(32766, int(round((y - 0.5) * 32767.0 / (h - 1)))))
        self._abs(px, py)
        time.sleep(0.35)

    def click(self, x, y, w=SCREEN_W, h=SCREEN_H, settle=0.5):
        self.move_mouse(x, y, w, h)
        self.events([{"type": "btn", "data": {"down": True, "button": "left"}}])
        time.sleep(0.12)
        self.events([{"type": "btn", "data": {"down": False, "button": "left"}}])
        time.sleep(settle)


def convert_ppm(ppm, png):
    try:
        from PIL import Image
    except Exception:
        return False
    if not os.path.exists(ppm):
        return False
    Image.open(ppm).save(png)
    return True


def frame_bright_score(ppm_path):
    """Rank a screendump by how many near-white glyph pixels it contains.

    Animated scenes (rotating taiji) rewrite the whole framebuffer every ~110 ms,
    so two consecutive screendumps are never identical; the old "wait until two
    captures match" loop always timed out and could keep a torn half-frame
    (missing header/title/buttons). A torn frame is missing elements drawn later
    in the frame, so it has fewer bright pixels than a complete one."""
    with open(ppm_path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        return -1
    idx = 0
    for _ in range(3):
        nl = data.find(b"\n", idx)
        if nl < 0:
            return -1
        idx = nl + 1
    px = data[idx:]
    table = bytes(1 if v >= 0xC0 else 0 for v in range(256))
    return px[0::3].translate(table).count(1)


def snapshot(sess, out_dir, name, prefix):
    ppm = os.path.join(out_dir, name + ".ppm")
    png = os.path.join(out_dir, name + ".png")
    # 连抓 5 帧，取亮像素最多（最完整）的一帧：对静态场景是幂等的，
    # 对动画场景可以避免直接落到半帧/撕裂帧上。
    best = None
    best_score = -1
    for _ in range(5):
        sess.screendump(ppm)
        time.sleep(0.18)
        score = frame_bright_score(ppm)
        if score > best_score:
            with open(ppm, "rb") as f:
                best = f.read()
            best_score = score
    if best is not None:
        with open(ppm, "wb") as f:
            f.write(best)
    if not convert_ppm(ppm, png):
        png = ppm
    print("%s screenshot=%s size=%d score=%d" % (prefix, png, os.path.getsize(ppm), best_score), flush=True)
    return png


def confirm_button_center(w=SCREEN_W, h=SCREEN_H):
    """Mirror sy-yingshi-ui.c layout_build() confirm-scene button geometry."""
    mw = min(w * 7 // 10, 980)
    mx0 = (w - mw) // 2
    my1 = h * 82 // 100
    gap = w // 40
    bw = (mw - gap * 3 - 12) // 2
    bh = max(18, min(28, h // 30)) + h // 22
    by = my1 - bh - h // 18
    x0 = mx0 + mw - gap - bw
    return x0 + bw // 2, by + bh // 2, (x0, by, x0 + bw, by + bh)


def log_button_center(w=SCREEN_W, h=SCREEN_H):
    """「查看详情」 button under the install progress."""
    px = max(13, min(21, h // 44))
    text_w = 4 * (px + 2)  # approximate text width; click region is generous
    lw = text_w + 20
    x0 = (w - lw) // 2
    y0 = h * 86 // 100
    return x0 + lw // 2, y0 + (px + 10) // 2


def build_stage1_args(usb, target, sock_path, fourkn=False):
    nvme = "nvme,drive=nvme0,serial=syos0001"
    if fourkn:
        # QEMU nvme 支持 logical_block_size=4096：让内核看到 4Kn 命名空间（同 qemu_install_smoke.py --4kn-check）。
        nvme += ",logical_block_size=4096,physical_block_size=4096"
    return [
        "-M", "virt", "-smp", "2", "-m", "1024", "-cpu", "la464-loongarch-cpu",
        "-bios", EFI_FW, "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot",
        "-qmp", "unix:%s,server=on,wait=off" % sock_path,
        "-device", "qemu-xhci,id=xhci",
        "-drive", "if=none,id=usbstick,format=raw,file=" + usb,
        "-device", "usb-storage,drive=usbstick,bus=xhci.0",
        "-drive", "if=none,id=nvme0,format=raw,file=" + target,
        "-device", nvme,
        "-device", "bochs-display",
        "-device", "usb-kbd,bus=xhci.0",
        "-device", "usb-tablet,bus=xhci.0",
    ]


def build_stage2_args(target):
    return [
        "-M", "virt", "-smp", "3", "-m", "1024", "-cpu", "la464-loongarch-cpu",
        "-bios", EFI_FW, "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot",
        "-drive", "if=none,id=nvme0,format=raw,file=" + target,
        "-device", "nvme,drive=nvme0,serial=syos0001",
    ]


def run_stage2(target, work_dir, timeout):
    log_path = os.path.join(work_dir, "stage2.log")
    args = build_stage2_args(target)
    sess = QemuSession(args, log_path, os.path.join(work_dir, "stage2-unused.sock"))
    try:
        reached = sess.wait_for("Start init second stage", timeout)
    finally:
        sess.stop()
    text = sess.text()
    checks = {
        "kernel_6_6_76": "Linux version 6.6.76" in text,
        "target_grub_or_kernel_loaded": ("Loading Linux" in text) or ("Linux version 6.6.76" in text),
        "nvme_p2_usr_no_fail": ("nvme0n1p2" in text) and ("Mount device /dev/block/nvme0n1p2 to /usr failed" not in text),
        "nvme_p3_vendor_no_fail": ("nvme0n1p3" in text) and ("Mount device /dev/block/nvme0n1p3 to /vendor failed" not in text),
        "nvme_p7_data_no_fail": ("nvme0n1p7" in text) and ("Mount device /dev/block/nvme0n1p7 to /data failed" not in text),
        "second_stage_reached": reached,
    }
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        print("---- stage2 serial tail ----\n" + sess.serial_tail(60), flush=True)
    return all(checks.values())


NEGATIVE_MODES = {
    "small-disk": {
        "target_gib": 4.0,
        "code": "E-DISK-SMALL",
        "reason": "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB",
        "expect_reason": "target too small:",
        "candidate": "candidate target: /dev/nvme0n1 sectors=8388608 (4096MiB)",
        "fail_shot": "03-fail-small-disk",
        "fail_shot2": "05-fail-small-disk-second",
        "ok": "QEMU_GUI_SMALL_DISK_CHECK_OK (graphical preflight refusal E-DISK-SMALL: fail page + 重新检测 back to disks + 安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)",
    },
    "4kn": {
        "target_gib": 10.0,
        "code": "E-DISK-4KN",
        "reason": "target /dev/nvme0n1 logical_block_size=4096 unsupported: installer GPT writer needs 512-byte LBA (4Kn disks are not supported)",
        "expect_reason": "logical_block_size=4096",
        "candidate": "candidate target: /dev/nvme0n1 sectors=20971520 (10240MiB)",
        "fail_shot": "03-fail-4kn",
        "fail_shot2": "05-fail-4kn-second",
        "ok": "QEMU_GUI_4KN_CHECK_OK (graphical preflight refusal E-DISK-4KN: fail page + 重新检测 back to disks + 安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)",
    },
}


def run_gui_negative(args, usb, work, shots, target, target_bytes, kind):
    """图形负向冒烟：预检失败 → 图形失败幕 → 重新检测 → 再次失败 → 安全退出（掉电）。

    只读 U 盘镜像与目标盘（目标盘必须零写入）；失败报告由安装器自己写进 U 盘 ESP。"""
    spec = NEGATIVE_MODES[kind]
    print("GUI negative smoke: kind=%s usb=%s (%d bytes) target=%s (%.1f GiB)" % (
        kind, args.usb, usb, target, target_bytes / float(1024 ** 3)), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, fourkn=(kind == "4kn")),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（payload SHA-256 校验在 TCG 下较慢）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "NEG2")

        # Tab: 刷新 -> 一键立国 ; Enter 请求安装 → init.sh 预检在清盘确认前拒绝 → 图形失败幕
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "NEG2")
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("Tab+Enter on disks did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("scene fail reached via Tab+Enter (preflight refused before confirm)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, spec["fail_shot"], "NEG3")
        txt = sess.text()
        checks["neg_fail_scene_reached"] = "SY_UI_STATE scene=fail " in txt
        checks["neg_fail_state_line"] = "SY_UI_STATE scene=fail target=1 progress=0 disks=2" in txt
        checks["neg_candidate_logged"] = spec["candidate"] in txt
        checks["neg_default_selected"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["neg_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + spec["reason"]) in txt
        checks["neg_fail_ui_code_logged"] = ("SY_INSTALL_FAIL_UI code=" + spec["code"]) in txt
        checks["neg_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in txt) and ("where=esp:/dev/sda1" in txt)
        checks["neg_no_confirm_page"] = "confirm page shown" not in txt
        checks["neg_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["neg_no_partitioning"] = "partitioning /dev/" not in txt
        checks["neg_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["neg_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["neg_no_install_prompt"] = "Type INSTALL to erase" not in txt
        print("fail scene: code=%s state_line=%s" % (
            spec["code"], checks["neg_fail_state_line"]), flush=True)

        # 失败幕默认焦点 = 第一个选项【重新检测】：Enter → option=redetect → init.sh exec /init 重检。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark):
            fail("Enter on fail scene did not trigger 重新检测; serial tail:\n" + sess.serial_tail(30))
        checks["neg_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text()
        if not sess.wait_scene("disks", args.select_timeout, mark):
            fail("redetect did not return to disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("redetect returned to disks scene", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "04-disks-after-redetect", "NEG4")

        # 重检后再次点【一键立国】：同一预检必须再次拒绝。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("second Tab+Enter after redetect did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("second fail reached via Tab+Enter", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, spec["fail_shot2"], "NEG5")

        # 失败幕第二次：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["neg_exit_event"] = "SY_UI_EVENT option=exit" in sess.text()
        checks["neg_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["neg_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["neg_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["neg_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=" + spec["code"]) == 2
        checks["neg_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["neg_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["neg_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["neg_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    with open(target, "rb") as f:
        head = f.read(16 * 1024 * 1024)
        f.seek(-4096, os.SEEK_END)
        tail4k = f.read(4096)
    checks["neg_target_untouched_zero"] = (not any(head)) and (not any(tail4k))
    print("== post-fail host checks: USB failure report + untouched target ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, spec["expect_reason"]))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(spec["ok"], flush=True)
    return 0


def execute(args):
    neg_modes = [name for name, on in (("small-disk", args.small_disk_check), ("4kn", args.fourkn_check)) if on]
    if len(neg_modes) > 1:
        fail("--small-disk-check and --4kn-check are mutually exclusive")
    neg_kind = neg_modes[0] if neg_modes else None
    if neg_kind and (args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--small-disk-check / --4kn-check cannot be combined with --ui-kill-test / --ui-kill-done-fatal")
    if neg_kind:
        # 负向分支的目标盘尺寸固定（小盘 4 GiB / 4Kn 10 GiB），忽略 --target-gib。
        args.target_gib = NEGATIVE_MODES[neg_kind]["target_gib"]
    usb = smoke.validate_regular_file(args.usb, "--usb")
    work = smoke.validate_work_dir(args.work_dir)
    os.makedirs(work, exist_ok=True)
    if args.screens_dir:
        os.makedirs(args.screens_dir, exist_ok=True)
    shots = os.path.abspath(args.screens_dir) if args.screens_dir else work
    target = os.path.join(work, "target.img")
    target_bytes = int(args.target_gib * 1024 * 1024 * 1024)
    if (args.recreate_target or neg_kind) and os.path.exists(target):
        os.unlink(target)
    if not os.path.exists(target) or os.path.getsize(target) != target_bytes:
        # New sparse file: never reuse a stale installed image for the GUI flow.
        with open(target, "wb") as f:
            f.truncate(target_bytes)
    if neg_kind:
        return run_gui_negative(args, usb, work, shots, target, target_bytes, neg_kind)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    args_dict = {"usb_bytes": usb, "target_bytes": target_bytes}
    # --ui-kill-test：逗号分隔的 scene 或 scene:N（N=1..9 次同幕连杀，默认 1）；按写入顺序保存。
    kill_counts = {}
    for tok in (args.ui_kill_test or "").split(","):
        tok = tok.strip()
        if not tok:
            continue
        sc, _, ns = tok.partition(":")
        sc = sc.strip()
        ns = ns.strip()
        if sc not in ("disks", "confirm", "done"):
            fail("--ui-kill-test supports disks,confirm,done (optional :N), got %r" % (tok,))
        if ns == "":
            cnt = 1
        elif ns.isdigit() and 1 <= int(ns) <= 9:
            cnt = int(ns)
        else:
            fail("--ui-kill-test count must be 1..9 in %r" % (tok,))
        kill_counts[sc] = kill_counts.get(sc, 0) + cnt
    print("GUI smoke: usb=%s (%d bytes) target=%s (%s GiB)%s" % (
        args.usb, usb, target, args.target_gib,
        (" ui_kill_test=%s" % ",".join("%s:%d" % (k, v) for k, v in kill_counts.items())) if kill_counts else ""),
        flush=True)

    sess = QemuSession(build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 -> 幕二 疆界勘定 (payload SHA-256 verification under TCG is slow)
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached", flush=True)
        if "disks" in kill_counts:
            # 自测钩子在此幕 kill -9 了图形前端（可连杀 N 次）：等看门狗把本幕重启完再截图/注入输入。
            if not wait_restarts(sess, "disks", kill_counts["disks"], 30):
                fail("watchdog did not restart the graphical UI in disks scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in disks scene (%d)" % kill_counts["disks"], flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "ACT2")

        # Tab: 刷新 -> 一键立国 ; Enter triggers install request -> confirm scene
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "ACT2")
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 20, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(30))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        if "confirm" in kill_counts:
            # 自测钩子在 confirm 幕等待点 kill -9 了图形前端（可连杀 N 次）：等看门狗重启并按状态文件重绘确认页，
            # 再截图/按 Enter——验证确认页（默认焦点【止】）重启后语义不变。
            if not wait_restarts(sess, "confirm", kill_counts["confirm"], 30):
                fail("watchdog did not restart the graphical UI in confirm scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in confirm scene (%d)" % kill_counts["confirm"], flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "03-confirm", "ACT3")

        # Safety: on confirm the default focus is 「止 / 返回」; keyboard Enter must
        # never confirm.  It should trigger 止 and return to disks scene.
        mark = sess.mark()
        sess.qmp.key("ret")
        returned = sess.wait_scene("disks", 15, mark)
        time.sleep(0.8)
        snapshot(sess, shots, "04-confirm-enter-returned-disks", "ACT3")
        checks["confirm_keyboard_enter_cannot_confirm"] = returned
        checks["confirm_scene_after_enter_not_install"] = "scene=install" not in sess.text_since(mark)
        print("confirm Enter -> returned to disks: %s" % returned, flush=True)
        if not returned:
            fail("keyboard Enter on confirm did not return to disks (safety check); serial tail:\n" + sess.serial_tail(30))

        # Re-open confirm with keyboard and physically click 「准 / 继续」.
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 20, mark):
            fail("second Tab+Enter did not reach confirm scene")
        time.sleep(0.6)
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        checks["confirm_mouse_click_starts_install"] = True
        print("scene install reached via physical pointer click", flush=True)
        time.sleep(1.0)
        snapshot(sess, shots, "05-install-start", "ACT3")

        # Log detail overlay: open, screenshot, close via Enter (keyboard_key closes when shown).
        time.sleep(3.0)
        lx, ly = log_button_center()
        sess.qmp.click(lx, ly, settle=0.8)
        snapshot(sess, shots, "06-install-log-overlay", "ACT3")
        sess.qmp.key("ret")
        time.sleep(0.4)
        snapshot(sess, shots, "07-install-after-log-close", "ACT3")

        # Progress monotonic check while install runs.
        prog_seen = []
        deadline = time.time() + args.install_timeout
        last_state_len = 0
        done = False
        shot_mid = False
        while time.time() < deadline:
            txt = sess.text()
            lines = [ln for ln in txt.splitlines() if ln.startswith("SY_UI_STATE scene=install ")]
            for ln in lines[last_state_len:]:
                try:
                    prog_seen.append(int(ln.split("progress=")[1].split()[0]))
                except Exception:
                    pass
            last_state_len = len(lines)
            if "SY_UI_STATE scene=done " in txt:
                done = True
                break
            if "SY_UI_STATE scene=fail " in txt:
                fail("installer entered fail scene; serial tail:\n" + sess.serial_tail(50))
            if not shot_mid and prog_seen and max(prog_seen) >= 30:
                time.sleep(0.3)
                snapshot(sess, shots, "08-install-mid", "ACT3")
                shot_mid = True
            if sess.p.poll() is not None:
                break
            time.sleep(0.5)
        checks["install_reached_done_scene"] = done
        checks["install_progress_monotonic"] = bool(prog_seen) and all(
            b >= a for a, b in zip(prog_seen, prog_seen[1:]))
        checks["install_progress_advanced"] = bool(prog_seen) and max(prog_seen) >= 90
        print("install progress samples: %s" % prog_seen, flush=True)
        if not done:
            fail("install did not reach done scene within %ss; serial tail:\n%s" % (args.install_timeout, sess.serial_tail(50)))
        if args.ui_kill_done_fatal:
            # done 幕连杀 3 次 → 重启用尽 → ui_dead_fatal 的 done 分支：
            # 安装已写后校验通过，只记 SY_INSTALL_OK_UI_DEAD 并安全关机，不写失败报告、不自动重启。
            if not sess.wait_for("SY_UI_DEAD_FATAL scene=done restarts=2", 90):
                fail("ui_dead_fatal(done) not reached; serial tail:\n" + sess.serial_tail(50))
            dt_end = time.time() + 60
            while time.time() < dt_end and sess.p.poll() is None:
                time.sleep(0.25)
            txt = sess.text()
            checks["done_dead_fatal_logged"] = "SY_UI_DEAD_FATAL scene=done restarts=2" in txt
            checks["done_dead_fatal_keeps_install_ok"] = "SY_INSTALL_OK_UI_DEAD scene=done" in txt
            checks["done_dead_fatal_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
            checks["done_dead_fatal_no_failure_report"] = "SY_LOG_SAVED" not in txt
            checks["done_dead_fatal_no_install_fail"] = "SY_INSTALL_FAIL" not in txt
            checks["done_dead_fatal_three_kills"] = txt.count("SY_UI_SELFTEST_KILL scene=done ") == 3
            checks["done_dead_fatal_restarted_twice"] = txt.count("SY_UI_RESTARTED scene=done ") == 2
            checks["done_dead_fatal_qemu_powered_off"] = sess.p.poll() is not None
            checks["done_dead_fatal_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
            raise _DoneFatalHandled()
        if "done" in kill_counts:
            # 自测钩子在 done 幕等待点杀过图形前端（可连杀 N 次）：等看门狗重启并重绘“大政归位”后再截图/按键。
            if not wait_restarts(sess, "done", kill_counts["done"], 30):
                fail("watchdog did not restart the graphical UI in done scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in done scene (%d)" % kill_counts["done"], flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "09-done", "ACT4")
        done_state = sess.text()
        checks["done_state_progress_100"] = "SY_UI_STATE scene=done target=1 progress=100" in done_state

        # Tab: 暂不重启 -> 立即重启 ; Enter requests reboot -> sy-reboot -> QEMU exits (-no-reboot)
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "10-done-focus-reboot", "ACT4")
        sess.qmp.key("ret")
        reboot_req = sess.wait_for("SY_REBOOT_REQUESTED", 20, mark)
        checks["done_enter_requests_reboot"] = reboot_req
        print("reboot requested: %s" % reboot_req, flush=True)
        time.sleep(2.0)
        if sess.p.poll() is None:
            # Give the kernel reset a moment, then stop the VM ourselves.
            try:
                sess.p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        checks["qemu_reset_or_exit_after_sy_reboot"] = sess.p.poll() is not None
        print("qemu exited after reboot request: %s (rc=%s)" % (sess.p.poll() is not None, sess.p.poll()), flush=True)
        snapshot_text = sess.text()
        checks["serial_no_install_fail"] = "SY_INSTALL_FAIL" not in snapshot_text
        if kill_counts:
            # 看门狗自测断言：只在本轮带 --ui-kill-test 时启用。
            checks["ui_kill_selftest_armed"] = "SELFTEST ONLY sy.ui-kill-test armed" in snapshot_text
            total_restart_lines = snapshot_text.count("SY_UI_RESTART scene=")
            for sc, cnt in kill_counts.items():
                checks["ui_selftest_kill_" + sc] = (
                    snapshot_text.count("SY_UI_SELFTEST_KILL scene=%s " % sc) == cnt)
                checks["ui_watchdog_restarted_" + sc] = (
                    snapshot_text.count("SY_UI_RESTARTED scene=%s " % sc) == cnt)
                # 重启预算按幕独立：每一幕的首次重启都必须是 attempt=1（不累计前几幕的失败次数）。
                checks["ui_watchdog_attempt1_" + sc] = ("SY_UI_RESTART scene=%s attempt=1" % sc) in snapshot_text
                if cnt >= 2:
                    checks["ui_watchdog_attempt2_" + sc] = ("SY_UI_RESTART scene=%s attempt=2" % sc) in snapshot_text
            checks["ui_watchdog_no_dead_fatal"] = "SY_UI_DEAD_FATAL" not in snapshot_text
            checks["ui_watchdog_restart_total_matches"] = total_restart_lines == sum(kill_counts.values())
            if sum(kill_counts.values()) > 2:
                # 跨幕累计重启超过旧的“整轮全局 2 次”上限仍全部恢复：按幕独立预算生效的直接证据。
                checks["ui_watchdog_beyond_old_global_budget2"] = total_restart_lines > 2
    except _DoneFatalHandled:
        pass
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(60), flush=True)
        return 1

    print("== post-install host checks on target image ==", flush=True)
    post = smoke.inspect_target_image(target)
    checks.update(post)
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1

    if args.ui_kill_done_fatal:
        print("UI_DONE_FATAL_SMOKE_OK (watchdog dead_fatal at done scene: install kept verified, safe poweroff, "
              "no auto-reboot; QEMU closed loop only; 3A6000 real-board unverified)", flush=True)
        return 0

    if args.skip_stage2:
        print("GUI_SMOKE_STAGE1_OK (stage2 skipped; QEMU flow only, 3A6000 real-board boot unverified)", flush=True)
        return 0

    print("== stage 2: target-only NVMe boot ==", flush=True)
    if not run_stage2(target, work, args.boot_timeout):
        return 1
    print("QEMU_GUI_SMOKE_OK (four-act GUI flow + target-only stage2; QEMU closed loop only; "
          "3A6000 real-board USB boot/install remains unverified)", flush=True)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--usb", required=True)
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--screens-dir", default=None)
    ap.add_argument("--target-gib", type=float, default=12.0)
    ap.add_argument("--recreate-target", action="store_true")
    ap.add_argument("--select-timeout", type=int, default=480)
    ap.add_argument("--install-timeout", type=int, default=2400)
    ap.add_argument("--boot-timeout", type=int, default=180)
    ap.add_argument("--skip-stage2", action="store_true")
    ap.add_argument("--ui-kill-test", default=None,
                    help="comma list of scene[:N] tokens (disks,confirm,done; N=1..9 kills in that scene, "
                         "default 1) whose watchdog restarts are asserted; the watchdog has a per-scene budget "
                         "(UI_RESTART_MAX=2), so several scenes can each be killed in the same run; the booted "
                         "USB must carry the same sy.ui-kill-test=<list> on its kernel cmdline")
    ap.add_argument("--ui-kill-done-fatal", action="store_true",
                    help="assert the watchdog's ui_dead_fatal branch at the done scene (SY_INSTALL_OK_UI_DEAD + "
                         "safe poweroff, no report, no auto-reboot); the booted USB needs sy.ui-kill-test=done:3")
    ap.add_argument("--small-disk-check", action="store_true",
                    help="graphical negative branch: attach a 4 GiB target, Tab+Enter 一键立国 must fail preflight "
                         "into the fail scene (E-DISK-SMALL) with a USB failure report and an untouched target; "
                         "then Enter (重新检测) must exec /init back to disks and failing again, Tab+Enter "
                         "(安全退出) must power off")
    ap.add_argument("--4kn-check", dest="fourkn_check", action="store_true",
                    help="graphical negative branch: attach a 10 GiB NVMe target with logical_block_size=4096; "
                         "Tab+Enter 一键立国 must fail the LBA preflight into the fail scene (E-DISK-4KN) with "
                         "a USB failure report and an untouched target; then 重新检测 / 安全退出 as in --small-disk-check")
    args = ap.parse_args(argv)
    try:
        return execute(args)
    except (GuiSmokeError, smoke.SmokeError) as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("ERROR: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())