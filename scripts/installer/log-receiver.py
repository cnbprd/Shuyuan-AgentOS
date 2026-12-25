#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""枢元 OS 安装失败日志——参考接收器（新日志归集位置的最小实现）。

用途：第一版正式版发布后，`scripts/installer/upload-install-log.sh` 的 http 后端
会把报告目录打成 tar.gz POST 过来；本脚本把它落盘到 `--dir/<report-id>/`，
目录结构与仓库 `install-logs/` 同构（四件套 + collected.json 原样保留）。

用法：
    python3 scripts/installer/log-receiver.py --dir /var/lib/sy-install-logs \
        --host 0.0.0.0 --port 8080 --token <TOKEN>
        [--tls-cert fullchain.pem --tls-key privkey.pem]   # 直接提供 HTTPS（TLS≥1.2）
    （token 也可由环境变量 SY_LOG_TOKEN 提供；不设则不做鉴权，仅建议本机/内网使用）
    部署与反代示例见 scripts/installer/LOG-RECEIVER-DEPLOY.md。

接口：
    GET  /healthz            -> 200 {"ok": true, ...}
    POST /v1/install-logs
         Content-Type: application/gzip，body 为 <report-id>/ 目录的 tar.gz
         请求头：X-Sy-Report-Id: <report-id>
                 X-Sy-Sha256: <tar.gz 的 sha256>（可选，给了就校验）
                 Idempotency-Key: <同 sha256>（可选）
                 Authorization: Bearer <TOKEN>（服务端设了 token 时必需）
         响应：201 新接收；200 已存在且内容完全相同（幂等，不覆盖）；400 载荷非法；401 鉴权失败；
               409 同 report-id 已存在但内容不同（拒绝覆盖/丢弃）；413 过大（body 或解压流超限）；500 落盘失败。
