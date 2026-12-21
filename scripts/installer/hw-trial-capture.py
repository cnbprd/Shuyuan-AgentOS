#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""枢元 OS 真机试跑全流程抓取程序（安装 -> 重启 -> 目标系统启动）。

用途：3A6000 真机一次安装试跑时，从主机串口被动抓取全过程输出，按阶段打点，
自动判定安装、重启、目标系统内核、init、分区挂载与 shuyuan_status 自证结果，
并输出可归档的证据目录（原始串口、带时间戳文本、时间线 JSON、判定摘要、报告）。

边界：仅服务于硬件试跑；只读串口、不发送任何指令、不写目标盘；不替代 QEMU 回归。
串口预设 115200 8N1，可用 --port/--baud 覆盖（以主板实际串口为准）。

退出码：0=PASS_P0；1=FAIL_INSTALL / FAIL_TARGET_BOOT；2=未完成或证据不全；3=用法/串口/IO 错误。
"""
from __future__ import annotations

import argparse
import datetime as _dt
import errno
import hashlib
import json
import os
import platform
import re
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

VERSION = "1.1.0"

ANSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07]*(?:\x07|\x1b\\)")
LINUX_VERSION_RE = re.compile(r"Linux version\s+(\d+\.\d+\.\d+\S*)")
WRITE_RE = re.compile(r"\bp(\d+): writing\s+(\S+)\s+\((\d+) bytes\)\s+->\s+(\S+)")
READBACK_RE = re.compile(r"\bp(\d+): readback sha256 ok\s+(\S+)")
NVME_RE = re.compile(r"\b(nvme\d+n\d+):\s*p1\b.*\bp7\b")
MOUNT_OK_RE = re.compile(r"Mount\s+(/dev/block/\S+)\s+to\s+(/\S+)\s+successful")
MOUNT_FAIL_RE = re.compile(r"Mount\s+(/dev/block/\S+)\s+to\s+(/\S+)\s+failed(?:,\s*err\s*=\s*(-?\d+))?")
SA_RE = re.compile(r"sa=(\d+)\s+name=(\w+)\s+present=(\d)\s+ready=(\d)\s+ret=(-?\d+)")
SUMMARY_RE = re.compile(r"summary=(\d+)/(\d+)\s+ready")
SY_FAIL_RE = re.compile(r"SY_INSTALL_FAIL\s+reason=(.*)")
SY_TARGET_RE = re.compile(r"selected target:\s*(\S+)")
RUN_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$")
SUSPECT_RE = re.compile(
    r"(?i)(\bfail(?:ed|ure)?\b|\berror\b|\bpanic\b|avc:\s*denied|\bdenied\b|"
    r"\btimed?\s*out\b|not found device|no such device|\bsegfault\b|\bkilled\b|"
    r"failed to exec|unable to mount|readback.*mismatch)"
)


def now_iso() -> str:
    return _dt.datetime.now().astimezone().isoformat(timespec="seconds")


def mono() -> float:
    return time.monotonic()


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text)


def sha256_file(path: Path, chunk: int = 8 * 1024 * 1024) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def git_commit(repo_root: Path) -> str:
    try:
        out = subprocess.check_output(
            ["git", "-C", str(repo_root), "rev-parse", "--short", "HEAD"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        ).strip()
        dirty = subprocess.check_output(
            ["git", "-C", str(repo_root), "status", "--porcelain"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        ).strip()
        return out + ("-dirty" if dirty else "")
    except Exception:
        return "unknown"


MILESTONES: List[Tuple[str, str, str]] = [
    # id, stage, label
    ("installer_boot_efi", "安装器", "UEFI/GRUB 进入安装器内核（EFI stub）"),
    ("installer_kernel", "安装器", "安装器 Linux 内核启动"),
    ("installer_banner", "安装器", "安装器入口横幅"),
    ("installer_init", "安装器", "安装器 /init 运行"),
    ("installer_payload", "安装器", "U 盘载荷分区挂载"),
    ("installer_payload_file", "安装器", "载荷文件首次校验通过"),
    ("installer_target", "安装器", "选中目标 NVMe 盘"),
    ("installer_confirm_prompt", "安装器", "出现 INSTALL 确认提示"),
    ("installer_partitioning", "安装器", "GPT 分区开始"),
    ("installer_write_start", "安装器", "开始 dd 写分区"),
    ("installer_readback_ok", "安装器", "分区读回 SHA-256 首次通过"),
    ("installer_p7_formatted", "安装器", "p7 userdata 格式化/fsck 完成"),
    ("installer_success", "安装器", "SY_INSTALL_OK"),
    ("installer_fail", "安装器", "SY_INSTALL_FAIL"),
    ("installer_log_saved", "安装器", "失败报告落盘 SY_LOG_SAVED"),
    ("target_boot_efi", "目标系统", "目标盘 EFI stub 启动"),
    ("target_kernel", "目标系统", "目标系统 Linux 内核启动"),
    ("target_nvme_partitions", "目标系统", "目标 NVMe 7 分区枚举"),
    ("target_root", "目标系统", "目标系统 Run /init"),
    ("target_init_first", "目标系统", "Start init first stage"),
    ("target_mount_usr", "目标系统", "挂载 /usr 成功"),
    ("target_mount_vendor", "目标系统", "挂载 /vendor 成功"),
    ("target_mount_data", "目标系统", "挂载 /data 成功"),
    ("target_init_second", "目标系统", "Start init second stage"),
    ("target_verify_summary", "目标系统", "shuyuan_status summary 自证输出"),
    ("target_boot_complete", "目标系统", "启动完成标记（可选）"),
]
MILESTONE_LABELS = {mid: (stage, label) for mid, stage, label in MILESTONES}

INSTALL_REQUIRED = [
    "installer_kernel",
    "installer_banner",
    "installer_payload",
    "installer_target",
    "installer_confirm_prompt",
    "installer_partitioning",
    "installer_write_start",
    "installer_readback_ok",
    "installer_success",
]
TARGET_REQUIRED = [
    "target_kernel",
    "target_nvme_partitions",
    "target_root",
    "target_init_first",
    "target_mount_usr",
    "target_mount_vendor",
    "target_mount_data",
    "target_init_second",
    "target_verify_summary",
]


class Analyzer:
    """串口文本分析器：逐行喂入，维护阶段、里程碑、错误与最终判定。"""

    def __init__(self, replay: bool = False) -> None:
        self.replay = replay
        self.line_no = 0
        self.events: List[dict] = []
        self.milestones: Dict[str, dict] = {}
        self.milestone_counts: Dict[str, int] = {}
        self.errors: List[dict] = []
        self.suspects: List[dict] = []
        self.suspects_total = 0
        self.avc_denied: List[str] = []
        self.avc_total = 0
        self.verify_lines: List[str] = []
        self.sa_status: Dict[str, dict] = {}
        self.summary_parts: Optional[Tuple[int, int]] = None
        self.mounts: Dict[str, str] = {}
        self.mount_failures: List[dict] = []
        self.writes: Dict[str, dict] = {}
        self.readbacks: Dict[str, str] = {}
        self.installer_reason: Optional[str] = None
        self.installer_log_saved: Optional[str] = None
        self.selected_target: Optional[str] = None
        self.kernel_versions: List[str] = []
        self.installer_ok = False
        self.installer_failed = False
        self.installer_done = False
        self.installer_success_elapsed: Optional[float] = None
        self.target_boot_started = False
        self.target_boot_elapsed: Optional[float] = None
        self.boot_no = 0
        self.boot_kind = "pre"
        self._boot_has_linux = False
        self.panic_seen = False
        self.panic_in_installer = False
        self.init_exec_failed = False
        self.init_exec_failed_in_installer = False
        self.first_elapsed: Optional[float] = None
        self.last_elapsed: Optional[float] = None
        self.total_lines = 0
        self.nonempty_lines = 0

    # ---- 事件/里程碑记录 ----
    def _event(self, kind: str, mid: str, elapsed: float, wall: str, text: str) -> None:
        self.events.append(
            {
                "elapsed_s": round(elapsed, 3),
                "wall_time": wall,
                "line_no": self.line_no,
                "kind": kind,
                "id": mid,
                "text": text,
            }
        )

    def hit(self, mid: str, elapsed: float, wall: str, line: str) -> None:
        self.milestone_counts[mid] = self.milestone_counts.get(mid, 0) + 1
        if mid in self.milestones:
            return
        stage, label = MILESTONE_LABELS.get(mid, ("其他", mid))
        self.milestones[mid] = {
            "id": mid,
            "stage": stage,
            "label": label,
            "elapsed_s": round(elapsed, 3),
            "wall_time": wall,
            "line_no": self.line_no,
            "text": line[:400],
        }
        self._event("milestone", mid, elapsed, wall, line[:400])

    def error(self, eid: str, elapsed: float, wall: str, line: str, detail: str = "") -> None:
        item = {
            "id": eid,
            "elapsed_s": round(elapsed, 3),
            "wall_time": wall,
            "line_no": self.line_no,
            "text": line[:500],
            "detail": detail,
        }
        self.errors.append(item)
        self._event("error", eid, elapsed, wall, line[:500])

    # ---- 启动边界 ----
    def _new_boot(self, kind: str, elapsed: float) -> None:
        self.boot_no += 1
        self.boot_kind = kind
        self._boot_has_linux = False
        if kind == "target" and self.target_boot_elapsed is None:
            self.target_boot_elapsed = elapsed

    def process_line(self, raw_line: str, elapsed: float, wall: str) -> List[str]:
        """喂入一行；返回本行新命中的里程碑/错误 id 列表（用于控制台提示）。"""
        line = strip_ansi(raw_line).replace("\r", "").strip()
        self.line_no += 1
        self.total_lines += 1
        if not line:
            return []
        self.nonempty_lines += 1
        if self.first_elapsed is None:
            self.first_elapsed = elapsed
        self.last_elapsed = elapsed
        self._current_line = line
        new_hits: List[str] = []
        before = len(self.events)

        # 1) 启动边界识别
        if "EFI stub: Booting Linux Kernel" in line:
            if self.installer_done:
                was = self.target_boot_started
                self.target_boot_started = True
                self._new_boot("target", elapsed)
                if not was:
                    self.hit("target_boot_efi", elapsed, wall, line)
            else:
                self._new_boot("installer", elapsed)
                self.hit("installer_boot_efi", elapsed, wall, line)
        else:
            m_ver = LINUX_VERSION_RE.search(line)
            if m_ver:
                ver = m_ver.group(1)
                if self.boot_kind == "installer" and not self._boot_has_linux:
                    self.kernel_versions.append(ver)
                    self.hit("installer_kernel", elapsed, wall, line)
                elif self.boot_kind == "target" and not self._boot_has_linux:
                    self.kernel_versions.append(ver)
                    self.hit("target_kernel", elapsed, wall, line)
                else:
                    kind = "target" if self.installer_done else "installer"
                    self._new_boot(kind, elapsed)
                    self.kernel_versions.append(ver)
                    self.hit("target_kernel" if kind == "target" else "installer_kernel", elapsed, wall, line)
                self._boot_has_linux = True

        # 2) 安装器阶段
        if "=== Shuyuan OS installer" in line:
            self.hit("installer_banner", elapsed, wall, line)
        if "payload mounted:" in line:
            self.hit("installer_payload", elapsed, wall, line)
        if "payload file ok:" in line:
            self.hit("installer_payload_file", elapsed, wall, line)
        m = SY_TARGET_RE.search(line)
        if m:
            self.selected_target = m.group(1)
            self.hit("installer_target", elapsed, wall, line)
        if "multiple NVMe disks found" in line:
            self._event("warning", "installer_multi_nvme", elapsed, wall, line[:400])
        if "Type INSTALL to erase" in line:
            self.hit("installer_confirm_prompt", elapsed, wall, line)
        if "partitioning /dev/" in line:
            self.hit("installer_partitioning", elapsed, wall, line)
        m = WRITE_RE.search(line)
        if m:
            pn, img, nbytes, dev = m.groups()
            self.writes[pn] = {"image": img, "bytes": int(nbytes), "dev": dev, "elapsed_s": round(elapsed, 3)}
            self.hit("installer_write_start", elapsed, wall, line)
            self._event("detail", f"installer_write_p{pn}", elapsed, wall, line[:400])
        m = READBACK_RE.search(line)
        if m:
            pn, sha = m.groups()
            self.readbacks[pn] = sha
            self.hit("installer_readback_ok", elapsed, wall, line)
            self._event("detail", f"installer_readback_p{pn}", elapsed, wall, line[:400])
        if "p7: userdata ext4 formatted and fsck clean" in line:
            self.hit("installer_p7_formatted", elapsed, wall, line)
        if "SY_INSTALL_OK" in line:
            self.installer_ok = True
            self.installer_done = True
            self.installer_success_elapsed = elapsed
            self.hit("installer_success", elapsed, wall, line)
        m = SY_FAIL_RE.search(line)
        if m:
            self.installer_failed = True
            self.installer_done = True
            self.installer_reason = m.group(1).strip()
            self.hit("installer_fail", elapsed, wall, line)
            self.error("installer_fail", elapsed, wall, line, self.installer_reason)
        if "SY_LOG_SAVED" in line:
            s = line.split("SY_LOG_SAVED", 1)[1].strip()
            self.installer_log_saved = s
            self.hit("installer_log_saved", elapsed, wall, line)

        # 3) 目标系统启动阶段
        after_install_done = self.installer_done
        if NVME_RE.search(line) and after_install_done:
            self.hit("target_nvme_partitions", elapsed, wall, line)
        if "Run /init as init process" in line:
            if after_install_done:
                self.hit("target_root", elapsed, wall, line)
            else:
                self.hit("installer_init", elapsed, wall, line)
        if "Start init first stage" in line and after_install_done:
            self.hit("target_init_first", elapsed, wall, line)
        if "Start init second stage" in line and after_install_done:
            self.hit("target_init_second", elapsed, wall, line)
        m = MOUNT_OK_RE.search(line)
        if m and after_install_done:
            dev, mp = m.groups()
            if mp in ("/usr", "/vendor", "/data"):
                self.mounts[mp] = dev
                self.hit(
                    {"usr": "target_mount_usr", "vendor": "target_mount_vendor", "data": "target_mount_data"}[mp.strip("/")],
                    elapsed,
                    wall,
                    line,
                )
        m = MOUNT_FAIL_RE.search(line)
        if m and after_install_done:
            dev, mp, err = m.groups()
            self.mount_failures.append(
                {"device": dev, "mount": mp, "err": err, "elapsed_s": round(elapsed, 3), "text": line[:400]}
            )
            self._event("error", "target_mount_failed", elapsed, wall, line[:400])
        if "[shuyuan-status]" in line:
            self.verify_lines.append(line)
            m = SA_RE.search(line)
            if m:
                sid, name, present, ready, ret = m.groups()
                self.sa_status[name] = {
                    "sa_id": int(sid),
                    "present": int(present),
                    "ready": int(ready),
                    "ret": int(ret),
                    "elapsed_s": round(elapsed, 3),
                }
                if len(self.sa_status) == 1:
                    self._event("detail", "target_verify_sa_start", elapsed, wall, line[:400])
            m = SUMMARY_RE.search(line)
            if m:
                self.summary_parts = (int(m.group(1)), int(m.group(2)))
                self.hit("target_verify_summary", elapsed, wall, line)
        if re.search(r"(?i)(boot\s*completed|bootevent[^\n]*boot\.completed|boot complete)", line):
            if after_install_done:
                self.hit("target_boot_complete", elapsed, wall, line)

        # 4) 全局失败/告警
        if "Kernel panic" in line:
            self.panic_seen = True
            if not self.installer_done:
                self.panic_in_installer = True
            self.error("kernel_panic", elapsed, wall, line)
        if 'Failed to exec "/bin/init"' in line:
            self.init_exec_failed = True
            if not self.installer_done:
                self.init_exec_failed_in_installer = True
            self.error("init_exec_failed", elapsed, wall, line)
        if re.search(r"avc:\s*denied", line, re.I):
            self.avc_total += 1
            if len(self.avc_denied) < 100:
                self.avc_denied.append(line[:400])
            if "selinux_avc" not in self.milestone_counts:
                self.milestone_counts["selinux_avc"] = 0
                self._event("warning", "selinux_avc", elapsed, wall, line[:400])
            self.milestone_counts["selinux_avc"] = self.avc_total
        if SUSPECT_RE.search(line):
            # 避免把已记录的关键行重复计入可疑列表也无妨，报告只取前若干条
            if not any(k in line for k in ("SY_INSTALL_OK", "SY_INSTALL_FAIL")):
                self.suspects_total += 1
                if len(self.suspects) < 400:
                    self.suspects.append(
                        {"elapsed_s": round(elapsed, 3), "line_no": self.line_no, "text": line[:400]}
                    )

        for e in self.events[before:]:
            if e["kind"] in ("milestone", "error"):
                new_hits.append(e["id"])
        return new_hits

    # ---- 汇总判定 ----
    def build_summary(self, stop_reason: str = "eof") -> dict:
        def has(mid: str) -> bool:
            return mid in self.milestones

        summary_text = None
        if self.summary_parts is not None:
            summary_text = f"{self.summary_parts[0]}/{self.summary_parts[1]} ready"
        summary_ok = self.summary_parts == (5, 5)
        summary_captured = has("target_verify_summary")

        checks: List[dict] = []
        for mid in INSTALL_REQUIRED:
            ok = has(mid)
            stage, label = MILESTONE_LABELS[mid]
            checks.append({"id": mid, "stage": stage, "label": label, "required": True, "ok": ok})
        for mid in TARGET_REQUIRED:
            ok = has(mid)
            if mid == "target_verify_summary":
                ok = has(mid) and summary_ok
            stage, label = MILESTONE_LABELS[mid]
            checks.append({"id": mid, "stage": stage, "label": label, "required": True, "ok": ok})

        missing_install = [m for m in INSTALL_REQUIRED if not has(m)]
        missing_target = [m for m in TARGET_REQUIRED if not has(m)]

        # 判定
        if self.installer_failed or (self.panic_seen and self.panic_in_installer) or self.init_exec_failed_in_installer:
            verdict = "FAIL_INSTALL"
            verdict_label = "安装阶段失败"
        elif not self.installer_ok:
            verdict = "INCOMPLETE_INSTALL"
            verdict_label = "安装未完成（未看到 SY_INSTALL_OK / SY_INSTALL_FAIL）"
        elif self.panic_seen or self.init_exec_failed:
            verdict = "FAIL_TARGET_BOOT"
            verdict_label = "目标系统启动失败（Kernel panic 或 /bin/init 执行失败）"
        elif not has("target_kernel") and not has("target_root") and not self.target_boot_started:
            verdict = "PENDING_TARGET_BOOT"
            verdict_label = "安装成功，但尚未抓取到目标系统重启启动"
        elif summary_captured and not summary_ok:
            verdict = "FAIL_TARGET_VERIFY"
            verdict_label = "目标系统已启动，但 shuyuan_status 自证未通过"
        elif not missing_install and not missing_target and summary_ok and self.installer_ok:
            verdict = "PASS_P0"
            verdict_label = "P0 真机试跑通过：安装成功、目标系统启动并自证 5/5 ready"
        else:
            verdict = "PARTIAL_TARGET_BOOT"
            verdict_label = "安装成功，但目标系统启动阶段证据不完整"

        if verdict == "PASS_P0":
            exit_code = 0
        elif verdict in ("FAIL_INSTALL", "FAIL_TARGET_BOOT", "FAIL_TARGET_VERIFY"):
            exit_code = 1
        else:
            exit_code = 2

        problems: List[str] = []
        if self.installer_reason:
            problems.append(f"安装器失败原因：{self.installer_reason}")
        if self.installer_log_saved:
            problems.append(f"安装器已落盘失败报告：{self.installer_log_saved}")
        for e in self.errors:
            if e["id"] in ("kernel_panic", "init_exec_failed"):
                problems.append(f"{e['id']}（第 {e['line_no']} 行）：{e['text']}")
        for mf in self.mount_failures:
            problems.append(f"挂载失败：{mf['device']} -> {mf['mount']} err={mf['err']}")
        if self.summary_parts is not None and not summary_ok:
            problems.append(f"shuyuan_status 自证未满 5/5：summary={summary_text}")
        if self.avc_total:
            problems.append(f"SELinux AVC denied {self.avc_total} 条（首条：{self.avc_denied[0][:200]}）")
        if verdict in ("FAIL_INSTALL", "INCOMPLETE_INSTALL"):
            if missing_install:
                problems.append("安装阶段缺少里程碑：" + ", ".join(missing_install))
        elif verdict in ("PENDING_TARGET_BOOT", "PARTIAL_TARGET_BOOT", "FAIL_TARGET_BOOT", "FAIL_TARGET_VERIFY"):
            if missing_target and verdict != "PENDING_TARGET_BOOT":
                problems.append("目标系统阶段缺少里程碑或未通过：" + ", ".join(missing_target))
        if self.sa_status and len(self.sa_status) < 5:
            problems.append(f"shuyuan_status 仅捕获 {len(self.sa_status)} 个 SA 明细行（期望 5 个）")
        if verdict == "PASS_P0" and self.avc_total:
            # P0 可以带 AVC 通过，但把 AVC 记为待查项
            pass
        if stop_reason in ("max_duration", "idle_timeout", "operator_interrupted", "serial_error"):
            if verdict != "PASS_P0":
                problems.append(f"抓取提前结束：stop_reason={stop_reason}")

        def dt(a: Optional[str], b: Optional[str]) -> Optional[float]:
            if a is None or b is None:
                return None
            ta = self.milestones.get(a, {}).get("elapsed_s")
            tb = self.milestones.get(b, {}).get("elapsed_s")
            if ta is None or tb is None or tb < ta:
                return None
            return round(tb - ta, 3)

        timings = {
            "installer_banner_to_success_s": dt("installer_banner", "installer_success"),
            "installer_kernel_to_success_s": dt("installer_kernel", "installer_success"),
            "operator_gap_success_to_target_kernel_s": dt("installer_success", "target_kernel"),
            "target_kernel_to_init_first_s": dt("target_kernel", "target_init_first"),
            "target_kernel_to_init_second_s": dt("target_kernel", "target_init_second"),
            "target_kernel_to_verify_summary_s": dt("target_kernel", "target_verify_summary"),
        }

        return {
            "schema": "shuyuan-hw-trial-capture-summary-v1",
            "tool_version": VERSION,
            "mode": "replay" if self.replay else "live",
            "stop_reason": stop_reason,
            "verdict": verdict,
            "verdict_label": verdict_label,
            "exit_code": exit_code,
            "p0_pass": verdict == "PASS_P0",
            "installer_ok": self.installer_ok,
            "installer_failed": self.installer_failed,
            "installer_fail_reason": self.installer_reason,
            "installer_log_saved": self.installer_log_saved,
            "target_boot_started": self.target_boot_started,
            "selected_target": self.selected_target,
            "kernel_versions": self.kernel_versions,
            "summary": summary_text,
            "sha256_captures": self.sa_status,
            "mounts": self.mounts,
            "mount_failures": self.mount_failures,
            "writes": self.writes,
            "readbacks": self.readbacks,
            "checks": checks,
            "missing_install": missing_install,
            "missing_target": missing_target,
            "timings": timings,
            "problems": problems,
            "counts": {
                "lines": self.total_lines,
                "nonempty_lines": self.nonempty_lines,
                "milestones": len(self.milestones),
                "errors": len(self.errors),
                "suspects": self.suspects_total,
                "avc_denied": self.avc_total,
            },
            "errors": self.errors,
            "milestones": list(self.milestones.values()),
        }

    def build_timeline(self) -> dict:
        return {
            "schema": "shuyuan-hw-trial-capture-timeline-v1",
            "tool_version": VERSION,
            "mode": "replay" if self.replay else "live",
            "events": self.events,
            "milestones": list(self.milestones.values()),
            "errors": self.errors,
            "suspects": self.suspects[:60],
            "avc_denied": self.avc_denied[:40],
            "suspects_total": self.suspects_total,
            "avc_denied_total": self.avc_total,
            "verify_lines": self.verify_lines[:200],
        }


def render_report(meta: dict, summary: dict, timeline: dict) -> str:
    def fmt_t(t: Optional[float]) -> str:
        if t is None:
            return "—"
        return f"+{t:.3f}s"

    lines: List[str] = []
    lines.append("# 枢元 OS 真机试跑全流程抓取报告")
    lines.append("")
    lines.append(f"- 运行 ID：`{meta.get('run_id', '-')}`")
    lines.append(f"- 模式：`{meta.get('mode', '-')}`（仅硬件试跑抓取，不是 QEMU 回归）")
    lines.append(f"- 开始：{meta.get('started_at', '-')}　结束：{meta.get('ended_at', '-')}")
    lines.append(f"- 串口：`{meta.get('port', '-')}` @ `{meta.get('baud', '-')}` 8N1（只读被动采集）")
    lines.append(f"- 抓取停止原因：`{summary.get('stop_reason', '-')}`")
    if meta.get("image_path"):
        lines.append(
            f"- 镜像：`{meta['image_path']}`（{meta.get('image_size', '?')} B，SHA-256 `{meta.get('image_sha256', '?')}`）"
        )
    lines.append(f"- 仓库提交：`{meta.get('git_commit', 'unknown')}`　主机：`{meta.get('host', '-')}`")
    lines.append("")
    lines.append("## 判定")
    lines.append("")
    lines.append(f"**`{summary['verdict']}` — {summary['verdict_label']}**")
    lines.append("")
    lines.append(f"- P0 通过：{'是' if summary.get('p0_pass') else '否'}　退出码：{summary['exit_code']}")
    lines.append(f"- 安装：{'成功' if summary.get('installer_ok') else ('失败' if summary.get('installer_failed') else '未完成')}")
    if summary.get("installer_fail_reason"):
        lines.append(f"- 安装失败原因：{summary['installer_fail_reason']}")
    if summary.get("installer_log_saved"):
        lines.append(f"- 安装器落盘报告：`{summary['installer_log_saved']}`")
    lines.append(f"- 目标系统 shuyuan_status：`{summary.get('summary') or '未捕获'}`")
    if summary.get("selected_target"):
        lines.append(f"- 安装目标盘：`{summary['selected_target']}`")
    if summary.get("kernel_versions"):
        lines.append(f"- 捕获内核版本：{', '.join(summary['kernel_versions'])}")
    lines.append("")

    lines.append("## 问题与缺项")
    lines.append("")
    if summary.get("problems"):
        for p in summary["problems"]:
            lines.append(f"- {p}")
    else:
        lines.append("- 未发现阻断性问题。")
    if summary.get("missing_install") and summary.get("verdict") not in ("INCOMPLETE_INSTALL", "FAIL_INSTALL"):
        lines.append("- 安装阶段未捕获（非必需或未触发）：" + ", ".join(summary["missing_install"]))
    if summary.get("missing_target") and summary.get("verdict") in ("PASS_P0",):
        lines.append("- 目标阶段未捕获（非必需）：" + ", ".join(summary["missing_target"]))
    lines.append("")

    lines.append("## 阶段时间线")
    lines.append("")
    lines.append("| 时间 | 阶段 | 里程碑 | 证据（截断） |")
    lines.append("| :--- | :--- | :--- | :--- |")
    for m in summary.get("milestones", []):
        ev = str(m.get("text", "")).replace("|", "\\|")
        if len(ev) > 160:
            ev = ev[:160] + "…"
        lines.append(f"| {fmt_t(m.get('elapsed_s'))} | {m.get('stage')} | {m.get('label')}（`{m.get('id')}`） | `{ev}` |")
    if not summary.get("milestones"):
        lines.append("| — | — | 未捕获任何里程碑 | — |")
    lines.append("")

    lines.append("## 必查项清单")
    lines.append("")
    lines.append("| 阶段 | 检查项 | 结果 |")
    lines.append("| :--- | :--- | :--- |")
    for c in summary.get("checks", []):
        lines.append(f"| {c['stage']} | {c['label']}（`{c['id']}`） | {'✅ 通过' if c['ok'] else '❌ 缺失'} |")
    lines.append("")

    lines.append("## 挂载 / 写入 / 自证明细")
    lines.append("")
    if summary.get("mounts"):
        for mp, dev in summary["mounts"].items():
            lines.append(f"- `{mp}` ← `{dev}`")
    else:
        lines.append("- 未捕获目标系统挂载成功行（期望 `/usr` `/vendor` `/data`）")
    if summary.get("writes"):
        for pn, w in sorted(summary["writes"].items(), key=lambda kv: int(kv[0])):
            rb = summary.get("readbacks", {}).get(pn)
            lines.append(f"- p{pn}：写入 `{w['image']}`（{w['bytes']} B -> `{w['dev']}`），读回 `{rb or '未捕获'}`")
    if summary.get("sha256_captures"):
        for name, st in summary["sha256_captures"].items():
            lines.append(
                f"- SA {st['sa_id']} `{name}`：present={st['present']} ready={st['ready']} ret={st['ret']}"
            )
    if summary.get("timings"):
        for k, v in summary["timings"].items():
            if v is not None:
                lines.append(f"- 耗时 `{k}` = {v}s")
    lines.append("")

    lines.append("## 可疑 / 报错行摘录")
    lines.append("")
    suspects = timeline.get("suspects", [])
    counts = summary.get("counts", {})
    suspects_total = int(counts.get("suspects", timeline.get("suspects_total", len(suspects))))
    if suspects:
        shown = suspects[:40]
        for s in shown:
            txt = str(s.get("text", "")).replace("`", "'")
            lines.append(f"- {fmt_t(s.get('elapsed_s'))}（第 {s.get('line_no')} 行）`{txt}`")
        if suspects_total > len(shown):
            lines.append(
                f"- …其余 {suspects_total - len(shown)} 条：`timeline.json` 保留前 {len(suspects)} 条，完整内容见 `serial.log`"
            )
    elif suspects_total:
        lines.append(
            f"- `timeline.json` 未保留可疑/报错行摘录（摘要记录 {suspects_total} 条，完整内容见 `serial.log`）"
        )
    else:
        lines.append("- 未捕获可疑/报错行。")
    avc_lines = timeline.get("avc_denied", [])
    avc_total = int(counts.get("avc_denied", timeline.get("avc_denied_total", len(avc_lines))))
    if avc_total:
        lines.append("")
        first = avc_lines[0][:200] if avc_lines else "未保留样本"
        note = ""
        if avc_total > len(avc_lines):
            note = f"；`timeline.json` 保留前 {len(avc_lines)} 条，完整内容见 `serial.log`"
        lines.append(f"- SELinux AVC denied 共 {avc_total} 条（首条：`{first}`{note}）")
    lines.append("")

    lines.append("## 证据文件")
    lines.append("")
    lines.append("- `serial.raw.log`：串口原始字节")
    lines.append("- `serial.log`：带时间戳文本日志")
    lines.append("- `timeline.json`：里程碑/错误/可疑行时间线")
    lines.append("- `summary.json`：机器可读判定摘要")
    lines.append("- `capture-meta.json`：运行元数据")
    lines.append("")
    lines.append("## 边界")
    lines.append("")
    lines.append("- 本工具仅用于 3A6000 真机试跑抓取；只读串口、不发送任何指令、不写目标盘、不执行安装动作。")
    lines.append("- `operator_gap_success_to_target_kernel_s` 包含人工拔 U 盘/上电时间，不是纯启动耗时。")
    lines.append("- 未捕获到的阶段不等于一定失败，可能是操作/抓取提前结束或串口未输出；需结合原始串口日志复核。")
    lines.append("")
    return "\n".join(lines)


def collect_meta(args: argparse.Namespace, run_id: str, mode: str) -> dict:
    repo_root = Path(__file__).resolve().parents[2]
    meta: dict = {
        "schema": "shuyuan-hw-trial-capture-meta-v1",
        "tool_version": VERSION,
        "run_id": run_id,
        "mode": mode,
        "started_at": now_iso(),
        "ended_at": None,
        "host": socket.gethostname(),
        "platform": platform.platform(),
        "python": sys.version.split()[0],
        "git_commit": git_commit(repo_root),
        "port": getattr(args, "port", None),
        "baud": getattr(args, "baud", None),
        "label": getattr(args, "label", None),
        "replay_inputs": getattr(args, "replay", None),
        "image_path": None,
        "image_size": None,
        "image_sha256": None,
        "image_sidecar_sha256": None,
        "image_sidecar_match": None,
    }
    img = getattr(args, "image", None)
    if img:
        p = Path(img).expanduser().resolve()
        meta["image_path"] = str(p)
        if p.is_file():
            meta["image_size"] = p.stat().st_size
            meta["image_sha256"] = sha256_file(p)
            side = p.with_name(p.name + ".sha256")
            if side.is_file():
                text = side.read_text(encoding="utf-8", errors="replace").strip().split()
                if text:
                    side_hash = text[0].lower()
                    meta["image_sidecar_sha256"] = side_hash
                    meta["image_sidecar_match"] = side_hash == meta["image_sha256"]
        else:
            print(f"[warn] --image 不存在或不是文件：{p}", file=sys.stderr)
    return meta


class RunWriter:
    """线程内直接写原始字节 + 带时间戳文本，并把每个完整行回调给分析器。"""

    def __init__(self, run_dir: Path, t0: float) -> None:
        self.run_dir = run_dir
        run_dir.mkdir(parents=True, exist_ok=False)
        self.raw_f = None
        self.txt_f = None
        try:
            self.raw_f = (run_dir / "serial.raw.log").open("ab")
            self.txt_f = (run_dir / "serial.log").open("w", encoding="utf-8", newline="\n")
        except Exception:
            for f in (self.raw_f, self.txt_f):
                if f is not None:
                    try:
                        f.close()
                    except OSError:
                        pass
            shutil.rmtree(run_dir, ignore_errors=True)
            raise
        self._buf = b""
        self.t0 = t0

    def _emit_line(self, raw_line: bytes, on_line=None) -> None:
        text = raw_line.decode("utf-8", errors="replace").replace("\r", "")
        clean = strip_ansi(text)
        elapsed = mono() - self.t0
        self.txt_f.write(f"[+{elapsed:010.3f}] {clean}\n")
        self.txt_f.flush()
        if clean.strip() and on_line is not None:
            on_line(clean, elapsed, now_iso())

    def write_bytes(self, data: bytes, on_line=None) -> None:
        if not data:
            return
        self.raw_f.write(data)
        self.raw_f.flush()
        self._buf += data
        while b"\n" in self._buf:
            raw_line, self._buf = self._buf.split(b"\n", 1)
            self._emit_line(raw_line, on_line)

    def close(self, on_line=None) -> None:
        if self._buf:
            self._emit_line(self._buf, on_line)
            self._buf = b""
        self.raw_f.flush()
        self.raw_f.close()
        self.txt_f.flush()
        self.txt_f.close()


def validate_run_id(run_id: str) -> str:
    if not RUN_ID_RE.fullmatch(run_id):
        raise ValueError(
            "非法 run-id：必须只含字母/数字/点/下划线/连字符、以字母或数字开头且长度 1-81："
            f"{run_id!r}"
        )
    return run_id


def unique_run_dir(out_root: Path, run_id: str) -> Path:
    run_id = validate_run_id(run_id)
    out_root = Path(out_root).resolve()
    base = out_root / run_id
    # 悬空符号链接的 exists() 为 False，但随后 mkdir 会 FileExistsError；用 lexists 覆盖所有占位项。
    if not os.path.lexists(base):
        return base
    for i in range(2, 1000):
        cand = out_root / f"{run_id}-{i}"
        if not os.path.lexists(cand):
            return cand
    raise RuntimeError("无法生成唯一运行目录")


CAPTURE_FILES = [
    "serial.raw.log",
    "serial.log",
    "timeline.json",
    "summary.json",
    "capture-meta.json",
    "report.md",
]
DEFAULT_REPO_LOG_DIR = "hardware-trial-logs"
REPO_LOG_MAX_BYTES = 50 * 1024 * 1024


def _git(repo_root: Path, args: List[str]) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env.setdefault("GIT_TERMINAL_PROMPT", "0")
    return subprocess.run(
        ["git", "-C", str(repo_root)] + args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        env=env,
    )


def _first_line(text: str) -> str:
    line = (text or "").strip().splitlines()
    return line[0][:400] if line else ""


def _open_regular_no_follow(path: Path) -> Tuple[int, int]:
    """打开抓取文件并拒绝符号链接/硬链接/非普通文件；不存在返回 (-1, 0)。"""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return -1, 0
    if stat.S_ISLNK(st.st_mode):
        raise ValueError(f"抓取文件是符号链接（拒绝上传）：{path.name}")
    if not stat.S_ISREG(st.st_mode):
        raise ValueError(f"抓取文件不是普通文件（拒绝上传）：{path.name}")
    if st.st_nlink > 1:
        raise ValueError(f"抓取文件是硬链接（link count {st.st_nlink}，拒绝上传）：{path.name}")
    try:
        fd = os.open(str(path), os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            raise ValueError(f"抓取文件是符号链接（拒绝上传）：{path.name}") from None
        if exc.errno == errno.ENOENT:
            return -1, 0
        raise
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        os.close(fd)
        raise ValueError(f"抓取文件不是普通文件（拒绝上传）：{path.name}")
    if st.st_nlink > 1:
        os.close(fd)
        raise ValueError(f"抓取文件是硬链接（link count {st.st_nlink}，拒绝上传）：{path.name}")
    return fd, st.st_size


def upload_run_to_repo(
    run_dir: Path,
    repo_root: Path,
    subdir: str = DEFAULT_REPO_LOG_DIR,
    no_push: bool = False,
    max_bytes: int = REPO_LOG_MAX_BYTES,
) -> dict:
    """把整份抓取目录（6 份原始文件原样）复制到仓库日志目录并 commit/push。"""
    result = {
        "ok": False,
        "repo_rel": None,
        "commit": None,
        "branch": None,
        "bytes": None,
        "pushed": False,
        "error": None,
    }
    dest: Optional[Path] = None
    dest_created = False
    committed = False
    rel = ""
    try:
        run_dir = Path(run_dir).resolve()
        repo_root = Path(repo_root).resolve()
        raw_sub = str(subdir or "").strip().replace("\\", "/")
        if (
            not raw_sub
            or raw_sub.startswith("/")
            or Path(raw_sub).is_absolute()
            or re.match(r"^[A-Za-z]:", raw_sub)
        ):
            raise ValueError(f"非法的仓库日志目录：{subdir!r}（必须是仓库内相对路径）")
        parts = [p for p in raw_sub.split("/") if p]
        if not parts or any(p == ".." for p in parts):
            raise ValueError(f"非法的仓库日志目录：{subdir!r}（必须是仓库内相对路径）")
        sub = "/".join(parts)
        missing = []
        total_bytes = 0
        for f in CAPTURE_FILES:
            fd, fsize = _open_regular_no_follow(run_dir / f)
            if fd < 0:
                missing.append(f)
                continue
            os.close(fd)
            total_bytes += fsize
        if missing:
            raise ValueError("抓取目录缺少文件：" + ", ".join(missing))
        if total_bytes > max_bytes:
            raise ValueError(
                f"整份日志 {total_bytes} B 超过上限 {max_bytes} B（可用 --repo-log-dir 调整目录，或只保留本地）"
            )
        chk = _git(repo_root, ["rev-parse", "--is-inside-work-tree"])
        if chk.returncode != 0 or chk.stdout.strip() != "true":
            raise RuntimeError(f"不是 git 仓库：{repo_root}（{_first_line(chk.stderr)}）")

        logs_root = repo_root / sub
        logs_root.mkdir(parents=True, exist_ok=True)
        dest = logs_root / run_dir.name
        # 悬空符号链接 exists() 为 False，旧实现会选中同名 dest 后 os.mkdir 失败；
        # lexists 把有效/悬空链接都视为占位并顺延到 -2。
        if os.path.lexists(dest):
            for i in range(2, 1000):
                cand = logs_root / f"{run_dir.name}-{i}"
                if not os.path.lexists(cand):
                    dest = cand
                    break
            else:
                raise RuntimeError(f"无法在 {logs_root} 下生成唯一目录")
        # 只复制 6 份白名单证据，不 copytree：避免抓取目录里夹带的额外文件/子目录/符号链接
        # 被 dereference 后连同宿主文件一起提交推送到仓库。
        os.mkdir(dest)
        dest_created = True
        rel = dest.relative_to(repo_root).as_posix()
        for f in CAPTURE_FILES:
            fd, _ = _open_regular_no_follow(run_dir / f)
            if fd < 0:
                raise ValueError(f"抓取文件在上传前消失：{f}")
            with os.fdopen(fd, "rb") as fin, open(dest / f, "xb") as fout:
                shutil.copyfileobj(fin, fout)
        result["repo_rel"] = rel
        result["bytes"] = total_bytes

        add = _git(repo_root, ["add", "--", rel])
        if add.returncode != 0:
            raise RuntimeError(f"git add 失败：{_first_line(add.stderr) or _first_line(add.stdout)}")
        for f in CAPTURE_FILES:
            ls = _git(repo_root, ["ls-files", "--error-unmatch", f"{rel}/{f}"])
            if ls.returncode != 0:
                raise RuntimeError(f"{rel}/{f} 未被 git 暂存（是否被 .gitignore 忽略）")
        staged = _git(repo_root, ["diff", "--cached", "--quiet", "--", rel])
        if staged.returncode not in (0, 1):
            raise RuntimeError(f"git diff 失败：{_first_line(staged.stderr)}")
        if staged.returncode == 1:
            verdict = "unknown"
            try:
                summary = json.loads((run_dir / "summary.json").read_text(encoding="utf-8"))
                verdict = summary.get("verdict", "unknown")
            except Exception:
                pass
            meta = {}
            try:
                meta = json.loads((run_dir / "capture-meta.json").read_text(encoding="utf-8"))
            except Exception:
                pass
            commit_msg = (
                f"hardware-trial-logs: add {dest.name} (verdict={verdict})"
            )
            detail = (
                f"mode={meta.get('mode', 'unknown')}; label={meta.get('label') or 'none'}; "
                f"stop_reason={meta.get('stop_reason', 'unknown')}; files={'+'.join(CAPTURE_FILES)}"
            )
            cm = _git(repo_root, ["commit", "--only", "-m", commit_msg, "-m", detail, "--", rel])
            if cm.returncode != 0:
                raise RuntimeError(f"git commit 失败：{_first_line(cm.stderr) or _first_line(cm.stdout)}")
            committed = True
        else:
            committed = True
        rev = _git(repo_root, ["rev-parse", "--short", "HEAD"])
        result["commit"] = rev.stdout.strip() if rev.returncode == 0 else None
        br = _git(repo_root, ["rev-parse", "--abbrev-ref", "HEAD"])
        branch = br.stdout.strip() if br.returncode == 0 else "HEAD"
        result["branch"] = branch

        if no_push:
            result["ok"] = True
            return result
        target_branch = branch if branch != "HEAD" else "HEAD"
        push = _git(repo_root, ["push", "origin", target_branch])
        if push.returncode != 0:
            result["error"] = f"git push 失败（本地已提交，未推送）：{_first_line(push.stderr) or _first_line(push.stdout)}"
            return result
        result["pushed"] = True
        result["ok"] = True
        return result
    except Exception as exc:
        result["error"] = str(exc)
        if dest is not None and dest_created and not committed:
            try:
                _git(repo_root, ["reset", "-q", "--", rel])
            except Exception:
                pass
            try:
                if dest.exists():
                    shutil.rmtree(dest)
            except Exception:
                pass
        return result


def maybe_upload_capture(run_dir: Path, args: argparse.Namespace, live: bool) -> Optional[dict]:
    flag = getattr(args, "repo_upload", None)
    # live 默认上传整份日志；replay 默认不污染仓库，只有显式 --upload-repo 才上传
    do_upload = (True if flag is None else bool(flag)) if live else bool(flag)
    if not do_upload:
        return None
    repo_root = (
        Path(args.repo_root).expanduser().resolve()
        if getattr(args, "repo_root", None)
        else Path(__file__).resolve().parents[2]
    )
    subdir = getattr(args, "repo_log_dir", DEFAULT_REPO_LOG_DIR) or DEFAULT_REPO_LOG_DIR
    no_push = os.environ.get("SY_LOG_NO_PUSH", "0") == "1"
    res = upload_run_to_repo(run_dir, repo_root, subdir=subdir, no_push=no_push)
    if res.get("ok"):
        suffix = "pushed=false(SY_LOG_NO_PUSH=1)" if no_push else "pushed=true"
        print(
            f"SY_LOG_UPLOADED backend=repo dir={res.get('repo_rel')} commit={res.get('commit')} "
            f"branch={res.get('branch')} bytes={res.get('bytes')} {suffix}",
            flush=True,
        )
    else:
        print(
            f"[repo-upload] 上传仓库失败：{res.get('error')}（本地完整证据仍保留在 {run_dir}）",
            file=sys.stderr,
            flush=True,
        )
    return res


def finalize_and_write(run_dir: Path, meta: dict, analyzer: Analyzer, stop_reason: str) -> dict:
    summary = analyzer.build_summary(stop_reason)
    timeline = analyzer.build_timeline()
    meta["ended_at"] = now_iso()
    meta["stop_reason"] = stop_reason
    meta["counts"] = summary["counts"]
    outputs = [
        ("summary.json", json.dumps(summary, ensure_ascii=False, indent=2)),
        ("timeline.json", json.dumps(timeline, ensure_ascii=False, indent=2)),
        ("capture-meta.json", json.dumps(meta, ensure_ascii=False, indent=2)),
        ("report.md", render_report(meta, summary, timeline)),
    ]
    written: List[Path] = []
    for name, content in outputs:
        path = run_dir / name
        try:
            path.write_text(content, encoding="utf-8")
        except OSError:
            # 磁盘满/权限变化等导致报告写到一半时，清理本次已写出的半成品文件，
            # 避免留下貌似完整的 JSON/Markdown；串口原始日志由调用方决定保留或回滚。
            for leftover in [path] + written:
                try:
                    leftover.unlink()
                except OSError:
                    pass
            raise
        written.append(path)
    return summary


def run_replay(args: argparse.Namespace) -> int:
    replay_paths = [Path(name) for name in args.replay]
    for p in replay_paths:
        if not p.is_file():
            print(f"[error] replay 文件不存在或不是普通文件：{p}", file=sys.stderr)
            return 3
    run_id = args.run_id or ("replay-" + time.strftime("%Y%m%d-%H%M%S"))
    out_root = Path(args.out).expanduser().resolve() if args.out else (Path(__file__).resolve().parents[2] / "release" / "hardware-trial")
    run_dir = unique_run_dir(out_root, run_id)
    meta = collect_meta(args, run_dir.name, "replay")
    analyzer = Analyzer(replay=True)
    read_failed = False
    try:
        run_dir.mkdir(parents=True, exist_ok=False)
    except OSError as exc:
        print(f"[error] 无法创建 replay 运行目录 {run_dir}: {exc}", file=sys.stderr)
        return 3
    try:
        with (run_dir / "serial.raw.log").open("wb") as raw_f, \
                (run_dir / "serial.log").open("w", encoding="utf-8", newline="\n") as txt_f:
            seq = 0
            for p in replay_paths:
                try:
                    data = p.read_bytes()
                except OSError as exc:
                    print(f"[error] 读取 replay 文件失败：{p}: {exc}", file=sys.stderr)
                    read_failed = True
                    break
                raw_f.write(data)
                text = data.decode("utf-8", errors="replace")
                for raw in text.splitlines():
                    clean = raw.replace("\r", "")
                    if not clean.strip():
                        continue
                    seq += 1
                    elapsed = seq * 0.001  # 回放无真实时间，使用合成序号时间轴（报告中会标注 replay）
                    wall = "replay"
                    if args.verbose:
                        print(clean)
                    hits = analyzer.process_line(clean, elapsed, wall)
                    txt_f.write(f"[+{elapsed:010.3f}] {clean}\n")
                    for h in hits:
                        if args.verbose:
                            print(f"  >>> {h}", file=sys.stderr)
            raw_f.flush()
            txt_f.flush()
    except OSError as exc:
        print(f"[error] 写入 replay 运行目录失败：{run_dir}: {exc}", file=sys.stderr)
        shutil.rmtree(run_dir, ignore_errors=True)
        return 3
    if read_failed:
        # 输入在任何分析前就已确认存在；中途读失败不留空壳运行目录，避免与真实抓取混淆。
        shutil.rmtree(run_dir, ignore_errors=True)
        return 3
    try:
        summary = finalize_and_write(run_dir, meta, analyzer, "replay_eof")
    except OSError as exc:
        print(f"[error] 写入 replay 运行目录失败：{run_dir}: {exc}", file=sys.stderr)
        shutil.rmtree(run_dir, ignore_errors=True)
        return 3
    print(f"\n[replay] verdict={summary['verdict']}  exit={summary['exit_code']}  report={run_dir / 'report.md'}")
    print(f"[replay] problems: {len(summary['problems'])}")
    for p in summary["problems"][:8]:
        print(f"  - {p}")
    maybe_upload_capture(run_dir, args, live=False)
    return int(summary["exit_code"])


def run_live(args: argparse.Namespace) -> int:
    try:
        import serial  # type: ignore
        from serial.tools import list_ports  # type: ignore
    except Exception as exc:  # pragma: no cover - depends on host
        print(
            "[error] 实时串口抓取需要 pyserial：请先运行 `python -m pip install pyserial`。\n"
            f"        详细错误：{exc}",
            file=sys.stderr,
        )
        return 3

    if args.list_ports:
        ports = list(list_ports.comports())
        if not ports:
            print("未发现串口设备。")
        for p in ports:
            print(f"{p.device}\t{p.description}\t{p.hwid}")
        return 0

    if not args.port:
        print("[error] 请用 --port 指定串口（例如 COM5 或 /dev/ttyUSB0）；可先用 --list-ports 查看。", file=sys.stderr)
        return 3

    out_root = Path(args.out).expanduser().resolve() if args.out else (Path(__file__).resolve().parents[2] / "release" / "hardware-trial")
    run_id = args.run_id or ("hw-trial-" + time.strftime("%Y%m%d-%H%M%S"))
    run_dir = unique_run_dir(out_root, run_id)
    meta = collect_meta(args, run_dir.name, "live")

    try:
        ser = serial.Serial(args.port, args.baud, timeout=0.2)
    except Exception as exc:
        print(f"[error] 打开串口 {args.port} @ {args.baud} 失败：{exc}", file=sys.stderr)
        return 3

    start = mono()
    try:
        writer = RunWriter(run_dir, start)
    except OSError as exc:
        try:
            ser.close()
        except Exception:
            pass
        print(f"[error] 无法创建 live 运行目录 {run_dir}: {exc}", file=sys.stderr)
        return 3
    analyzer = Analyzer(replay=False)
    last_data = start
    stop_reason = "operator_interrupted"
    serial_error = ""
    stop_evt = threading.Event()

    def stdin_forwarder() -> None:
        """把本机标准输入逐行转发到串口（用于在安装器提示里输入 INSTALL / 选择磁盘）。"""
        while not stop_evt.is_set():
            try:
                line = sys.stdin.readline()
            except Exception:
                break
            if line == "":
                break
            payload = line.rstrip("\r\n") + "\r\n"
            try:
                ser.write(payload.encode("utf-8", errors="ignore"))
                ser.flush()
                print(f"[forward] 已向串口发送 {payload.strip()!r}", file=sys.stderr, flush=True)
            except Exception as exc:
                print(f"[forward] 写串口失败：{exc}", file=sys.stderr, flush=True)
                break

    def handle_line(clean: str, elapsed: float, wall: str) -> None:
        if not args.quiet:
            print(clean, flush=True)
        hits = analyzer.process_line(clean, elapsed, wall)
        for h in hits:
            if args.verbose or h.endswith(("success", "fail", "kernel", "verify_summary")):
                print(f"  >>> [{h}]", file=sys.stderr, flush=True)

    print(f"[capture] run_id={run_dir.name}  port={args.port}  baud={args.baud}  out={run_dir}")
    if args.forward_stdin:
        threading.Thread(target=stdin_forwarder, name="stdin-forwarder", daemon=True).start()
        print("[capture] 已开启 --forward-stdin：在终端输入 INSTALL 或选项并按回车，会转发到串口。")
    print("[capture] 串口只读采集；按 Ctrl+C 结束抓取并生成报告。")
    try:
        while True:
            try:
                data = ser.read(4096)
            except Exception as exc:
                # 串口拔插/转接器掉线（如 RTL9201 类 USB 转接器）会让 pyserial 抛出
                # SerialException/OSError。不能让它直接冒泡跳过收尾：已抓到的日志
                # 同样必须落盘成报告并上传，否则一次真机试跑的证据全丢。
                stop_reason = "serial_error"
                serial_error = str(exc)
                print(f"\n[capture] 串口读取失败，停止抓取并保留已采集证据：{serial_error}",
                      file=sys.stderr, flush=True)
                break
            now = mono()
            if data:
                last_data = now
                writer.write_bytes(data, handle_line)
            if args.max_duration and (now - start) >= args.max_duration:
                stop_reason = "max_duration"
                break
            if args.idle_stop and (now - last_data) >= args.idle_stop:
                stop_reason = "idle_timeout"
                break
    except KeyboardInterrupt:
        stop_reason = "operator_interrupted"
        print("\n[capture] Ctrl+C，结束抓取并生成报告…")
    finally:
        stop_evt.set()
        try:
            ser.close()
        except Exception:
            pass
        writer.close(handle_line)
    if serial_error:
        meta["serial_error"] = serial_error[:500]
    try:
        summary = finalize_and_write(run_dir, meta, analyzer, stop_reason)
    except OSError as exc:
        print(
            f"[error] 写入 live 报告失败：{run_dir}: {exc}"
            "（已保留串口原始日志 serial.raw.log / serial.log，未上传）",
            file=sys.stderr,
        )
        return 3
    print(f"[capture] verdict={summary['verdict']}  exit={summary['exit_code']}")
    print(f"[capture] report={run_dir / 'report.md'}")
    for p in summary["problems"][:10]:
        print(f"  - {p}")
    maybe_upload_capture(run_dir, args, live=True)
    return int(summary["exit_code"])


def self_test() -> int:
    """内置无硬件自测：覆盖完整 P0、安装失败、目标启动 panic、抓取不完整与轨迹回放。"""
    fixture_ok = [
        "EFI stub: Booting Linux Kernel...",
        "Linux version 6.6.76 (root@host) #1 SMP",
        "=== Shuyuan OS installer (text/serial, unsigned P1) ===",
        "Run /init as init process",
        "[sy-install] payload mounted: /dev/sdb2 -> /mnt/payload",
        "[sy-install] payload file ok: images/efi.img",
        "[sy-install] candidate target: /dev/nvme0n1 sectors=200000000 (95386MiB)",
        "[sy-install] selected target: /dev/nvme0n1",
        "[sy-install] Type INSTALL to erase /dev/nvme0n1 and write Shuyuan OS: ",
        "[sy-install] partitioning /dev/nvme0n1 from /etc/sy-layout",
        "[sy-install] p1: writing images/efi.img (67108864 bytes) -> /dev/nvme0n1p1",
        "[sy-install] p1: readback sha256 ok images/efi.img",
        "[sy-install] p7: userdata ext4 formatted and fsck clean",
        "[sy-install] SY_INSTALL_OK device=/dev/nvme0n1 verified=sha256 partitions=7",
        "EFI stub: Booting Linux Kernel...",
        "Linux version 6.6.76 (root@host) #1 SMP",
        "[    0.100000][    T0] Kernel command line: console=ttyS0,115200",
        "[    1.000000][    T1] nvme0n1: p1 p2 p3 p4 p5 p6 p7",
        "[    1.838729][    T1] Run /init as init process",
        "[    1.977650][    T1] [pid=1][Init][INFO][init_firststage.c:201]Start init first stage.",
        "[    2.156575][    T1] [pid=1][BEGET][INFO][fstab_mount.c:574]Mount /dev/block/nvme0n1p2 to /usr successful",
        "[    2.200000][    T1] [pid=1][BEGET][INFO][fstab_mount.c:574]Mount /dev/block/nvme0n1p3 to /vendor successful",
        "[    2.300000][    T1] [pid=1][BEGET][INFO][fstab_mount.c:574]Mount /dev/block/nvme0n1p7 to /data successful",
        "[    2.683910][    T1] [pid=1][Init][INFO][init_firststage.c:162]Start init second stage.",
        "[shuyuan-status] samgr=ready",
        "[shuyuan-status] sa=9901 name=lingtai present=1 ready=1 ret=0",
        "[shuyuan-status] sa=9902 name=jianguan present=1 ready=1 ret=0",
        "[shuyuan-status] sa=9903 name=heming present=1 ready=1 ret=0",
        "[shuyuan-status] sa=9904 name=lingzhong present=1 ready=1 ret=0",
        "[shuyuan-status] sa=9905 name=jingzhi present=1 ready=1 ret=0",
        "[shuyuan-status] summary=5/5 ready",
    ]

    def run(lines: List[str]) -> dict:
        a = Analyzer(replay=True)
        for i, line in enumerate(lines, 1):
            a.process_line(line, i * 0.01, "selftest")
        return a.build_summary("self_test")

    cases = []
    s = run(fixture_ok)
    cases.append(("full_p0", s["verdict"] == "PASS_P0" and s["exit_code"] == 0, s["verdict"]))

    s = run(["Linux version 6.6.76", "=== Shuyuan OS installer ===", "selected target: /dev/nvme0n1",
             "Type INSTALL to erase /dev/nvme0n1", "SY_INSTALL_FAIL reason=payload hash mismatch",
             "SY_LOG_SAVED dir=/SY-LOGS/r1 where=esp"])
    cases.append(("installer_fail", s["verdict"] == "FAIL_INSTALL" and s["exit_code"] == 1, s["verdict"]))

    s = run(fixture_ok[:14] + ["EFI stub: Booting Linux Kernel...", "Linux version 6.6.76", "Kernel panic - not syncing: Attempted to kill init!"])
    cases.append(("target_panic", s["verdict"] == "FAIL_TARGET_BOOT" and s["exit_code"] == 1, s["verdict"]))

    s = run(fixture_ok[:14])
    cases.append(("pending_reboot", s["verdict"] == "PENDING_TARGET_BOOT" and s["exit_code"] == 2, s["verdict"]))

    s = run(fixture_ok[:20])
    cases.append(("partial_target", s["verdict"] == "PARTIAL_TARGET_BOOT" and s["exit_code"] == 2, s["verdict"]))

    s = run(["EFI stub: Booting Linux Kernel...", "Linux version 6.6.76", "Kernel panic - not syncing: no init"])
    cases.append(("installer_panic", s["verdict"] == "FAIL_INSTALL" and s["exit_code"] == 1, s["verdict"]))

    s = run(fixture_ok[:-1] + ["[shuyuan-status] summary=4/5 ready"])
    cases.append(("verify_not_ready", s["verdict"] == "FAIL_TARGET_VERIFY" and s["exit_code"] == 1, s["verdict"]))

    ok = True
    for name, passed, verdict in cases:
        print(f"[self-test] {name}: {'PASS' if passed else 'FAIL'} (verdict={verdict})")
        ok = ok and passed
    print(f"[self-test] {'ALL PASS' if ok else 'FAILED'}")
    return 0 if ok else 1


def _run_id_arg(value: str) -> str:
    try:
        return validate_run_id(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(str(exc)) from None


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="hw-trial-capture.py",
        description="枢元 OS 真机试跑全流程抓取（串口只读，安装 -> 重启 -> 目标启动）",
    )
    ap.add_argument("--version", action="version", version=f"shuyuan-hw-trial-capture {VERSION}")
    ap.add_argument("--port", help="串口，例如 COM5 或 /dev/ttyUSB0")
    ap.add_argument("--baud", type=int, default=115200, help="波特率（默认 115200，8N1）")
    ap.add_argument("--out", help="输出根目录（默认 <repo>/release/hardware-trial）")
    ap.add_argument("--run-id", type=_run_id_arg, help="运行 ID（默认 hw-trial-YYYYMMDD-HHMMSS；仅允许单级目录名）")
    ap.add_argument("--label", help="本次试跑备注标签")
    ap.add_argument("--image", help="本次使用的安装镜像路径（记录大小与 SHA-256）")
    ap.add_argument("--max-duration", type=int, default=1800, help="最长抓取秒数（默认 1800）")
    ap.add_argument("--idle-stop", type=int, default=0, help="串口静默多少秒后自动结束（默认 0=关闭）")
    ap.add_argument("--list-ports", action="store_true", help="列出可用串口后退出")
    ap.add_argument("--replay", nargs="+", metavar="LOG", help="离线回放已有串口日志（按顺序合并分析）")
    ap.add_argument("--quiet", action="store_true", help="不回显串口内容")
    ap.add_argument("--forward-stdin", action="store_true", help="把本机终端输入逐行转发到串口（人工输入 INSTALL/选择磁盘；不会自动发送）")
    ap.add_argument("--upload-repo", dest="repo_upload", action="store_true", default=None,
                    help="把整份抓取目录原样上传到仓库 hardware-trial-logs/<run-id>/ 并 commit/push（live 默认开启；replay 需显式指定）")
    ap.add_argument("--no-repo-upload", dest="repo_upload", action="store_false",
                    help="关闭整份日志上传仓库（live 模式本地留档用）")
    ap.add_argument("--repo-log-dir", default=DEFAULT_REPO_LOG_DIR,
                    help=f"仓库内日志目录（相对仓库根，默认 {DEFAULT_REPO_LOG_DIR}）")
    ap.add_argument("--repo-root", default=None, help="仓库根目录（默认脚本所在仓库；测试/特殊布局用）")
    ap.add_argument("--upload-existing", metavar="DIR",
                    help="把已存在的整份抓取目录补传到仓库 hardware-trial-logs/ 并退出")
    ap.add_argument("--verbose", action="store_true", help="在 stderr 打印每个里程碑命中")
    ap.add_argument("--self-test", action="store_true", help="运行内置无硬件自测")
    return ap


def main(argv: Optional[List[str]] = None) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[attr-defined]
        sys.stderr.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[attr-defined]
    except Exception:
        pass
    ap = build_parser()
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if args.upload_existing:
        run_dir = Path(args.upload_existing).expanduser().resolve()
        if not run_dir.is_dir():
            print(f"[error] --upload-existing 目录不存在：{run_dir}", file=sys.stderr)
            return 3
        args.repo_upload = True
        res = maybe_upload_capture(run_dir, args, live=True)
        return 0 if res and res.get("ok") else 3
    if args.replay:
        return run_replay(args)
    return run_live(args)


if __name__ == "__main__":
    raise SystemExit(main())