"""
import argparse
import errno
import gzip
import hashlib
import hmac
import io
import json
import math
import os
import re
import shutil
import socket
import ssl
import stat
import sys
import tarfile
import tempfile
import threading
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

MAX_BODY = 32 * 1024 * 1024       # tar.gz 上限 32 MiB（源目录上限 20 MiB）
MAX_UNPACKED = 64 * 1024 * 1024   # 解包后上限，防压缩炸弹
# 解压后的 tar 流总上限（含 512 字节头/填充余量）与单次 read 上限。
# tarfile 在处理 GNU longname / PAX 扩展头时会按头里声明的 size 一次性 read，
# 旧实现 r|gz 会先读入整块再交给成员校验，一个 130 KB 的压缩包就能放大出数百 MB 内存。
MAX_STREAM = MAX_UNPACKED + 8 * 1024 * 1024
MAX_TAR_READ = 1024 * 1024
MAX_MEMBERS = 200
MAX_MEMBER_PART_BYTES = 255       # 单个路径组件上限（Linux NAME_MAX）
MAX_MEMBER_PATH_BYTES = 4000      # 归一化成员路径上限，给 staging 前缀留出 PATH_MAX 余量
REQUIRED = ("meta.txt", "install.log", "dmesg.txt", "probe.txt")
REPORT_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")

CFG = {"storage": "./received-logs", "token": ""}

# ---- 连接/请求时长与并发上限（D1054 远程可用性加固）----
# 旧版把 TLS 握手放在 serve_forever 主线程的 accept() 里（wrap_socket 默认
# do_handshake_on_connect=True，监听 socket 又没有超时）：一条只建连、不发 ClientHello 的
# TCP 连接就能把整个监听循环永远卡住，/healthz 与所有上传一起挂死。
# 明文模式则既没有 Handler.timeout（无空闲超时）、也没有并发上限与请求总时长上限：
# 只发半截请求头、或声明 32 MiB 只发 1 字节，线程与 32 MiB 请求体缓冲就被永久占住。
# 下面五个默认值把每种占用都变成有界的（超限快速 503；到点 shutdown 让阻塞读立刻返回）。
DEFAULT_MAX_CONNECTIONS = 64        # 全局同时在处理的连接数上限（含 TLS 握手/慢请求）
DEFAULT_MAX_PER_IP = 16             # 单个源 IP 同时占用的连接数上限
DEFAULT_HANDSHAKE_TIMEOUT = 10.0    # TLS 握手超时（秒）
DEFAULT_IDLE_TIMEOUT = 30.0         # 单次读/写空闲超时（秒），慢请求头在无数据后由它踢掉
DEFAULT_REQUEST_DEADLINE = 300.0    # 单个连接从接受到响应的总时长硬上限（秒）


class ApiError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


class _TarStreamLimit(Exception):
    """解压流或单次头读取超过硬上限。"""


class _BoundedTarStream:
    """包住 gzip.GzipFile 的只前进流：限制总解压字节与单次 read，防 tarfile 扩展头放大内存。"""

    def __init__(self, raw, limit):
        self._raw = raw
        self._limit = limit
        self._pos = 0
        self.mode = "rb"

    def tell(self):
        return self._pos

    def seekable(self):
        return True

    def readable(self):
        return True

    def read(self, size=-1):
        if size is None or size < 0:
            size = 64 * 1024
        if size > MAX_TAR_READ:
            raise _TarStreamLimit(
                "tar metadata/header too large (%d bytes read request, limit %d)"
                % (size, MAX_TAR_READ)
            )
        remaining = self._limit - self._pos
        if size > remaining:
            raise _TarStreamLimit(
                "decompressed tar stream exceeds %d bytes" % self._limit
            )
        try:
            data = self._raw.read(size)
        except (OSError, EOFError, zlib.error) as exc:
            raise tarfile.ReadError("corrupt gzip stream: %s" % exc) from exc
        self._pos += len(data)
        if self._pos > self._limit:
            raise _TarStreamLimit(
                "decompressed tar stream exceeds %d bytes" % self._limit
            )
        return data

    def seek(self, pos, whence=0):
        if whence != 0:
            raise OSError("only absolute forward seek is supported")
        if pos < self._pos:
            raise OSError("backward seek is not supported")
        while self._pos < pos:
            if not self.read(min(64 * 1024, pos - self._pos)):
                break
        return self._pos

    def close(self):
        pass


def parse_meta(text):
    out = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def _fsync_dir(path):
    """把目录项变更刷到盘；掉电后 201 已确认的报告不能消失。"""
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0)
    fd = os.open(path, flags)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _tree_entries(root):
    """列出目录树；根或成员不是真实目录/普通文件、或读取失败时返回 None。"""
    try:
        st = os.lstat(root)
    except OSError:
        return None
    if not stat.S_ISDIR(st.st_mode):
        return None
    entries = {}
    stack = [("", root)]
    while stack:
        rel, path = stack.pop()
        try:
            with os.scandir(path) as it:
                for entry in it:
                    erel = f"{rel}/{entry.name}" if rel else entry.name
                    est = entry.stat(follow_symlinks=False)
                    if stat.S_ISDIR(est.st_mode):
                        entries[erel] = ("d", 0, None)
                        stack.append((erel, entry.path))
                    elif stat.S_ISREG(est.st_mode):
                        entries[erel] = ("f", est.st_size, entry.path)
                    else:
                        entries[erel] = ("x", 0, None)
        except OSError:
            return None
    return entries


def _trees_equal(a, b):
    """按路径、类型与文件字节比较两棵落盘报告树（用于同 report-id 幂等判定）。"""
    ea = _tree_entries(a)
    eb = _tree_entries(b)
    if ea is None or eb is None or set(ea) != set(eb):
        return False
    for k, (ta, sa, pa) in ea.items():
        tb, sb, pb = eb[k]
        if ta != tb:
            return False
        if ta != "f":
            if ta == "x":
                return False
            continue
        if sa != sb:
            return False
        try:
            with open(pa, "rb") as fa, open(pb, "rb") as fb:
                while True:
                    ca = fa.read(64 * 1024)
                    cb = fb.read(64 * 1024)
                    if ca != cb:
                        return False
                    if not ca:
                        break
        except OSError:
            return False
    return True


def store_bundle(body, report_id, sha_header):
    """校验并落盘；返回 (http_code, payload_dict)。"""
    actual_sha = hashlib.sha256(body).hexdigest()
    if sha_header and sha_header.lower() != actual_sha:
        raise ApiError(400, "sha256 mismatch: header=%s actual=%s" % (sha_header, actual_sha))

    storage = CFG["storage"]
    os.makedirs(storage, exist_ok=True)
    staging = tempfile.mkdtemp(prefix=".incoming-", dir=storage)
    gzf = None
    stream = None
    try:
        total = 0
        count = 0
        seen_paths = set()
        try:
            # gzip 解压流加硬上限后再交给 tarfile（显式 r: 无压缩 tar）。
            # 旧实现直接用 r|gz：tarfile 的内部 _Stream 会按扩展头声明大小
            # 把整块 PAX/GNU longname 数据读进内存，成员计数与 MAX_UNPACKED 根本来不及生效。
            gzf = gzip.GzipFile(fileobj=io.BytesIO(body), mode="rb")
            stream = _BoundedTarStream(gzf, MAX_STREAM)
            tf = tarfile.TarFile(fileobj=stream, mode="r")
        except _TarStreamLimit as exc:
            raise ApiError(413, "decompressed tar stream too large: %s" % exc)
        except (tarfile.TarError, OSError, EOFError, zlib.error) as exc:
            raise ApiError(400, "not a valid tar.gz: %s" % exc)
        try:
            with tf:
                for m in tf:
                    count += 1
                    if count > MAX_MEMBERS:
                        raise ApiError(400, "too many members (> %d)" % MAX_MEMBERS)
                    name = m.name
                    while name.startswith("./"):
                        name = name[2:]
                    if "\x00" in name or "\\" in name or name.startswith("/"):
                        raise ApiError(400, "unsafe member path: %r" % m.name)
                    parts = [p for p in name.split("/") if p not in ("", ".")]
                    if not parts or any(p == ".." for p in parts):
                        raise ApiError(400, "unsafe member path: %r" % m.name)
                    for part in parts:
                        if len(part.encode("utf-8", "surrogateescape")) > MAX_MEMBER_PART_BYTES:
                            raise ApiError(400, "member path component too long: %r" % m.name)
                    if parts[0] != report_id:
                        raise ApiError(400, "member %r outside report dir %r" % (m.name, report_id))
                    norm_name = "/".join(parts)
                    if len(norm_name.encode("utf-8", "surrogateescape")) > MAX_MEMBER_PATH_BYTES:
                        raise ApiError(400, "member path too long: %r" % m.name)
                    if norm_name in seen_paths:
                        raise ApiError(400, "duplicate member path: %r" % m.name)
                    seen_paths.add(norm_name)
                    dest = os.path.join(staging, *parts)
                    if m.isdir():
                        os.makedirs(dest, exist_ok=True)
                        continue
                    if not m.isfile():
                        raise ApiError(400, "only regular files and directories allowed: %r" % m.name)
                    if m.size < 0:
                        raise ApiError(400, "negative member size: %r" % m.name)
                    total += m.size
                    if total > MAX_UNPACKED:
                        raise ApiError(413, "unpacked size exceeds %d bytes" % MAX_UNPACKED)
                    fh = tf.extractfile(m)
                    if fh is None:
                        raise ApiError(400, "cannot read member %r" % m.name)
                    os.makedirs(os.path.dirname(dest), exist_ok=True)
                    copied = 0
                    with open(dest, "wb") as out:
                        while True:
                            chunk = fh.read(64 * 1024)
                            if not chunk:
                                break
                            copied += len(chunk)
                            if copied > m.size:
                                raise ApiError(400, "member size mismatch: %r" % m.name)
                            out.write(chunk)
                        if copied != m.size:
                            raise ApiError(400, "truncated member: %r" % m.name)
                        out.flush()
                        os.fsync(out.fileno())
        except _TarStreamLimit as exc:
            raise ApiError(413, "decompressed tar stream too large: %s" % exc)
        except (tarfile.TarError, EOFError, zlib.error) as exc:
            # 截断/损坏的压缩流是在遍历成员时才暴露的；它是客户端载荷问题（400），
            # 不是落盘失败（500），否则上传端会按 5xx 重试三次并误报服务异常。
            raise ApiError(400, "corrupt tar.gz: %s" % exc)
        except (FileExistsError, IsADirectoryError, NotADirectoryError) as exc:
            # 同一归档里先出现普通文件 `a` 再出现 `a/b`（或反过来）属于路径冲突，
            # 这是恶意/损坏归档（400），不能当成存储故障回 500。
            raise ApiError(400, "member path conflict: %s" % (exc.strerror or exc.__class__.__name__))
        except OSError as exc:
            # 超长路径在 makedirs/open 时才会抛 ENAMETOOLONG；这是客户端载荷非法
            # （400），不是存储故障（500），否则上传端会对 5xx 重试三次并误报服务异常。
            if exc.errno == errno.ENAMETOOLONG:
                raise ApiError(400, "member path too long: %s" % (exc.strerror or exc.__class__.__name__))
            raise

        report_dir = os.path.join(staging, report_id)
        for f in REQUIRED:
            p = os.path.join(report_dir, f)
            if not os.path.isfile(p) or os.path.getsize(p) == 0:
                raise ApiError(400, "missing or empty required file: %s" % f)
        with open(os.path.join(report_dir, "meta.txt"), "r", encoding="utf-8", errors="replace") as f:
            meta = parse_meta(f.read())
        # 先刷文件内容与子目录，再刷报告目录本身，最后 rename；顺序保证 rename 前
        # 所有内容已经落盘，不会出现目录项已存在但文件内容为空/丢失的掉电窗口。
        for root, dirs, _ in os.walk(report_dir, topdown=False):
            for d in dirs:
                _fsync_dir(os.path.join(root, d))
            _fsync_dir(root)

        final = os.path.join(storage, report_id)
        if os.path.lexists(final):
            if _trees_equal(report_dir, final):
                return 200, {
                    "ok": True,
                    "status": "already-exists",
                    "report_id": report_id,
                    "bytes": len(body),
                    "sha256": actual_sha,
                }
            raise ApiError(
                409,
                "report id %r already exists with different content; use a new report id" % report_id,
            )
        try:
            # rename 目录到最终位置：并发同 report-id 时只有一个能成功，另一个
            # 拿到 EEXIST/ENOTEMPTY，幂等仅限内容完全相同的重传，不同内容必须 409。
            os.rename(report_dir, final)
        except OSError as exc:
            if exc.errno in (errno.EEXIST, errno.ENOTEMPTY, errno.ENOTDIR):
                if _trees_equal(report_dir, final):
                    return 200, {
                        "ok": True,
                        "status": "already-exists",
                        "report_id": report_id,
                        "bytes": len(body),
                        "sha256": actual_sha,
                    }
                raise ApiError(
                    409,
                    "report id %r already exists with different content; use a new report id" % report_id,
                )
            raise
        _fsync_dir(storage)
        return 201, {
            "ok": True,
            "status": "created",
            "report_id": report_id,
            "result": meta.get("result", ""),
            "reason": meta.get("reason", "")[:200],
            "bytes": len(body),
            "sha256": actual_sha,
        }
    finally:
        if stream is not None:
            stream.close()
        if gzf is not None:
            gzf.close()
        shutil.rmtree(staging, ignore_errors=True)


class BoundedThreadingHTTPServer(ThreadingHTTPServer):
    """有界并发 + TLS 握手在工作线程里做的 HTTP(S) 服务器（D1054）。

    - 监听 socket 始终是明文 TCP：`ctx.wrap_socket(..., server_side=True)` 在旧版里由
      `SSLSocket.accept()` 于 serve_forever 主线程同步握手，一个空闲 TCP 连接就能卡住 accept；
      现在握手挪到 process_request_thread，并带 handshake_timeout；
    - 全局 max_connections 与单源 IP max_per_ip 两道闸：超限不回业务、立即 503（TLS 未握手则直关）；
    - 每个连接由 Handler 的总时长定时器兜底：到点 shutdown(SHUT_RDWR)，阻塞中的 read 立刻返回。
    """

    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 128

    def __init__(self, server_address, request_handler, tls_context=None,
                 max_connections=DEFAULT_MAX_CONNECTIONS, max_per_ip=DEFAULT_MAX_PER_IP,
                 handshake_timeout=DEFAULT_HANDSHAKE_TIMEOUT,
                 request_deadline=DEFAULT_REQUEST_DEADLINE):
        self.tls_context = tls_context
        self.max_connections = max_connections
        self.max_per_ip = max_per_ip
        self.handshake_timeout = handshake_timeout
        self.request_deadline = request_deadline
        self._slots = threading.BoundedSemaphore(max_connections)
        self._peers = {}
        self._peers_lock = threading.Lock()
        super().__init__(server_address, request_handler)

    def _release_slot(self, ip):
        with self._peers_lock:
            n = self._peers.get(ip, 0) - 1
            if n > 0:
                self._peers[ip] = n
            else:
                self._peers.pop(ip, None)
        self._slots.release()

    def _reject_overloaded(self, request):
        # 明文连接回一个最短 503 让客户端/反代看得出是过载；TLS 尚未握手，发什么都是乱码，直接关。
        if self.tls_context is None:
            try:
                request.settimeout(1.0)
                request.sendall(b"HTTP/1.1 503 Service Unavailable\r\n"
                                b"Connection: close\r\nRetry-After: 1\r\n"
                                b"Content-Length: 0\r\n\r\n")
            except OSError:
                pass
        self.shutdown_request(request)

    def process_request(self, request, client_address):
        ip = client_address[0] if client_address else ""
        with self._peers_lock:
            if self._peers.get(ip, 0) >= self.max_per_ip or not self._slots.acquire(blocking=False):
                over = True
            else:
                self._peers[ip] = self._peers.get(ip, 0) + 1
                over = False
        if over:
            self._reject_overloaded(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            # 线程起不来（如线程数耗尽）也要归还槽位并关闭连接，不能让 accept 循环挂掉。
            self._release_slot(ip)
            self.shutdown_request(request)

    def process_request_thread(self, request, client_address):
        ip = client_address[0] if client_address else ""
        conn = request
        try:
            if self.tls_context is not None:
                request.settimeout(self.handshake_timeout)
                try:
                    conn = self.tls_context.wrap_socket(request, server_side=True)
                except (OSError, ssl.SSLError, ValueError):
                    self.shutdown_request(request)
                    return
            try:
                self.finish_request(conn, client_address)
            except Exception:
                self.handle_error(conn, client_address)
            finally:
                self.shutdown_request(conn)
        finally:
            self._release_slot(ip)


class Handler(BaseHTTPRequestHandler):
    server_version = "sy-log-receiver/1"
    timeout = DEFAULT_IDLE_TIMEOUT  # StreamRequestHandler.setup() 会把它设成 socket 超时

    def setup(self):
        super().setup()
        self._deadline_lock = threading.Lock()
        self._conn_done = False
        self._deadline_timer = None
        deadline = getattr(self.server, "request_deadline", DEFAULT_REQUEST_DEADLINE)
        if deadline and deadline > 0:
            timer = threading.Timer(deadline, self._expire_request)
            timer.daemon = True
            self._deadline_timer = timer
            timer.start()

    def _expire_request(self):
        # 到点从定时器线程 shutdown 连接：阻塞在 recv 上的读立即返回，线程与槽位随之释放。
        # 覆盖慢请求头、慢请求体、慢响应写——任何阶段都不能把连接无限期占住。
        # 与 finish() 共用一把锁：定时器线程正在 shutdown 时 finish() 会等它做完再返回，
        # 连接随后才由 process_request_thread 关闭——不给「fd 刚 close 就被复用成新连接、
        # 定时器 shutdown 到别人头上」留窗口。
        with self._deadline_lock:
            if self._conn_done:
                return
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def finish(self):
        with self._deadline_lock:
            self._conn_done = True
            timer = getattr(self, "_deadline_timer", None)
            if timer is not None:
                timer.cancel()
        super().finish()

    def log_message(self, fmt, *args):  # 统一走一行式日志
        sys.stdout.write("[log-receiver] %s - %s\n" % (self.address_string(), fmt % args))
        sys.stdout.flush()

    def _send_json(self, code, obj):
        data = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except OSError:
            # 对端已断开或连接已被总时长定时器 shutdown：写不出去不是服务端错误，安静关连接。
            self.close_connection = True

    def _request_path(self):
        try:
            return urlsplit(self.path).path
        except ValueError:
            return None

    def _authorized(self):
        token = CFG["token"]
        if not token:
            return True
        # HTTP 头由 http.server 按 latin-1 解码。hmac.compare_digest 对 str 只接受 ASCII，
        # 非 ASCII token（UTF-8）或恶意非 ASCII 头会让它抛 TypeError，连接直接断开且不回 401。
        # 先还原请求头原始字节，再与期望值的 UTF-8 字节做常量时间比较。
        got = self.headers.get("Authorization", "")
        try:
            got_bytes = got.encode("latin-1")
        except (AttributeError, UnicodeEncodeError):
            return False
        want_bytes = ("Bearer " + token).encode("utf-8", "surrogateescape")
        return hmac.compare_digest(got_bytes, want_bytes)

    def do_GET(self):
        path = self._request_path()
        if path in ("/healthz", "/health"):
            self._send_json(200, {"ok": True, "service": "sy-log-receiver"})
        else:
            self._send_json(404, {"ok": False, "error": "not found"})

    def do_POST(self):
        path = self._request_path()
        if path != "/v1/install-logs":
            self._send_json(404, {"ok": False, "error": "not found"})
            return
        if not self._authorized():
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            self._send_json(411, {"ok": False, "error": "Content-Length required"})
            return
        if length <= 0:
            self._send_json(400, {"ok": False, "error": "empty body"})
            return
        if length > MAX_BODY:
            self._send_json(413, {"ok": False, "error": "body exceeds %d bytes" % MAX_BODY})
            return
        try:
            body = self.rfile.read(length)
        except (OSError, ValueError):
            # 读请求体途中被总时长定时器 shutdown / 对端断开：这条连接直接结束，不再回写。
            self.close_connection = True
            return
        if len(body) != length:
            # 短读：要么对端提前断开，要么连接已被总时长定时器 shutdown。回完 400 必须关连接，
            # 不能让 keep-alive 循环拿半截请求体继续解析下一轮。
            self._send_json(400, {"ok": False, "error": "short body"})
            self.close_connection = True
            return
        report_id = (self.headers.get("X-Sy-Report-Id") or "").strip()
        if not REPORT_ID_RE.match(report_id) or report_id in (".", ".."):
            self._send_json(400, {"ok": False, "error": "invalid or missing X-Sy-Report-Id"})
            return
        try:
            code, payload = store_bundle(body, report_id, (self.headers.get("X-Sy-Sha256") or "").strip())
        except ApiError as exc:
            self._send_json(exc.code, {"ok": False, "error": exc.message, "report_id": report_id})
            return
        except Exception as exc:  # 落盘异常一律 500，不泄露堆栈
            self._send_json(500, {"ok": False, "error": "storage error: %s" % exc.__class__.__name__})
            return
        self._send_json(code, payload)


def main(argv=None):
    ap = argparse.ArgumentParser(description="枢元 OS 安装失败日志参考接收器")
    ap.add_argument("--dir", default="./received-logs", help="落盘根目录（默认 ./received-logs）")
    ap.add_argument("--host", default="127.0.0.1", help="监听地址（默认 127.0.0.1）")
    ap.add_argument("--port", type=int, default=8080, help="监听端口（默认 8080）")
    ap.add_argument("--token", default=os.environ.get("SY_LOG_TOKEN", ""),
                    help="Bearer token；空=不鉴权；默认取环境变量 SY_LOG_TOKEN")
    ap.add_argument("--tls-cert", default="", help="PEM 证书链路径；与 --tls-key 同给时直接提供 HTTPS")
    ap.add_argument("--tls-key", default="", help="PEM 私钥路径；与 --tls-cert 同给时直接提供 HTTPS")
    ap.add_argument("--max-connections", type=int, default=DEFAULT_MAX_CONNECTIONS,
                    help="同时在处理的连接数上限（默认 %d；超限立即 503）" % DEFAULT_MAX_CONNECTIONS)
    ap.add_argument("--max-per-ip", type=int, default=DEFAULT_MAX_PER_IP,
                    help="单个源 IP 同时占用的连接数上限（默认 %d）" % DEFAULT_MAX_PER_IP)
    ap.add_argument("--handshake-timeout", type=float, default=DEFAULT_HANDSHAKE_TIMEOUT,
                    help="TLS 握手超时秒数（默认 %g）" % DEFAULT_HANDSHAKE_TIMEOUT)
    ap.add_argument("--idle-timeout", type=float, default=DEFAULT_IDLE_TIMEOUT,
                    help="单次读/写空闲超时秒数（默认 %g）" % DEFAULT_IDLE_TIMEOUT)
    ap.add_argument("--request-deadline", type=float, default=DEFAULT_REQUEST_DEADLINE,
                    help="单个连接从接受到响应的总时长上限秒数（默认 %g）" % DEFAULT_REQUEST_DEADLINE)
    args = ap.parse_args(argv)
    if args.max_connections < 1:
        ap.error("--max-connections must be >= 1")
    if args.max_per_ip < 1:
        ap.error("--max-per-ip must be >= 1")
    for _name in ("handshake_timeout", "idle_timeout", "request_deadline"):
        _val = getattr(args, _name)
        if not math.isfinite(_val) or _val <= 0:
            ap.error("--%s must be a positive finite number" % _name.replace("_", "-"))

    CFG["storage"] = os.path.abspath(args.dir)
    CFG["token"] = args.token or ""
    if bool(args.tls_cert) != bool(args.tls_key):
        ap.error("--tls-cert and --tls-key must be given together")
    os.makedirs(CFG["storage"], exist_ok=True)
    scheme = "http"
    tls_ctx = None
    if args.tls_cert and args.tls_key:
        tls_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        tls_ctx.load_cert_chain(args.tls_cert, args.tls_key)
        scheme = "https"
    Handler.timeout = args.idle_timeout
    # 监听 socket 不再 wrap：TLS 握手在 BoundedThreadingHTTPServer.process_request_thread 里做，
    # 空闲 TCP 连接最多占一个 worker 槽 + handshake_timeout 秒，不会卡住 accept 循环。
    httpd = BoundedThreadingHTTPServer(
        (args.host, args.port), Handler, tls_context=tls_ctx,
        max_connections=args.max_connections, max_per_ip=args.max_per_ip,
        handshake_timeout=args.handshake_timeout, request_deadline=args.request_deadline)
    print("[log-receiver] listening on %s://%s:%d dir=%s auth=%s tls=%s" % (
        scheme, args.host, args.port, CFG["storage"],
        "on" if CFG["token"] else "off", "on" if scheme == "https" else "off"), flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())