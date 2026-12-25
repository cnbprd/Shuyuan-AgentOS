#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 枢元 OS 安装 U 盘制作工具 — Linux 版（v2.3.1）
# 默认把 shuyuan-install-usb.img 以 raw DD 模式写入整块 USB U 盘。
# 功能：自动发现 USB 整盘并排除系统盘、镜像 SHA-256 + GPT CRC32 + p1 EF00 校验、
#       启动警告、INSTALL 二次确认、写入进度、默认写后读回 SHA-256 校验、
#       「铸简台」zenity 图形四幕小白向导（--gui，v2.2.0 起；无 zenity 回退终端交互；
#       v2.3.0 失败页支持【保存诊断】到本机，只写本地、不上传；
#       v2.3.1 版本口径对齐 Windows v2.3.1，功能同 v2.3.0，重打包；D1084 加固：确认/复验后把已校验镜像钉成只读 fd
#       再喂给 dd（O_NOFOLLOW + 同一 fd 复核大小/SHA-256 + dd 读同一 fd，不再按路径重开 IMAGE），见 IMG_FEED_PY）。
set -euo pipefail

VERSION="2.3.1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="${SCRIPT_DIR}/$(basename "${BASH_SOURCE[0]}")"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." 2>/dev/null && pwd || echo "${SCRIPT_DIR}")"

IMAGE=""
DEVICE=""
LIST_ONLY=0
DRY_RUN=0
VERIFY=1
ASSUME_YES=0
CHECK_IMAGE=0
GUI=0
ALLOW_NON_USB=0
LOG_FILE="${SHUYUAN_USB_MAKER_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/shuyuan-usb-maker/usb-maker.log}"
# pkexec 提权子进程的文件日志（CR-035 + CR-041）：bash 自己不按路径 open 日志文件 ——
# bash 重定向无法 O_NOFOLLOW，预检与 open 之间被同 uid 换成悬空符号链接时 root 会以 O_CREAT 在
# 任意路径新建空文件（CWE-59/CWE-367）；bash 打开的 fd 也没有 O_CLOEXEC，会被所有子进程继承。
# 改为启动 python3 日志接收器子进程（LOG_SINK_PY）：O_WRONLY|O_APPEND|O_NOFOLLOW（不 O_CREAT）打开
# 一次 → fstat 复核（普通文件且属主 == PKEXEC_UID）→ fchmod 600 → 日志文件 fd 设 FD_CLOEXEC，再从
# 管道读日志落盘。bash 只持有指向接收器的管道写端（LOG_FD，动态分配、不再固定 9）；EXIT 时
# log_sink_close() 关管道并等接收器落盘完再退出。
LOG_FD=""
LOG_SINK_PID=""
GUI_ACTIVE=0
GUI_ZENITY=""

# python3 日志接收器（CR-041）。只用标准库、只含双引号（整体放在 bash 单引号串里，不做展开）。
# 用法：python3 -c "${LOG_SINK_PY}" <日志路径> <调用者uid>
#  - 打开：O_WRONLY|O_APPEND|O_NOFOLLOW，不带 O_CREAT —— 悬空符号链接 → ELOOP 且不新建任何文件；
#    不存在 → ENOENT；都得丢弃文件日志（只留 stderr），并打印与旧版同前缀的白话警告。
#  - 复核：fstat 打开对象，非普通文件或属主 != 调用者 uid → 关闭丢弃。
#  - 加固：fchmod 0600、fcntl(F_SETFD, FD_CLOEXEC)（日志文件 fd 不再被任何 exec 继承）。
#  - 落盘：从 stdin 管道读日志（65536 B 一块、write 循环写全）；写失败则丢弃余下内容但不提前退出。
#  - 收尾：无论接受还是拒绝，都把 stdin 读到 EOF 才退出（退出 0）—— 让 root 侧 bash 的 log() 写管道
#    永远不会撞上 EPIPE/SIGPIPE（bash 对已关闭的进程替换管道写一行就会整脚本被 SIGPIPE 杀掉）。
LOG_SINK_PY='
import os, sys, stat, fcntl

def _warn(msg):
    try:
        sys.stderr.write("忽略不安全的日志路径（%s）\n" % (msg,))
        sys.stderr.flush()
    except Exception:
        pass

def _drain():
    try:
        while os.read(0, 65536):
            pass
    except Exception:
        pass

def _sink(path, uid):
    flags = os.O_WRONLY | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as e:
        _warn("无法以 O_NOFOLLOW 打开调用者的日志文件: %s" % (e.strerror,))
        return
    out = fd
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:
            _warn("打开对象不是调用者所有的普通文件")
            return
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            pass
        try:
            fcntl.fcntl(fd, fcntl.F_SETFD, fcntl.FD_CLOEXEC)
        except OSError:
            pass
        while True:
            try:
                buf = os.read(0, 65536)
            except InterruptedError:
                continue
            except OSError:
                break
            if not buf:
                break
            while out >= 0 and buf:
                try:
                    n = os.write(out, buf)
                except OSError:
                    out = -1
                    break
                buf = buf[n:]
    finally:
        if out >= 0:
            try:
                os.close(out)
            except OSError:
                pass

try:
    if len(sys.argv) >= 3:
        _sink(sys.argv[1], int(sys.argv[2]))
    else:
        _warn("日志接收器参数缺失")
except Exception:
    _warn("日志接收器异常，已丢弃文件日志")
_drain()
sys.exit(0)
'

# 镜像安全喂给 dd（D1084 / CR-050）。只用标准库、只含双引号（整体放在 bash 单引号串里，不做展开）。
# 用法：python3 -c "${IMG_FEED_PY}" <镜像> <设备> <期望 SHA-256> <期望字节数>
#  - 打开：O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK —— 符号链接直接 ELOOP 不跟随；FIFO 立刻返回不阻塞。
#  - 复核（都在同一个 fd 上）：普通文件、大小 == 期望字节数、整份 SHA-256 == 期望摘要；不过 → stdout 打原因、exit 2、不碰设备。
#  - 通过后：lseek 回 0、清 O_NONBLOCK、dup2 到 stdin，exec dd 从同一个已校验的 inode 读、写 <设备>
#    （dd 不再按路径重开镜像：校验后把 IMAGE 换成符号链接/另一份文件也读不到替换对象）。
IMG_FEED_PY='
import os, sys, stat, hashlib

def _fail(msg):
    sys.stdout.write(msg + "\n")
    sys.stdout.flush()
    sys.exit(2)

def _main():
    if len(sys.argv) != 5:
        _fail("镜像安全写入参数缺失")
    img, dev, want_sha, want_size = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
    try:
        want_size = int(want_size)
    except ValueError:
        _fail("已校验镜像大小快照无效")
    if len(want_sha) != 64 or any(c not in "0123456789abcdef" for c in want_sha):
        _fail("已校验镜像 SHA-256 快照无效")
    flags = os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(img, flags)
    except OSError as e:
        _fail("无法安全打开安装镜像（不跟随符号链接）: %s: %s" % (img, e.strerror))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            _fail("安装镜像不是普通文件，拒绝写入")
        if st.st_size != want_size:
            _fail("写入前镜像大小（%d）与已校验快照（%d）不一致（可能被替换），拒绝写入" % (st.st_size, want_size))
        h = hashlib.sha256()
        while True:
            try:
                buf = os.read(fd, 1048576)
            except InterruptedError:
                continue
            if not buf:
                break
            h.update(buf)
        if h.hexdigest() != want_sha:
            _fail("写入前镜像内容与已校验 SHA-256 不一致（可能被替换），拒绝写入")
        os.lseek(fd, 0, os.SEEK_SET)
        os.set_blocking(fd, True)
        os.dup2(fd, 0)
        if fd != 0:
            try:
                os.close(fd)
            except OSError:
                pass
        os.execvp("dd", ["dd", "of=" + dev, "bs=4M", "conv=fsync", "status=progress"])
    except OSError as e:
        _fail("镜像写入失败: %s" % (e,))

_main()
'

IMAGE_SIZE=0
IMAGE_SHA=""
DEVICE_BYTES=0
# 确认阶段快照：目标设备身份（device_identity）与镜像 SHA-256/大小。
# CLI 在确认前采样、写盘前逐项复核；GUI 父进程把快照经 --expect-* 传给 pkexec 子进程。
DEVICE_ID=""
EXPECTED_DEVICE_ID=""
EXPECTED_IMAGE_SHA=""
EXPECTED_IMAGE_SIZE=""
# 提权子进程的校验器路径与 SHA-256（由提权启动器注入 --verify-py/--verify-py-sha；root 侧见 verify_py_setup_elevated）。
VERIFY_PY=""
VERIFY_PY_SHA=""
VERIFY_ERR=""

usage() {
  cat <<'EOF'
枢元 OS 安装 U 盘制作工具 — Linux 版

用法:
  shuyuan-usb-maker.sh --list
  shuyuan-usb-maker.sh --check-image [--image path/to/shuyuan-install-usb.img]
  sudo shuyuan-usb-maker.sh --device /dev/sdX [--image image] [--verify]
  shuyuan-usb-maker.sh --gui          # 铸简台：zenity 四幕小白向导
  shuyuan-usb-maker.sh                 # 交互式选盘（终端）

参数:
  -l, --list            列出可用的 USB 整盘（不写入）
  -d, --device DEV      目标整盘设备，如 /dev/sdb（不要写 /dev/sdb1）
  -i, --image FILE      raw 安装盘镜像，默认自动查找 release/installer/shuyuan-install-usb.img
      --check-image     仅校验镜像并退出（不需要 root）
      --dry-run         只做检查，不写入
      --verify          写入后读回对比 SHA-256（默认开启）
      --no-verify       关闭写后读回校验（不推荐）
  -y, --yes             跳过交互确认（仍执行全部安全检查；仅供脚本/GUI 调用）
      --gui             启动「铸简台」四幕小白向导（zenity；没有 zenity 或无图形显示时回退到终端交互）
      --allow-non-usb   允许非 USB 整盘（仅调试/测试用，默认拒绝）
      --log FILE        指定日志文件（默认 ~/.local/state/shuyuan-usb-maker/usb-maker.log）
      --version         显示版本
  -h, --help            显示帮助

安全约束:
  - 只接受整盘块设备；拒绝分区、已挂载、swap/LVM/LUKS/RAID、系统盘/根盘、<4GiB 设备。
  - 镜像必须为 GPT + p1 EFI System (EF00)，且校验 SHA-256（若有 .sha256）、GPT CRC32 与备份头。
  - 写入会彻底清空目标 U 盘，不可恢复；请先备份。
EOF
}

log_file_setup() {
  # pkexec 提权子进程（PKEXEC_UID 为调用者 uid）只认「调用者自己的普通文件」作为 --log：
  # 不是普通文件、是符号链接、属主不是 PKEXEC_UID、或尚不存在 → 丢弃文件日志（只留 stderr），
  # 防止 root 子进程被环境变量/参数引导去向 root 属主文件或任意路径写日志。
  #
  # CR-035：路径级校验只做一次是不够的 —— 同 uid 进程在 root 校验通过之后把日志路径换成
  # 指向任意文件的符号链接，旧的 log() 再按路径 `>>` 重开/`chmod 600` 就会跟着写到 root 属主文件。
  # 所以校验通过后立即把日志对象钉成 fd，chmod 与后续日志都只针对该 fd。
  #
  # CR-041（收口 CR-035 残留）：钉 fd 不再由 bash `exec 9>>"${LOG_FILE}"` 完成 —— 那一步仍是按路径
  # open 且带 O_CREAT：预检 stat 通过后、open 之前被换成悬空符号链接，root 会先在攻击者指定路径
  # 新建一个空文件（之后才因属主复核不过丢弃）；而且 fd 9 没有 O_CLOEXEC，root 侧所有子进程都继承它。
  # 现在改由 python3 接收器子进程一次 open(O_NOFOLLOW，不 O_CREAT) + fstat 复核 + fchmod + FD_CLOEXEC，
  # bash 拿到的只是管道写端（不指向日志文件），并在 log_sink_close() 里等接收器落盘完再退出。
  if [[ -n "${LOG_FILE}" && "${EUID}" -eq 0 && "${PKEXEC_UID:-}" =~ ^[1-9][0-9]*$ ]]; then
    # 第一道门：路径级预检（快速拒绝；启动时已是符号链接/非普通文件/非调用者属主 → 直接丢弃）。
    if [[ -L "${LOG_FILE}" || ! -f "${LOG_FILE}" || "$(stat -c '%u' -- "${LOG_FILE}" 2>/dev/null)" != "${PKEXEC_UID}" ]]; then
      local bad_log="${LOG_FILE}"
      LOG_FILE=""
      LOG_FD=""
      warn "忽略不安全的日志路径（须为调用者所有的普通文件）: ${bad_log}"
      return 0
    fi
    # 第二道门（权威判定）：open 与复核在接收器里一次完成，只认 O_NOFOLLOW 真正打开的对象。
    local py_bin=""
    py_bin="/usr/bin/python3"
    [[ -x "${py_bin}" ]] || py_bin="$(command -v python3 2>/dev/null || true)"
    if [[ -z "${py_bin}" || ! -x "${py_bin}" ]]; then
      LOG_FILE=""
      LOG_FD=""
      warn "无法安全打开日志文件（缺少 python3；已丢弃文件日志）"
      return 0
    fi
    # 这里不能给 exec 加 2>/dev/null：exec 的重定向会永久作用于当前 shell（把整段 stderr 日志吞掉），
    # 而 `{ exec ...; } 2>/dev/null` 又会让进程替换 fork 出的接收器继承 /dev/null（拒绝警告上不了屏）。
    # 不加重定向：接收器继承 bash 原本的 stderr（O_NOFOLLOW/fstat 拒绝的白话警告直接上屏）；
    # 万一进程替换创建失败，bash 自身报错后走下面的降级分支。
    if ! exec {LOG_FD}> >("${py_bin}" -c "${LOG_SINK_PY}" "${LOG_FILE}" "${PKEXEC_UID}"); then
      LOG_FILE=""
      LOG_FD=""
      warn "无法打开日志文件（已丢弃文件日志）"
      return 0
    fi
    LOG_SINK_PID="$!"
    return 0
  fi
  if [[ -n "${LOG_FILE}" ]]; then
    mkdir -p "$(dirname "${LOG_FILE}")" 2>/dev/null || true
    touch "${LOG_FILE}" 2>/dev/null || true
    chmod 600 "${LOG_FILE}" 2>/dev/null || true
  fi
}

# 关闭日志接收管道并等接收器把管道里的日志落盘完（EXIT trap 调用；没启动接收器时是空操作）。
log_sink_close() {
  local fd="${LOG_FD}" pid="${LOG_SINK_PID}"
  LOG_FD=""
  LOG_SINK_PID=""
  if [[ -n "${fd}" ]]; then
    eval "exec ${fd}>&-" 2>/dev/null || true
  fi
  if [[ -n "${pid}" ]]; then
    wait "${pid}" 2>/dev/null || true
  fi
}

log() {
  local ts msg line
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  msg="$*"
  line="[${ts}] ${msg}"
  printf '%s\n' "${line}" >&2
  if [[ -n "${LOG_FD}" ]]; then
    printf '%s\n' "${line}" >&"${LOG_FD}" 2>/dev/null || true
  elif [[ -n "${LOG_FILE}" ]]; then
    printf '%s\n' "${line}" >> "${LOG_FILE}" 2>/dev/null || true
  fi
}
info() { log "INFO $*"; }
warn() { log "WARN $*"; }
die()  {
  log "FAIL $*"
  # 铸简台在子 shell 里跑预检时，用 ZJ_DIE_FILE 接管失败原因（由界面翻成白话 + 诊断码），
  # 不在此时弹工程术语错误框；CLI/旧路径没有该变量时维持原行为。
  if [[ -n "${ZJ_DIE_FILE:-}" ]]; then
    printf '%s\n' "$*" > "${ZJ_DIE_FILE}" 2>/dev/null || true
  elif [[ "${GUI_ACTIVE}" -eq 1 && -n "${GUI_ZENITY}" && -x "${GUI_ZENITY}" ]]; then
    "${GUI_ZENITY}" --error --title='枢元启动盘制作 · 铸简台' --width=560 --text="操作已中止：$*" >/dev/null 2>&1 || true
  fi
  exit 1
}

# 字符串含 CR/LF 返回 0（拼进提权参数或日志前做单行校验）。
has_newline() {
  case "$1" in
    *$'\n'*|*$'\r'*) return 0 ;;
    *) return 1 ;;
  esac
}

# 绝对路径逐级检查是否存在符号链接；是/相对路径返回 0，干净返回 1。
path_has_symlink() {
  local p="$1" rest cur=""
  case "${p}" in /*) ;; *) return 0 ;; esac
  rest="${p#/}"
  while [[ -n "${rest}" ]]; do
    if [[ "${rest}" == */* ]]; then
      cur="${cur}/${rest%%/*}"; rest="${rest#*/}"
    else
      cur="${cur}/${rest}"; rest=""
    fi
    [[ -L "${cur}" ]] && return 0
  done
  return 1
}

# root 侧（pkexec 提权子进程）在运行校验器前复核：摘要是 64 位小写 hex、路径是普通文件、
# 不是符号链接、路径链干净、属主是 root、当前 sha256sum 与摘要一致。任一不过返回 1 并设 VERIFY_ERR。
verify_py_setup_elevated() {
  VERIFY_ERR=""
  if [[ ! "${VERIFY_PY_SHA}" =~ ^[0-9a-f]{64}$ ]]; then
    VERIFY_ERR="校验器摘要缺失或格式无效，拒绝以管理员身份运行校验器"
    return 1
  fi
  if [[ -z "${VERIFY_PY}" || ! -f "${VERIFY_PY}" || -L "${VERIFY_PY}" ]] || path_has_symlink "${VERIFY_PY}"; then
    VERIFY_ERR="校验器路径不安全或不存在，拒绝以管理员身份运行校验器"
    return 1
  fi
  local owner got
  owner="$(stat -c '%u' -- "${VERIFY_PY}" 2>/dev/null || true)"
  if [[ "${owner}" != "0" ]]; then
    VERIFY_ERR="校验器不属 root，拒绝以管理员身份运行校验器"
    return 1
  fi
  got="$(sha256sum -- "${VERIFY_PY}" 2>/dev/null | awk '{print $1}')"
  if [[ "${got}" != "${VERIFY_PY_SHA}" ]]; then
    VERIFY_ERR="校验器摘要与确认阶段不一致，拒绝以管理员身份运行校验器"
    return 1
  fi
  return 0
}

require_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "缺少命令: $c"
  done
}

find_default_image() {
  local cand
  for cand in \
    "${SHUYUAN_IMAGE:-}" \
    "${SCRIPT_DIR}/shuyuan-install-usb.img" \
    "${SCRIPT_DIR}/../../release/installer/shuyuan-install-usb.img" \
    "${PWD}/shuyuan-install-usb.img" \
    "${PWD}/release/installer/shuyuan-install-usb.img"; do
    if [[ -n "${cand}" && -f "${cand}" ]]; then
      printf '%s\n' "${cand}"
      return 0
    fi
  done
  return 1
}

find_verify_py() {
  local cand
  # 提权启动器注入的快照校验器（root 所有、摘要已在 verify_py_setup_elevated 复核）优先。
  if [[ -n "${VERIFY_PY}" ]]; then
    printf '%s\n' "${VERIFY_PY}"
    return 0
  fi
  for cand in \
    "${SCRIPT_DIR}/shuyuan-verify-image.py" \
    "${SCRIPT_DIR}/../common/shuyuan-verify-image.py" \
    "${SCRIPT_DIR}/../Resources/shuyuan-verify-image.py"; do
    if [[ -f "${cand}" ]]; then
      printf '%s\n' "${cand}"
      return 0
    fi
  done
  return 1
}

human_size() {
  awk -v b="${1:-0}" 'BEGIN {
    gib=b/1073741824.0;
    if (gib >= 1024) printf "%.2f TiB", gib/1024.0;
    else printf "%.2f GiB", gib;
  }'
}

# 解析 lsblk -P 行中的 KEY="value" 字段。
lsblk_field() {
  local line="$1" key="$2"
  printf '%s\n' "${line}" | sed -n "s/.*[[:space:]]${key}=\"\([^\"]*\)\".*/\1/p" | head -n1
}

disk_kname() { basename "$1"; }

is_usb_disk() {
  local dev="$1" tran="" rm="" link=""
  tran="$(lsblk -ndo TRAN -- "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  rm="$(cat "/sys/block/$(disk_kname "${dev}")/removable" 2>/dev/null || echo 0)"
  link="$(readlink -f "/sys/block/$(disk_kname "${dev}")" 2>/dev/null || true)"
  if [[ "${tran}" == "usb" ]]; then
    return 0
  fi
  if [[ "${link}" == *"/usb"* ]]; then
    return 0
  fi
  if [[ "${rm}" == "1" && "${tran}" != "sata" && "${tran}" != "nvme" && "${tran}" != "ata" ]]; then
    return 0
  fi
  return 1
}

# 输出: 每行 "PATH<TAB>MODEL<TAB>SIZE_BYTES<TAB>SERIAL<TAB>TRAN"
enum_usb_disks() {
  local line path kname type size model serial tran rm
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    type="$(lsblk_field "${line}" TYPE)"
    [[ "${type}" == "disk" ]] || continue
    kname="$(lsblk_field "${line}" KNAME)"
    [[ -n "${kname}" ]] || continue
    path="/dev/${kname}"
    is_usb_disk "${path}" || continue
    size="$(lsblk_field "${line}" SIZE)"
    model="$(lsblk_field "${line}" MODEL)"
    serial="$(lsblk_field "${line}" SERIAL)"
    tran="$(lsblk_field "${line}" TRAN)"
    printf '%s\t%s\t%s\t%s\t%s\n' "${path}" "${model:-（未知型号）}" "${size:-0}" "${serial:--}" "${tran:-usb}"
  done < <(lsblk -P -b -o NAME,KNAME,TYPE,SIZE,MODEL,SERIAL,TRAN,RM 2>/dev/null || true)
}

cmd_list() {
  require_cmd lsblk
  local path model size serial tran count=0
  printf '%-10s %-26s %-10s %-20s %s\n' '设备' '型号' '容量' '序列号' '传输'
  printf '%-10s %-26s %-10s %-20s %s\n' '----------' '--------------------------' '----------' '--------------------' '----'
  while IFS=$'\t' read -r path model size serial tran; do
    [[ -n "${path}" ]] || continue
    count=$((count + 1))
    printf '/dev/%-6s %-26s %-10s %-20s %s\n' "$(basename "${path}")" "${model}" "$(human_size "${size}")" "${serial}" "${tran}"
  done < <(enum_usb_disks)
  if [[ "${count}" -eq 0 ]]; then
    printf '（未发现 USB 整盘设备）\n'
  fi
}

# 将 /dev/sdX1、/dev/mapper/...、btrfs 子卷 /dev/sda1[/@] 解析为其底层整盘设备路径（如 /dev/sda）。
# 查询失败或无法回溯到整盘时返回非零，由调用方 fail-closed 中止，绝不把分区名当整盘名返回。
backing_disk_of() {
  local src="$1" real="" chain="" line name kind cand=""
  [[ -n "${src}" ]] || return 1
  src="${src%%\[*}"
  real="$(readlink -f -- "${src}" 2>/dev/null)" || return 1
  [[ -b "${real}" ]] || return 1
  chain="$(lsblk -s -nr -o NAME,TYPE -- "${real}" 2>/dev/null)" || return 1
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    read -r name kind <<<"${line}" || true
    if [[ "${kind}" == "disk" ]]; then
      case "${name}" in
        /dev/*) cand="${name}" ;;
        *) cand="/dev/${name}" ;;
      esac
      cand="$(readlink -f -- "${cand}" 2>/dev/null || printf '%s' "${cand}")"
      printf '%s\n' "${cand}"
      return 0
    fi
  done <<<"${chain}"
  return 1
}

# 读取目标设备当前稳定身份快照。任一核心查询失败返回非零（fail-closed）。
# 覆盖规范路径、内核名、sysfs 物理路径、主次设备号、容量、传输、型号、序列号与 WWN：
# 确认后拔插/重新枚举导致同一 /dev/sdX 落到另一块盘时，至少一项会变化。
device_identity() {
  local dev="${1:-${DEVICE}}" kname sysfs size tran model serial wwn devno
  [[ -n "${dev}" && -b "${dev}" ]] || return 1
  dev="$(readlink -f -- "${dev}" 2>/dev/null)" || return 1
  kname="$(disk_kname "${dev}")"
  sysfs="$(readlink -f "/sys/class/block/${kname}" 2>/dev/null)" || return 1
  [[ -n "${sysfs}" && -d "${sysfs}" ]] || return 1
  tran="$(lsblk -ndo TRAN -- "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  model="$(lsblk -ndo MODEL -- "${dev}" 2>/dev/null | tr -s '[:space:]' ' ' | sed 's/^ //;s/ $//')" || return 1
  serial="$(lsblk -ndo SERIAL -- "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  wwn="$(lsblk -ndo WWN -- "${dev}" 2>/dev/null | tr -d '[:space:]' || true)"
  devno="$(lsblk -dno MAJ:MIN -- "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  [[ "${devno}" =~ ^[0-9]+:[0-9]+$ ]] || return 1
  if command -v blockdev >/dev/null 2>&1; then
    size="$(blockdev --getsize64 "${dev}" 2>/dev/null)" || return 1
  else
    size="$(lsblk -bndo SIZE -- "${dev}" 2>/dev/null | head -n1 | tr -d '[:space:]')" || return 1
  fi
  [[ "${size}" =~ ^[0-9]+$ ]] || return 1
  printf 'path=%s|kname=%s|sysfs=%s|devno=%s|size=%s|tran=%s|model=%s|serial=%s|wwn=%s' \
    "${dev}" "${kname}" "${sysfs}" "${devno}" "${size}" "${tran}" "${model}" "${serial}" "${wwn}"
}

verify_device_identity() {
  [[ -n "${DEVICE_ID}" ]] || die "缺少确认阶段的目标设备身份快照，拒绝写入"
  if [[ -n "${EXPECTED_DEVICE_ID}" && "${EXPECTED_DEVICE_ID}" != "${DEVICE_ID}" ]]; then
    die "目标设备 ${DEVICE} 与确认阶段记录的身份不一致（可能已拔出或被重新枚举为另一块盘），拒绝写入；请重新运行工具核对目标盘"
  fi
  local current
  current="$(device_identity "${DEVICE}")" \
    || die "无法重新读取目标设备 ${DEVICE} 的身份信息（可能已拔出），拒绝写入"
  if [[ "${current}" != "${DEVICE_ID}" ]]; then
    die "目标设备 ${DEVICE} 在确认后发生变化（可能已拔出或被重新枚举为另一块盘），拒绝写入；请重新运行工具核对目标盘"
  fi
}

verify_confirmed_image() {
  local want_sha="${EXPECTED_IMAGE_SHA}" want_size="${EXPECTED_IMAGE_SIZE}"
  [[ -n "${want_sha}" ]] || die "缺少确认阶段的镜像 SHA-256 快照，拒绝写入"
  [[ -n "${want_size}" ]] || die "缺少确认阶段的镜像大小快照，拒绝写入"
  verify_image || die "确认后镜像复验失败，拒绝写入"
  if [[ "${IMAGE_SHA}" != "${want_sha}" || "${IMAGE_SIZE}" != "${want_size}" ]]; then
    die "镜像在确认后发生变化（确认 SHA-256 ${want_sha} / ${want_size} bytes，当前 ${IMAGE_SHA} / ${IMAGE_SIZE} bytes），拒绝写入"
  fi
}

# D1084（CR-050）：确认/复验通过后不再按路径重开 ${IMAGE} 给 dd —— 校验的是哪一份 inode，写进 U 盘的就必须是同一份。
# 同 uid 进程在 verify_confirmed_image 之后把 ${IMAGE} 换成符号链接（如指向 root-only 文件）或另一份同大小镜像时：
# 旧版 root 的 dd 跟着路径读走替换对象（root 文件内容被写进攻击者可读的 U 盘 / 确认过的镜像被偷换）。
# 两种打开方式都只认「已校验的规范化路径 + 普通文件 + IMAGE_SIZE + 同一对象重算 SHA-256 == IMAGE_SHA」：
#   - 有 python3：IMG_FEED_PY 一次 O_NOFOLLOW|O_NONBLOCK 打开并复核，再 dup2 到 stdin 让 dd 从同一 fd 读（符号链接 ELOOP、FIFO 不阻塞）；
#   - 没有 python3（降级环境）：bash `exec {fd}<` + /proc/self/fd/<fd> 复核（readlink / 类型 / 大小 / sha256sum），dd if=/proc/self/fd/<fd>；
#     该降级路径打开时不带 O_NONBLOCK：打开前被换成 FIFO 时 root 会阻塞（同 uid 可做的 DoS；不写穿、不泄露）。
pin_image_fd_and_check() {
  local fd="$1" real ft sz got
  real="$(readlink /proc/self/fd/"${fd}" 2>/dev/null || true)"
  real="${real% (deleted)}"
  if [[ -z "${real}" || "${real}" != "${IMAGE}" ]]; then
    warn "写入前镜像路径复核未通过（打开的已不是已校验的镜像文件，可能被替换为符号链接）: ${real:-unknown}"
    return 1
  fi
  ft="$(stat -L -c '%F' /proc/self/fd/"${fd}" 2>/dev/null || true)"
  [[ "${ft}" == "regular file" ]] || { warn "写入前镜像不是普通文件（${ft:-unknown}），拒绝写入"; return 1; }
  sz="$(stat -L -c '%s' /proc/self/fd/"${fd}" 2>/dev/null || true)"
  [[ "${sz}" == "${IMAGE_SIZE}" ]] || { warn "写入前镜像大小（${sz:-unknown}）与已校验快照（${IMAGE_SIZE}）不一致，拒绝写入"; return 1; }
  got="$(sha256sum < /proc/self/fd/"${fd}" 2>/dev/null | awk '{print $1}')" || got=""
  [[ "${got}" == "${IMAGE_SHA}" ]] || { warn "写入前镜像内容与已校验 SHA-256 不一致（可能被替换），拒绝写入"; return 1; }
  return 0
}

# 把已校验的镜像写进设备：dd 的数据来源只能是「已校验的那一份 inode」。
write_verified_image() {
  local py_bin="" fd="" out="" rc=0
  py_bin="/usr/bin/python3"
  [[ -x "${py_bin}" ]] || py_bin="$(command -v python3 2>/dev/null || true)"
  if [[ -n "${py_bin}" && -x "${py_bin}" ]]; then
    out="$("${py_bin}" -c "${IMG_FEED_PY}" "${IMAGE}" "${DEVICE}" "${IMAGE_SHA}" "${IMAGE_SIZE}")" || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
      die "写入前镜像复核未通过（${out:-python3 退出码 ${rc}}），已拒绝写入"
    fi
    return 0
  fi
  warn "未找到 python3：镜像改走 bash fd 降级钉死路径"
  exec {fd}<"${IMAGE}" || { warn "无法打开安装镜像: ${IMAGE}"; return 1; }
  if ! pin_image_fd_and_check "${fd}"; then
    exec {fd}<&- 2>/dev/null || true
    return 1
  fi
  dd if="/proc/self/fd/${fd}" of="${DEVICE}" bs=4M conv=fsync status=progress
  rc=$?
  exec {fd}<&- 2>/dev/null || true
  return "${rc}"
}

check_device() {
  [[ -n "${DEVICE}" ]] || die "必须指定 --device（可先运行 --list 查看 USB 整盘）"
  [[ -b "${DEVICE}" ]] || die "${DEVICE} 不是块设备"
  DEVICE="$(readlink -f -- "${DEVICE}")"
  [[ -b "${DEVICE}" ]] || die "${DEVICE} 解析后不是块设备"

  local kname type tran
  kname="$(disk_kname "${DEVICE}")"
  case "${kname}" in
    loop*|ram*|zram*|sr*|dm-*|md*|nbd*|rbd*)
      die "${DEVICE} 是虚拟/特殊块设备（${kname}），拒绝写入" ;;
  esac

  type="$(lsblk -ndo TYPE -- "${DEVICE}" 2>/dev/null | tr -d '[:space:]')" \
    || die "lsblk 无法读取设备类型: ${DEVICE}"
  [[ "${type}" == "disk" ]] || die "${DEVICE} 不是整盘设备（TYPE=${type:-unknown}），不要指定分区"

  tran="$(lsblk -ndo TRAN -- "${DEVICE}" 2>/dev/null | tr -d '[:space:]')" \
    || die "lsblk 无法读取设备传输类型: ${DEVICE}"
  if ! is_usb_disk "${DEVICE}"; then
    if [[ "${ALLOW_NON_USB}" -eq 1 ]]; then
      warn "设备传输类型为 ${tran:-unknown}，不是 USB；已按 --allow-non-usb 放行，请确认没有选错盘"
    else
      die "${DEVICE} 不是 USB 设备（TRAN=${tran:-unknown}）；为防误写内置盘已拒绝（调试可加 --allow-non-usb）"
    fi
  fi

  # 任何子分区/卷被挂载都拒绝。先完整捕获 lsblk 输出再匹配：
  # 旧写法 `lsblk | grep -q` 在输出较大时会让 grep 提前退出、lsblk 收到 SIGPIPE(141)，
  # pipefail 下 if 条件变假，反而把“已挂载”当成“未挂载”放行。
  local mountpoints
  mountpoints="$(lsblk -nr -o MOUNTPOINT -- "${DEVICE}")" \
    || die "lsblk 无法读取挂载状态: ${DEVICE}"
  if grep -q '[^[:space:]]' <<<"${mountpoints}"; then
    die "${DEVICE} 或其分区当前已挂载，请先卸载（umount）后重试"
  fi

  # swap / LVM / LUKS / RAID / 文件系统线索：查询失败一律 fail-closed。
  local fstypes devtypes holders_out blocks blk holder_dir
  fstypes="$(lsblk -nr -o FSTYPE -- "${DEVICE}")" \
    || die "lsblk 无法读取文件系统类型: ${DEVICE}"
  if grep -qE '^(swap|LVM2_member|crypto_LUKS|linux_raid_member|zfs_member|bcache)$' <<<"${fstypes}"; then
    die "${DEVICE} 或其分区是 swap/LVM/LUKS/RAID/ZFS/BCache 成员，拒绝写入"
  fi
  devtypes="$(lsblk -nr -o TYPE -- "${DEVICE}")" \
    || die "lsblk 无法读取子设备类型列表: ${DEVICE}"
  if grep -Eq '^(lvm|crypt|raid[0-9]*)$' <<<"${devtypes}"; then
    die "${DEVICE} 含 LVM/crypt/RAID 上层设备，拒绝写入"
  fi
  if [[ -r "/proc/swaps" ]] && grep -qE "^${DEVICE}([0-9]+)?[[:space:]]" /proc/swaps 2>/dev/null; then
    die "${DEVICE} 正被用作 swap，拒绝写入"
  fi
  blocks="$(lsblk -nr -o NAME -- "${DEVICE}")" \
    || die "lsblk 无法枚举 ${DEVICE} 的子设备，拒绝写入"
  while IFS= read -r blk; do
    [[ -n "${blk}" ]] || continue
    blk="${blk##*/}"
    holder_dir="/sys/class/block/${blk}/holders"
    if [[ ! -d "${holder_dir}" ]]; then
      die "无法确认 ${blk} 是否被上层设备占用（缺少 ${holder_dir}），拒绝写入"
    fi
    if ! holders_out="$(ls -A -- "${holder_dir}" 2>&1)"; then
      die "无法读取 ${blk} 的 holder 列表: ${holders_out}"
    fi
    if [[ -n "${holders_out}" ]]; then
      die "${DEVICE} 的 ${blk} 正被上层设备占用（$(printf '%s' "${holders_out}" | tr '\n' ' ')），拒绝写入"
    fi
  done <<<"${blocks}"

  # 排除系统根盘及常见系统挂载点所在整盘。findmnt/设备链解析失败一律拒绝，
  # 不再用 `|| true`/`head` 管道把查询失败伪装成“未挂载系统盘”。
  local mp src disk
  for mp in / /boot /boot/efi /home /usr /var; do
    [[ -e "${mp}" ]] || continue
    src="$(findmnt -n -o SOURCE --target "${mp}" 2>/dev/null)" \
      || die "无法读取系统挂载点 ${mp} 的源设备，拒绝写入"
    src="${src%%$'\n'*}"
    [[ -n "${src}" ]] || die "无法确定系统挂载点 ${mp} 的源设备，拒绝写入"
    src="${src%%\[*}"
    if [[ -b "${src}" ]]; then
      disk="$(backing_disk_of "${src}")" \
        || die "无法解析系统挂载点 ${mp} 的源设备链: ${src}，拒绝写入"
      if [[ "${disk}" == "${DEVICE}" ]]; then
        die "拒绝写入系统盘：${mp} 挂载在 ${src}（底层整盘 ${disk}）"
      fi
    fi
  done

  local bytes
  if command -v blockdev >/dev/null 2>&1; then
    bytes="$(blockdev --getsize64 "${DEVICE}" 2>/dev/null || echo 0)"
  else
    bytes="$(lsblk -bndo SIZE -- "${DEVICE}" 2>/dev/null | head -n1 || echo 0)"
  fi
  [[ "${bytes}" =~ ^[0-9]+$ ]] || bytes=0
  if [[ "${bytes}" -lt $((4 * 1024 * 1024 * 1024)) ]]; then
    die "${DEVICE} 容量小于 4 GiB（${bytes} bytes），不适合作为安装盘"
  fi
  DEVICE_BYTES="${bytes}"
  DEVICE_ID="$(device_identity "${DEVICE}")" \
    || die "无法读取 ${DEVICE} 的稳定身份信息（型号/序列号/主次设备号/容量或 sysfs 路径），拒绝写入"
  if [[ "${DEVICE_ID}" != *"|size=${DEVICE_BYTES}|"* ]]; then
    die "${DEVICE} 的容量在设备检查期间发生变化，拒绝写入"
  fi
}

# 校验镜像并设置 IMAGE_SIZE / IMAGE_SHA。失败时打印原因并返回 1。
verify_image() {
  [[ -n "${IMAGE}" ]] || { warn "未指定镜像，且未在默认位置找到 shuyuan-install-usb.img"; return 1; }
  # D1081：镜像本身是符号链接（含悬空）时直接拒绝，与 common/shuyuan-verify-image.py（O_NOFOLLOW + lstat）
  # 和 macOS 端同口径——不能通过链接把校验/写入目标调到别处。只判最终组件；父目录中的符号链接不在此列，
  # 下面仍用 readlink -f 规范化相对路径与父目录，之后全程只用规范化路径。
  if [[ -L "${IMAGE}" ]]; then
    warn "镜像文件不能是符号链接: ${IMAGE}"
    return 1
  fi
  IMAGE="$(readlink -f -- "${IMAGE}" 2>/dev/null || printf '%s' "${IMAGE}")"
  [[ -f "${IMAGE}" ]] || { warn "镜像不存在: ${IMAGE}"; return 1; }

  # root 侧（pkexec 提权子进程，CR-034）：带了 --verify-py/--verify-py-sha 就先复核来源与摘要；
  # 不过直接 die（fail-closed），既不回落自定义路径，也不静默降级。
  if [[ "${EUID}" -eq 0 && ( -n "${VERIFY_PY}" || -n "${VERIFY_PY_SHA}" ) ]]; then
    if ! verify_py_setup_elevated; then
      die "${VERIFY_ERR}"
    fi
  fi

  local verify_py json py_bin
  if verify_py="$(find_verify_py)"; then
    py_bin="/usr/bin/python3"
    [[ -x "${py_bin}" ]] || py_bin="$(command -v python3 || true)"
    if [[ -n "${py_bin}" ]]; then
      if ! json="$("${py_bin}" "${verify_py}" "${IMAGE}" --json 2>&1)"; then
        warn "镜像校验失败: ${json}"
        return 1
      fi
      IMAGE_SHA="$("${py_bin}" -c 'import json,sys; print(json.load(sys.stdin)["sha256"])' <<<"${json}")"
      IMAGE_SIZE="$("${py_bin}" -c 'import json,sys; print(json.load(sys.stdin)["size"])' <<<"${json}")"
      info "镜像校验通过: ${IMAGE}（${IMAGE_SIZE} bytes, SHA-256 ${IMAGE_SHA}）"
      return 0
    fi
  fi

  # 无 Python3 或校验器时的降级校验（sha256 + MBR/GPT 签名 + 可选 sgdisk）。
  warn "未找到 python3/校验器，降级为 sha256sum + GPT 签名校验"
  require_cmd sha256sum stat dd od
  IMAGE_SIZE="$(stat -c '%s' -- "${IMAGE}")"
  [[ "${IMAGE_SIZE}" -ge 4096 ]] || { warn "镜像文件过小"; return 1; }
  if [[ $((IMAGE_SIZE % 512)) -ne 0 ]]; then
    warn "镜像大小不是 512 字节扇区的整数倍"; return 1
  fi
  if [[ -f "${IMAGE}.sha256" ]]; then
    local want got
    want="$(awk 'NR==1{print tolower($1)}' "${IMAGE}.sha256")"
    [[ "${want}" =~ ^[0-9a-f]{64}$ ]] || { warn "校验文件格式无效: ${IMAGE}.sha256"; return 1; }
    got="$(sha256sum -- "${IMAGE}" | awk '{print $1}')"
    [[ "${want}" == "${got}" ]] || { warn "镜像 SHA-256 与 .sha256 不一致"; return 1; }
    IMAGE_SHA="${got}"
  else
    IMAGE_SHA="$(sha256sum -- "${IMAGE}" | awk '{print $1}')"
    warn "未找到 ${IMAGE}.sha256，仅计算 SHA-256（无旁路比对）"
  fi
  [[ "$(dd if="${IMAGE}" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')" == "55aa" ]] \
    || { warn "镜像缺少 MBR 55AA 签名"; return 1; }
  [[ "$(dd if="${IMAGE}" bs=1 skip=512 count=8 status=none)" == "EFI PART" ]] \
    || { warn "镜像缺少 GPT 'EFI PART' 签名"; return 1; }
  if command -v sgdisk >/dev/null 2>&1; then
    sgdisk -v "${IMAGE}" >/dev/null 2>&1 || { warn "sgdisk 校验 GPT 失败"; return 1; }
    sgdisk -i 1 "${IMAGE}" 2>/dev/null | grep -qi 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' \
      || { warn "镜像 p1 不是 EFI System (EF00)"; return 1; }
  else
    warn "未找到 sgdisk：未精确校验 GPT CRC32 与 p1 EF00"
  fi
  info "镜像校验通过（降级模式）: ${IMAGE}（${IMAGE_SIZE} bytes, SHA-256 ${IMAGE_SHA}）"
  return 0
}

check_image_not_on_target() {
  [[ -n "${IMAGE}" && -n "${DEVICE}" && -b "${DEVICE}" ]] || return 0
  local df_out src img_disk
  df_out="$(df -P -- "${IMAGE}" 2>/dev/null)" \
    || die "无法判断镜像文件所在磁盘（df 失败），拒绝继续"
  src="$(awk 'NR==2{print $1}' <<<"${df_out}")"
  [[ -n "${src}" ]] || die "无法解析镜像文件所在磁盘（df 输出为空），拒绝继续"
  src="${src%%\[*}"
  if [[ -b "${src}" ]]; then
    img_disk="$(backing_disk_of "${src}")" \
      || die "无法解析镜像所在设备链: ${src}，拒绝继续"
    if [[ "${img_disk}" == "${DEVICE}" ]]; then
      die "镜像文件位于目标 U 盘本身（${DEVICE}）上，写入会破坏源镜像；请先把镜像拷到本机硬盘"
    fi
  fi
}

print_device_summary() {
  local path model size serial tran
  path="${DEVICE}"
  model="$(lsblk -ndo MODEL -- "${path}" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//' || true)"
  serial="$(lsblk -ndo SERIAL -- "${path}" 2>/dev/null | tr -s ' ' || true)"
  tran="$(lsblk -ndo TRAN -- "${path}" 2>/dev/null | tr -d ' ' || true)"
  printf '目标整盘: %s\n' "${path}"
  printf '  型号: %s\n' "${model:-（未知）}"
  printf '  序列号: %s\n' "${serial:--}"
  printf '  容量: %s (%s bytes)\n' "$(human_size "${DEVICE_BYTES}")" "${DEVICE_BYTES}"
  printf '  传输: %s\n' "${tran:-unknown}"
  printf '镜像: %s\n' "${IMAGE}"
  printf '  大小: %s (%s bytes)\n' "$(human_size "${IMAGE_SIZE}")" "${IMAGE_SIZE}"
  printf '  SHA-256: %s\n' "${IMAGE_SHA}"
  printf '模式: GPT + UEFI (non-CSM) + DD raw 镜像\n'
  printf '上机启动提示: 3A6000 关闭 Secure Boot 与 CSM（UEFI only），启动菜单选带 UEFI: 前缀的 U 盘\n'
  printf '写后读回校验: %s\n' "$([[ "${VERIFY}" -eq 1 ]] && echo '开启（SHA-256）' || echo '关闭')"
}

confirm_interactive() {
  if [[ "${ASSUME_YES}" -eq 1 ]]; then
    return 0
  fi
  local confirm=""
  cat >&2 <<EOF

============================================================
警告：即将彻底清空整块 U 盘，所有分区和数据不可恢复！
上机启动前请确认（3A6000 主板固件）：关闭 Secure Boot、关闭 CSM（UEFI only），启动菜单选带 UEFI: 前缀的 U 盘。
$(print_device_summary | sed 's/^/  /')
============================================================

EOF
  if [[ ! -t 0 ]]; then
    die "非交互环境需要加 --yes 才能写入；请确认目标设备无误"
  fi
  printf '如确认清空该 U 盘，请输入大写 INSTALL 后回车（其他任意输入取消）: ' >&2
  read -r confirm || true
  [[ "${confirm}" == "INSTALL" ]] || die "用户取消写入"
}

unmount_target() {
  local mps m
  mps="$(lsblk -nr -o MOUNTPOINT -- "${DEVICE}")" \
    || die "lsblk 无法读取挂载点，拒绝写入"
  while IFS= read -r m; do
    [[ -n "${m}" ]] || continue
    warn "发现挂载点 ${m}，尝试卸载"
    umount "${m}" 2>/dev/null || die "卸载 ${m} 失败，请手动 umount 后重试"
  done <<<"${mps}"
}

write_image() {
  require_cmd dd sync sha256sum
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "[dry-run] 检查通过，跳过确认与写入"
    print_device_summary
    return 0
  fi
  if [[ "${EUID}" -ne 0 ]]; then
    die "写入需要管理员权限：请用 sudo 运行，例如 sudo bash $0 --device ${DEVICE} --image '${IMAGE}'"
  fi
  # CLI 直接调用时以确认前已校验的镜像为快照；GUI 子进程由父进程经 --expect-* 传入。
  [[ -n "${EXPECTED_IMAGE_SHA}" ]] || EXPECTED_IMAGE_SHA="${IMAGE_SHA}"
  [[ -n "${EXPECTED_IMAGE_SIZE}" ]] || EXPECTED_IMAGE_SIZE="${IMAGE_SIZE}"
  verify_device_identity
  confirm_interactive
  # 用户确认后、卸载/打开块设备前重新核对：防确认窗口内拔插换盘或换源镜像。
  verify_device_identity
  verify_confirmed_image
  unmount_target
  verify_device_identity

  info "开始写入（DD 模式，bs=4M，conv=fsync）：${IMAGE} -> ${DEVICE}"
  # D1084（CR-050）：dd 不再按路径重开 ${IMAGE}；先钉死已校验的 fd 并复核（详见 write_verified_image）。
  write_verified_image || die "dd 写入失败"
  sync
  command -v blockdev >/dev/null 2>&1 && blockdev --flushbufs "${DEVICE}" 2>/dev/null || true

  info "刷新内核分区表"
  command -v partprobe >/dev/null 2>&1 && partprobe "${DEVICE}" 2>/dev/null || true
  command -v blockdev >/dev/null 2>&1 && blockdev --rereadpt "${DEVICE}" 2>/dev/null || true
  sleep 1

  info "分区表结果："
  lsblk -f "${DEVICE}" || true

  if command -v sgdisk >/dev/null 2>&1; then
    sgdisk -p "${DEVICE}" | sed -n '1,40p' || true
    sgdisk -i 1 "${DEVICE}" 2>/dev/null | grep -qi 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' \
      || die "写入后 p1 不是 EF00（EFI System），停止并检查"
    info "写入后 p1 类型码校验通过: EF00 (EFI System)"
  else
    warn "未找到 sgdisk，跳过写入后 p1=EF00 精确校验"
  fi

  if [[ "${DEVICE_BYTES}" -gt "${IMAGE_SIZE}" ]]; then
    warn "U 盘容量（${DEVICE_BYTES} B）大于镜像（${IMAGE_SIZE} B）：GPT 备份头位于镜像末尾而非设备末尾；多数固件按主 GPT 启动。如需要可用 sgdisk -e 修复（可选，会改变设备字节）"
  fi

  if [[ "${VERIFY}" -eq 1 ]]; then
    info "读回校验（镜像长度范围，SHA-256）..."
    local dst
    dst="$(dd if="${DEVICE}" bs=4M iflag=count_bytes,skip_bytes count="${IMAGE_SIZE}" status=none | sha256sum | awk '{print $1}')"
    [[ "${dst}" == "${IMAGE_SHA}" ]] || die "读回校验不一致: src=${IMAGE_SHA} dst=${dst}"
    info "读回校验通过: SHA-256 ${dst}"
  fi
  info "制作完成。请在 3A6000 上：关闭 Secure Boot / CSM → 选带 UEFI: 前缀的 U 盘启动。"
}

run_interactive_cli() {
  require_cmd lsblk
  [[ -n "${IMAGE}" ]] || IMAGE="$(find_default_image || true)"
  if [[ -z "${IMAGE}" ]]; then
    [[ -t 0 ]] || die "未找到默认镜像，请用 --image 指定"
    printf '请输入安装镜像路径（如 release/installer/shuyuan-install-usb.img）: ' >&2
    IFS= read -r IMAGE || true
    IMAGE="${IMAGE%\"}"; IMAGE="${IMAGE#\"}"
  fi
  verify_image || die "镜像校验未通过"
  [[ -n "${DEVICE}" ]] || {
    local rows=() path model size serial tran idx choice count
    while IFS=$'\t' read -r path model size serial tran; do
      [[ -n "${path}" ]] && rows+=("${path}"$'\t'"${model}"$'\t'"${size}"$'\t'"${serial}")
    done < <(enum_usb_disks)
    count="${#rows[@]}"
    [[ "${count}" -gt 0 ]] || die "未发现 USB 整盘设备；请插入 U 盘后重试（命令行可用 --list 查看）"
    printf '\n发现 %d 个 USB 整盘：\n' "${count}" >&2
    idx=1
    for row in "${rows[@]}"; do
      IFS=$'\t' read -r path model size serial <<<"${row}"
      printf '  [%d] %s | %s | %s | 序列号 %s\n' "${idx}" "${path}" "${model}" "$(human_size "${size}")" "${serial}" >&2
      idx=$((idx + 1))
    done
    printf '请输入要写入的编号（其他任意输入取消）: ' >&2
    if [[ ! -t 0 ]]; then die "非交互环境请用 --device 指定整盘设备"; fi
    IFS= read -r choice || true
    [[ "${choice}" =~ ^[0-9]+$ ]] || die "用户取消"
    (( choice >= 1 && choice <= count )) || die "编号无效"
    IFS=$'\t' read -r path model size serial <<<"${rows[$((choice - 1))]}"
    DEVICE="${path}"
  }
}

# ============================================================================
# 铸简台：zenity 四幕小白向导（选玉 → 验卷 → 铭刻 → 封验）
# 与 Windows 版 shuyuan-usb-maker.exe v2.1.1 同一套口径：
#   - 只看白话：弹窗文案不出现 /dev/sdX、DD、ISO、GPT、EF00、GRUB、Secure Boot、
#     CSM、UEFI、INSTALL 等工程术语；工程细节只进日志与诊断码（E01–E09）。
#   - 不误写系统盘：选盘只用 enum_usb_disks（USB 整盘，系统盘/非 U 盘已排除），
#     确认前再由 check_device 复核系统盘/已挂载/占用/容量。
#   - 朱砂确认：默认焦点在【止 · 取消】，必须亲自点【准 · 开始制作】才写入。
#   - 失败人话化：白话原因 + 诊断码 + 【重试】【换一个 U 盘】【保存诊断】【安全退出】。
#     【保存诊断】把现场写到本机状态目录（zhuojian-*.txt，600，只写本地不上传）。
# 底层复用 CLI 的同一套检查与写入函数（check_device / verify_image /
# check_image_not_on_target / verify_device_identity / dd + 读回），不新增绕过开关。
# ============================================================================
ZJ_TITLE='枢元启动盘制作 · 铸简台'
ZJ_ERR_FILE=''
# 失败页【保存诊断】用的原始失败原因（工程细节只进诊断文件，不进弹窗正文）。
ZJ_DIAG_DETAIL=''

# 所有弹窗统一走这里：标题固定；未显式传 --width 时默认 560。
zj_dlg() {
  local a hasw=0
  for a in "$@"; do
    [[ "${a}" == --width=* ]] && hasw=1
  done
  if [[ ${hasw} -eq 1 ]]; then
    "${ZENITY}" --title="${ZJ_TITLE}" "$@"
  else
    "${ZENITY}" --title="${ZJ_TITLE}" --width=560 "$@"
  fi
}

# 白话确认框：$1=正文 $2=确定按钮 $3=取消按钮 [$4=default-cancel 表示默认焦点放在取消]。
# 返回 0=点了确定；非 0=点了取消或关掉窗口。
zj_ask() {
  local text="$1" ok="$2" cancel="$3" dflag="${4:-}"
  local args=(--question --text="${text}" --ok-label="${ok}" --cancel-label="${cancel}")
  [[ "${dflag}" == "default-cancel" ]] && args+=(--default-cancel)
  zj_dlg "${args[@]}" >/dev/null 2>&1
}

# 单一“知道了”提示；窗口被关掉返回非 0（调用方按需 `|| true`）。
zj_info() {
  local text="$1" ok="${2:-知道了}"
  zj_dlg --info --text="${text}" --ok-label="${ok}" >/dev/null 2>&1
}

# 把内部失败原因翻成小白白话 + 诊断码（E01–E09），输出一行：CODE<TAB>白话。
# 诊断码与 Windows 版一致，只给客服/工程看，界面上只显示一句白话。
zj_classify() {
  local m="${1:-}"
  case "${m}" in
    *elevated-refused*|*启动文件完整性*|*校验器摘要*|*校验器路径*|*校验器不属*) printf 'E10\t工具文件可能被替换，或所在位置不安全，为安全起见已停止写入；请从官方下载处重新解压整个工具包后再试。' ;;
    *系统盘*)                       printf 'E04\t这是系统盘，不能写入；请换一个 U 盘。' ;;
    *管理员*|*权限*|*sudo*|*root*)  printf 'E01\t需要管理员权限来写入 U 盘，请允许后重试。' ;;
    *挂载*|*占用*|*holder*|*swap*|*LVM*|*crypt*|*LUKS*|*RAID*|*ZFS*) printf 'E02\tU 盘正被其他程序使用，请关闭文件窗口后重试。' ;;
    *容量*|*小于*)                  printf 'E03\tU 盘容量太小或小于安装镜像，请换一个更大的 U 盘。' ;;
    *读回*)                         printf 'E05\t读回校验没有通过，请先点【重试】；多次失败请换一个 USB 口或换一个 U 盘。' ;;
    *镜像*)                         printf 'E05\t安装镜像不完整或损坏，请重新下载安装包。' ;;
    *USB*|*整盘*|*块设备*|*loop*)   printf 'E04\t这个设备不是可用的 U 盘，请换一个 U 盘再试。' ;;
    *)                              printf 'E09\t写入未完成，请重试；多次失败请换一个 USB 口或换一个 U 盘。' ;;
  esac
}

# 子 shell 里 die() 写下的原始原因（供 zj_classify 翻译）。
zj_err_line() {
  local m=""
  m="$(sed -n '1p' "${ZJ_ERR_FILE}" 2>/dev/null)"
  printf '%s' "${m}"
}

# 设备预检：在子 shell 里跑 check_device + verify_device_identity——die 只退出子 shell，
# 原始原因写进 ZJ_ERR_FILE，界面不会被无提示关掉。成功则把规范化后的
# DEVICE / DEVICE_BYTES / DEVICE_ID 回传给父 shell；失败返回 1。
zj_probe_target() {
  local out="" line rc=0
  : > "${ZJ_ERR_FILE}" 2>/dev/null || true
  out="$( ( ZJ_DIE_FILE="${ZJ_ERR_FILE}"; check_device; verify_device_identity; \
            printf 'DEVICE=%s\nDEVICE_BYTES=%s\nDEVICE_ID=%s\n' "${DEVICE}" "${DEVICE_BYTES}" "${DEVICE_ID}" ) 2>/dev/null )"
  rc=$?
  [[ ${rc} -eq 0 ]] || return 1
  while IFS= read -r line; do
    case "${line}" in
      DEVICE=*)       DEVICE="${line#DEVICE=}" ;;
      DEVICE_BYTES=*) DEVICE_BYTES="${line#DEVICE_BYTES=}" ;;
      DEVICE_ID=*)    DEVICE_ID="${line#DEVICE_ID=}" ;;
    esac
  done <<<"${out}"
  return 0
}

# 镜像不能就在目标 U 盘上（否则写入会毁掉源镜像）；die 同样收进 ZJ_ERR_FILE。
zj_probe_image_location() {
  : > "${ZJ_ERR_FILE}" 2>/dev/null || true
  ( ZJ_DIE_FILE="${ZJ_ERR_FILE}"; check_image_not_on_target ) 2>/dev/null
}

# 诊断文件目录：与日志同属「本机状态目录」，不放桌面/下载目录，避免误当安装包传播。
# 可用 XDG_STATE_HOME 覆盖（测试用临时目录）。
zj_diag_dir() {
  printf '%s/shuyuan-usb-maker/diag' "${XDG_STATE_HOME:-${HOME:-/tmp}/.local/state}"
}

# 把本次失败的现场写成一份本机诊断文件（只写本地、不上传、权限 600）。
# 内容：版本 / 诊断码 / 白话原因 / 原始原因 / 所选 U 盘身份 / 镜像快照 / 最近日志。
# 成功把文件路径打到 stdout 并返回 0；任何一步失败返回 1 且不留下半成品文件。
zj_write_diag() {
  local dcode="$1" dzh="$2" dir ts f n=1 tail_n=60 made=0
  dir="$(zj_diag_dir)"
  mkdir -p -- "${dir}" 2>/dev/null || return 1
  # 不跟随符号链接目录：目录被换链时直接失败（fail-closed），写到别处比不写更糟。
  [[ -d "${dir}" && ! -L "${dir}" && -w "${dir}" ]] || return 1
  ts="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 00000000-000000)"
  # 用 noclobber（set -C → O_CREAT|O_EXCL）直接打开候选文件：同名符号链接/已存在对象一律 EEXIST，
  # 不跟随、不覆盖，换下一个候选名重试。不再先 -e/-L 检查再 > 打开——那中间有 TOCTOU 窗口，
  # 在同目录预置 zhuojian-<ts>.txt -> 目标文件 的符号链接即可让 > 截断目标（D1056）。
  while [[ "${n}" -le 200 ]]; do
    if [[ "${n}" -eq 1 ]]; then
      f="${dir}/zhuojian-${ts}.txt"
    else
      f="${dir}/zhuojian-${ts}-${n}.txt"
    fi
    if (
      umask 077
      set -C
      {
        printf '枢元启动盘制作 · 铸简台（Linux）诊断信息\n'
        printf '生成时间: %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)"
        printf '版本: %s\n' "${VERSION}"
        printf '诊断码: %s\n' "${dcode}"
        printf '白话原因: %s\n' "${dzh}"
        printf '原始原因: %s\n' "${ZJ_DIAG_DETAIL:-（未记录）}"
        printf '所选 U 盘: %s\n' "${DEVICE:-（未选择）}"
        printf 'U 盘容量: %s 字节\n' "${DEVICE_BYTES:-0}"
        printf 'U 盘身份: %s\n' "${DEVICE_ID:-（未记录）}"
        printf '安装镜像: %s\n' "${IMAGE:-（未选择）}"
        printf '镜像大小: %s 字节\n' "${IMAGE_SIZE:-0}"
        printf '镜像 SHA-256: %s\n' "${IMAGE_SHA:-（未计算）}"
        printf '日志文件: %s\n' "${LOG_FILE:-（无）}"
        printf '\n---- 最近日志（末尾 %s 行）----\n' "${tail_n}"
        if [[ -n "${LOG_FILE}" && -f "${LOG_FILE}" && ! -L "${LOG_FILE}" ]]; then
          tail -n "${tail_n}" -- "${LOG_FILE}" 2>/dev/null || true
        else
          printf '（日志文件不可读；完整日志请从终端输出获取）\n'
        fi
      } > "${f}" 2>/dev/null
    ) 2>/dev/null; then
      made=1
      break
    fi
    n=$((n + 1))
  done
  [[ "${made}" -eq 1 ]] || return 1
  [[ -f "${f}" && ! -L "${f}" && -s "${f}" ]] || { rm -f -- "${f}" 2>/dev/null; return 1; }
  chmod 600 -- "${f}" 2>/dev/null || true
  printf '%s' "${f}"
}

# 失败页选【保存诊断】：写诊断文件后弹窗告知路径（或白话说明为何没存下）。
zj_diag_action() {
  local dcode="$1" dzh="$2" path=""
  path="$(zj_write_diag "${dcode}" "${dzh}")" || path=""
  if [[ -n "${path}" ]]; then
    log "铸简台：诊断信息已保存 ${path}"
    zj_info "$(printf '诊断信息已保存：\n%s\n\n可以把它发给客服或开发者查看；本工具不会自动上传。' "${path}")" '知道了' || true
  else
    log "铸简台：诊断信息保存失败 code=${dcode}"
    zj_info "$(printf '没能保存诊断文件（目录不可写）。\n\n请记下诊断码：%s，交客服查看。' "${dcode}")" '知道了' || true
  fi
}

# 失败兜底：白话原因 + 诊断码，四选一【重试】【换一个 U 盘】【保存诊断】【安全退出】。
# 选【保存诊断】写完文件后回到本页（不改变已选的处理方式）。
# 输出 retry / swap / exit 之一；关窗口按 exit 处理。
zj_fail_choice() {
  local code="$1" text="$2" pick=""
  while :; do
    if ! pick="$(zj_dlg --height=280 --list \
          --text="$(printf '%s\n\n诊断码：%s（可交客服查看）' "${text}" "${code}")" \
          --column='编号' --column='怎么处理' --hide-column=1 --print-column=1 \
          --ok-label='确定' --cancel-label='安全退出' \
          'retry' '重试' 'swap' '换一个 U 盘' 'diag' '保存诊断' 'exit' '安全退出' 2>/dev/null)"; then
      printf 'exit'; return 0
    fi
    case "${pick}" in
      retry|swap|exit) printf '%s' "${pick}"; return 0 ;;
      diag) zj_diag_action "${code}" "${text}" ;;
    esac
  done
}

# 幕一 · 选玉（选择 U 盘）。成功设置 DEVICE 返回 0；用户取消/关窗口返回 1。
zj_act_pick_disk() {
  local rows=() row path model size serial tran count choice first
  local args=()
  while :; do
    rows=()
    while IFS=$'\t' read -r path model size serial tran; do
      [[ -n "${path}" ]] && rows+=("${path}"$'\t'"${model}"$'\t'"${size}"$'\t'"${serial}")
    done < <(enum_usb_disks)
    count="${#rows[@]}"
    if [[ "${count}" -eq 0 ]]; then
      if ! zj_ask "$(printf '未发现可用的 U 盘。\n\n请插入 U 盘后点【刷新】。\n（系统盘和其他非 U 盘设备已自动排除：不会显示，也不会被写入。）')" "刷新" "安全退出" default-cancel; then
        log "铸简台：无可用 U 盘，用户选择安全退出"
        return 1
      fi
      continue
    fi
    args=(--radiolist --width=700 --height=320 --print-column=2 --hide-column=2 \
          --ok-label='下一步 · 选好了' --cancel-label='安全退出')
    args+=(--column='选择' --column='设备' --column='型号' --column='容量' --column='序列号')
    for row in "${rows[@]}"; do
      IFS=$'\t' read -r path model size serial <<<"${row}"
      # 只有一只可用 U 盘时默认选中；多只时不预选，必须由用户亲自点选。
      first=FALSE
      [[ "${count}" -eq 1 ]] && first=TRUE
      args+=("${first}" "${path}" "${model}" "$(human_size "${size}")" "${serial}")
    done
    if ! choice="$(zj_dlg --text="$(printf '第一步 · 选择 U 盘（选玉）\n请选择要制作成启动盘的那只 U 盘。')" "${args[@]}" 2>/dev/null)"; then
      log "铸简台：用户在选盘窗口取消"
      return 1
    fi
    if [[ -z "${choice}" ]]; then
      zj_info "$(printf '还没有选中 U 盘。\n请在列表里点选一只，再点【下一步 · 选好了】。')" '重新选择' || return 1
      continue
    fi
    DEVICE="${choice}"
    log "铸简台：用户选择设备 ${DEVICE}"
    return 0
  done
}

# 幕二 · 验卷（选择安装镜像）。成功设置 IMAGE / IMAGE_SIZE / IMAGE_SHA 返回 0；取消返回 1。
zj_act_pick_image() {
  local cand="" start_dir=""
  cand="${IMAGE:-}"
  if [[ -z "${cand}" ]]; then cand="$(find_default_image || true)"; fi
  while :; do
    if [[ -n "${cand}" ]]; then
      IMAGE="${cand}"
      if verify_image; then
        if zj_ask "$(printf '第二步 · 选择安装镜像（验卷）\n\n已找到安装镜像：\n%s（约 %s）\n\n镜像检查通过，可以用于制作启动盘。' "$(basename -- "${IMAGE}")" "$(human_size "${IMAGE_SIZE}")")" "用这个镜像" "选择其他镜像…" default-cancel; then
          log "铸简台：使用镜像 ${IMAGE}（${IMAGE_SIZE} bytes, SHA-256 ${IMAGE_SHA}）"
          return 0
        fi
      else
        if ! zj_ask "$(printf '第二步 · 选择安装镜像（验卷）\n\n这个安装镜像不完整或已损坏。\n请重新下载安装包，或选择另一个镜像文件。\n\n（文件：%s）' "$(basename -- "${IMAGE}")")" "选择其他镜像…" "安全退出" default-cancel; then
          log "铸简台：镜像校验未通过，用户选择安全退出"
          return 1
        fi
      fi
    fi
    start_dir="${PWD}"
    if [[ -n "${cand}" ]]; then
      start_dir="$(dirname -- "$(readlink -f -- "${cand}" 2>/dev/null || printf '%s' "${cand}")")"
    fi
    if ! IMAGE="$(zj_dlg --file-selection --filename="${start_dir}/" \
          --file-filter='安装镜像 (*.img) | *.img' --file-filter='所有文件 | *' 2>/dev/null)" || [[ -z "${IMAGE}" ]]; then
      log "铸简台：用户在镜像选择窗口取消"
      return 1
    fi
    cand="${IMAGE}"
    log "铸简台：用户选择镜像文件 ${IMAGE}"
  done
}

# 提权启动器（root 侧由 /bin/bash -c 执行；CR-034，收口 D1010。与 macOS CR-033 同一套口径）。
# 参数：$1 脚本路径 $2 脚本 SHA-256 $3 校验器路径(可空) $4 校验器 SHA-256(可空) $5 调用者 uid，其后为原样转交的 --device …
# ① 路径链校验：绝对路径、无符号链接、无 . / .. / 空段、无 CR/LF；逐级属主为 root 或调用者；
#    逐级非 world-writable；目录 group-writable 仅当属主 root；普通文件禁止 group/other-writable。
# ② 复制两份文件到 0700 快照目录（/run，回落 /tmp；pwd -P 规范化）并对副本复核 SHA-256。
# ③ exec 快照副本并注入 --verify-py / --verify-py-sha。拒绝时 stderr 打 elevated-refused 并 exit 98/99。
zj_elev_launcher() {
  cat <<'LAUNCHER'
set -u
pathok() {
  local p="$1" caller="$2" rest cur owner m
  case "$p" in /*) ;; *) return 1 ;; esac
  case "$p" in *"//"*|*"/../"*|*"/./"*|*/..|*/.|*$'\n'*|*$'\r'*) return 1 ;; esac
  rest="${p#/}"; cur=""
  while [ -n "$rest" ]; do
    case "$rest" in
      */*) cur="$cur/${rest%%/*}"; rest="${rest#*/}" ;;
      *)   cur="$cur/$rest"; rest="" ;;
    esac
    [ -L "$cur" ] && return 1
    [ -e "$cur" ] || return 1
    owner=$(stat -c %u -- "$cur" 2>/dev/null) || return 1
    [ "$owner" = 0 ] || [ "$owner" = "$caller" ] || return 1
    m=$(stat -c %a -- "$cur" 2>/dev/null) || return 1
    case "$m" in ''|*[!0-7]*) return 1 ;; esac
    m=$((0$m))
    [ $((m & 2)) -ne 0 ] && return 1
    if [ -d "$cur" ]; then
      if [ $((m & 020)) -ne 0 ] && [ "$owner" != 0 ]; then return 1; fi
    elif [ -f "$cur" ]; then
      [ $((m & 022)) -ne 0 ] && return 1
    else
      return 1
    fi
  done
  [ -f "$p" ] && [ ! -L "$p" ]
}
[ "$#" -ge 5 ] || { echo "elevated-refused: 参数不足" >&2; exit 99; }
[ "$(id -u)" = 0 ] || { echo "elevated-refused: 未取得管理员权限" >&2; exit 99; }
P_SELF="$1"; P_SHA="$2"; P_PY="$3"; P_PYSHA="$4"
caller="${PKEXEC_UID:-$5}"
case "$caller" in ''|*[!0-9]*) echo "elevated-refused: 调用者身份无效" >&2; exit 99 ;; esac
case "$P_SHA" in ''|*[!0-9a-f]*) echo "elevated-refused: 启动文件摘要格式无效" >&2; exit 99 ;; esac
[ "${#P_SHA}" -eq 64 ] || { echo "elevated-refused: 启动文件摘要格式无效" >&2; exit 99; }
if [ -n "$P_PY" ] || [ -n "$P_PYSHA" ]; then
  case "$P_PYSHA" in ''|*[!0-9a-f]*) echo "elevated-refused: 校验器摘要格式无效" >&2; exit 99 ;; esac
  [ "${#P_PYSHA}" -eq 64 ] || { echo "elevated-refused: 校验器摘要格式无效" >&2; exit 99; }
  [ -n "$P_PY" ] || { echo "elevated-refused: 校验器路径缺失" >&2; exit 99; }
fi
pathok "$P_SELF" "$caller" || { echo "elevated-refused: 启动文件位置或属主不安全" >&2; exit 99; }
if [ -n "$P_PY" ]; then
  pathok "$P_PY" "$caller" || { echo "elevated-refused: 校验器位置或属主不安全" >&2; exit 99; }
fi
d=$(mktemp -d /run/sy-elev.XXXXXX 2>/dev/null || mktemp -d /tmp/sy-elev.XXXXXX) || { echo "elevated-refused: 无法创建安全快照目录" >&2; exit 97; }
d=$(cd "$d" && pwd -P) || { rm -rf "$d"; echo "elevated-refused: 快照目录异常" >&2; exit 97; }
trap 'rm -rf -- "$d" 2>/dev/null || true' EXIT
chmod 700 "$d" || { echo "elevated-refused: 快照目录权限异常" >&2; exit 97; }
cat -- "$P_SELF" > "$d/shuyuan-usb-maker.sh" || { echo "elevated-refused: 无法建立快照" >&2; exit 97; }
h1=$(sha256sum -- "$d/shuyuan-usb-maker.sh" | awk '{print $1}')
if [ "$h1" != "$P_SHA" ]; then echo "elevated-refused: 快照摘要与确认阶段不一致" >&2; exit 98; fi
P4="$P_PYSHA"
if [ -n "$P_PY" ]; then
  cat -- "$P_PY" > "$d/shuyuan-verify-image.py" || { echo "elevated-refused: 无法建立快照" >&2; exit 97; }
  h2=$(sha256sum -- "$d/shuyuan-verify-image.py" | awk '{print $1}')
  if [ "$h2" != "$P_PYSHA" ]; then echo "elevated-refused: 快照摘要与确认阶段不一致" >&2; exit 98; fi
  shift 5
  exec /bin/bash "$d/shuyuan-usb-maker.sh" --verify-py "$d/shuyuan-verify-image.py" --verify-py-sha "$P4" "$@"
fi
shift 5
exec /bin/bash "$d/shuyuan-usb-maker.sh" "$@"
LAUNCHER
}

# 启动写入子进程（非 root 时经 pkexec 提权）。子进程带 --expect-* 快照重新校验设备身份与镜像，
# 不信任界面上的显示值。非 root 时不再让 pkexec 直接执行用户可写脚本/校验器（CR-034）：
# 确认后对 SELF 与校验器算 SHA-256，经 /bin/bash -c 固定启动器交由 root 复核路径并快照后 exec 副本。
# 成功设置 ZJ_CHILD_PID 并返回 0；找不到 pkexec 返回 1；启动文件完整性无法确认返回 2（fail-closed）。
zj_spawn_writer() {
  local logf="$1" verify_flag="--verify" pkexec_bin="" verify_py="" self_sha="" py_sha=""
  [[ "${VERIFY}" -eq 1 ]] || verify_flag="--no-verify"
  if [[ "${EUID}" -ne 0 ]]; then
    pkexec_bin="$(command -v pkexec || true)"
    [[ -n "${pkexec_bin}" ]] || return 1
    verify_py="$(find_verify_py || true)"
    self_sha="$(sha256sum -- "${SELF}" 2>/dev/null | awk '{print $1}')"
    py_sha=""
    if [[ -n "${verify_py}" ]]; then
      py_sha="$(sha256sum -- "${verify_py}" 2>/dev/null | awk '{print $1}')"
    fi
    if [[ ! "${self_sha}" =~ ^[0-9a-f]{64}$ ]] \
       || { [[ -n "${verify_py}" ]] && [[ ! "${py_sha}" =~ ^[0-9a-f]{64}$ ]]; } \
       || has_newline "${SELF}${verify_py}${DEVICE}${IMAGE}${logf}${EXPECTED_DEVICE_ID}${EXPECTED_IMAGE_SHA}${EXPECTED_IMAGE_SIZE}"; then
      log "铸简台：启动文件完整性无法确认，已拒绝提权"
      return 2
    fi
    "${pkexec_bin}" /bin/bash -c "$(zj_elev_launcher)" sy-elev \
      "${SELF}" "${self_sha}" "${verify_py}" "${py_sha}" "$(id -u)" \
      --device "${DEVICE}" --image "${IMAGE}" "${verify_flag}" --yes --log "${logf}" \
      --expect-device-id "${EXPECTED_DEVICE_ID}" --expect-sha "${EXPECTED_IMAGE_SHA}" --expect-size "${EXPECTED_IMAGE_SIZE}" >/dev/null 2>&1 &
  else
    "${SELF}" --device "${DEVICE}" --image "${IMAGE}" "${verify_flag}" --yes --log "${logf}" \
      --expect-device-id "${EXPECTED_DEVICE_ID}" --expect-sha "${EXPECTED_IMAGE_SHA}" --expect-size "${EXPECTED_IMAGE_SIZE}" >/dev/null 2>&1 &
  fi
  ZJ_CHILD_PID=$!
  return 0
}

# 幕三 · 铭刻（开始制作）+ 幕四 · 封验（读回校验完成）。
# 返回：0=完成；10=安全退出；11=回幕二（确认页点了【止】）；12=回幕一（换 U 盘 / 再做一个）。
zj_act_write_and_finish() {
  local code_zh code zh m pick dmodel dsize text logf pid wrc fifo_dir fifo zpid fail_line done_note spawn_rc
  while :; do
    # 1) 设备预检：系统盘 / 已挂载 / 被占用 / 非 U 盘 / 容量过小，全部在子 shell 里判。
    if ! zj_probe_target; then
      m="$(zj_err_line)"
      code_zh="$(zj_classify "${m}")"
      code="${code_zh%%$'\t'*}"; zh="${code_zh#*$'\t'}"
      log "铸简台：设备预检未通过 code=${code} reason=${m}"
      ZJ_DIAG_DETAIL="${m}"
      pick="$(zj_fail_choice "${code}" "${zh}")"
      case "${pick}" in
        retry) continue ;;
        swap)  return 12 ;;
        *)     return 10 ;;
      esac
    fi

    # 2) 容量：U 盘比镜像小就不进入确认。
    if [[ "${DEVICE_BYTES}" -lt "${IMAGE_SIZE}" ]]; then
      log "铸简台：容量不足 device_bytes=${DEVICE_BYTES} image_size=${IMAGE_SIZE}"
      ZJ_DIAG_DETAIL="容量不足: device_bytes=${DEVICE_BYTES} image_size=${IMAGE_SIZE}"
      pick="$(zj_fail_choice "E03" "U 盘容量小于安装镜像，请换一个更大的 U 盘。")"
      case "${pick}" in
        swap)  return 12 ;;
        retry) continue ;;
        *)     return 10 ;;
      esac
    fi

    # 3) 镜像不能就在这只 U 盘上。
    if ! zj_probe_image_location; then
      m="$(zj_err_line)"
      code_zh="$(zj_classify "${m}")"
      code="${code_zh%%$'\t'*}"; zh="${code_zh#*$'\t'}"
      log "铸简台：镜像位置复核未通过 code=${code} reason=${m}"
      ZJ_DIAG_DETAIL="${m}"
      pick="$(zj_fail_choice "${code}" "${zh}")"
      case "${pick}" in
        swap)  return 12 ;;
        retry) continue ;;
        *)     return 10 ;;
      esac
    fi

    # 4) 朱砂确认：默认焦点在【止 · 取消】；必须亲自点【准 · 开始制作】才进入写入。
    dmodel="$(lsblk -ndo MODEL -- "${DEVICE}" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//' || true)"
    dsize="$(human_size "${DEVICE_BYTES}")"
    text="$(printf '第三步 · 开始制作（铭刻）\n\n将清空这只 U 盘的全部数据，而且无法恢复：\n\n  U 盘：%s（约 %s）\n  镜像：%s（约 %s）\n\n点【止 · 取消】不会写入任何数据。确定开始制作吗？' \
      "${dmodel:-（未知型号）}" "${dsize}" "$(basename -- "${IMAGE}")" "$(human_size "${IMAGE_SIZE}")")"
    if ! zj_ask "${text}" "准 · 开始制作" "止 · 取消" default-cancel; then
      log "铸简台：用户在确认页点【止】"
      return 11
    fi

    # 5) 把确认时的设备身份与镜像快照交给写入子进程复核（防确认后拔插换盘/换镜像）。
    EXPECTED_DEVICE_ID="${DEVICE_ID}"
    EXPECTED_IMAGE_SHA="${IMAGE_SHA}"
    EXPECTED_IMAGE_SIZE="${IMAGE_SIZE}"

    if [[ "${EUID}" -ne 0 ]] && ! command -v pkexec >/dev/null 2>&1; then
      log "铸简台：未找到 pkexec，无法图形化提权"
      zj_info "$(printf '需要管理员权限才能写入 U 盘，但系统里没有找到图形授权工具。\n\n请在终端里运行：\nsudo bash %s --gui\n然后输入密码。' "${SELF}")" 知道了 || true
      return 10
    fi
    if [[ "${EUID}" -ne 0 ]]; then
      zj_info "$(printf '接下来系统会弹出授权窗口。\n请选择【是】或输入管理员密码；授权后就开始写入。')" '好的' || true
    fi

    # 6) 写入 + 读回校验：脉冲进度条，期间不能取消，提示勿拔盘勿关窗。
    logf="${LOG_FILE}"
    if ! mkdir -p "$(dirname "${logf}")" 2>/dev/null; then
      # 状态目录建不出来（HOME 缺失/只读等）时，不再退回可预测的 /tmp/…$$ 固定名：
      # 改用 mktemp 独占新建（O_EXCL、0600、名字不可猜）；再失败就只写 /dev/null，不落文件日志。
      logf="$(mktemp "${TMPDIR:-/tmp}/shuyuan-usb-zj.XXXXXX.log" 2>/dev/null)" || logf="/dev/null"
    fi
    : > "${logf}" 2>/dev/null || true
    [[ "${logf}" == "/dev/null" ]] || chmod 600 "${logf}" 2>/dev/null || true
    zj_spawn_writer "${logf}"; spawn_rc=$?
    if [[ "${spawn_rc}" -eq 2 ]]; then
      log "铸简台：启动文件完整性无法确认，已拒绝提权 code=E10"
      ZJ_DIAG_DETAIL="elevated-refused: 启动文件完整性无法确认（摘要/换行校验未通过）"
      pick="$(zj_fail_choice "E10" "工具文件可能被替换，或所在位置不安全，为安全起见已停止写入；请从官方下载处重新解压整个工具包后再试。")"
      case "${pick}" in
        retry) continue ;;
        swap)  return 12 ;;
        *)     return 10 ;;
      esac
    elif [[ "${spawn_rc}" -ne 0 ]]; then
      log "铸简台：写入子进程启动失败"
      zj_info "$(printf '无法启动写入程序，请重新打开本工具再试。')" 知道了 || true
      return 10
    fi
    pid="${ZJ_CHILD_PID}"
    fifo_dir="$(mktemp -d "${TMPDIR:-/tmp}/shuyuan-usb-progress.XXXXXX" 2>/dev/null)"
    fifo=""
    if [[ -n "${fifo_dir}" ]]; then
      fifo="${fifo_dir}/progress"
      mkfifo "${fifo}" 2>/dev/null || { rm -rf -- "${fifo_dir}" 2>/dev/null; fifo_dir=""; fifo=""; }
    fi
    if [[ -z "${fifo_dir}" ]]; then
      log "铸简台：无法创建进度通道"
      zj_info "$(printf '无法显示制作进度，请重新打开本工具再试。')" 知道了 || true
      return 10
    fi
    "${ZENITY}" --title="${ZJ_TITLE}" --progress --pulsate --auto-close --no-cancel \
      --text="$(printf '请勿拔出 U 盘，也不要关闭本窗口……\n正在写入并校验，通常需要几分钟。')" < "${fifo}" &
    zpid=$!
    exec 9>"${fifo}"
    wait "${pid}"; wrc=$?
    exec 9>&-
    wait "${zpid}" 2>/dev/null || true
    rm -rf -- "${fifo_dir}" 2>/dev/null || true

    if [[ "${wrc}" -eq 0 ]]; then
      # 幕四 · 封验：写后读回校验已在子进程里完成，成功才到这里。
      done_note=""
      [[ "${VERIFY}" -eq 1 ]] || done_note=$'\n\n注意：本次按 --no-verify 没有做写后读回校验。'
      text="$(printf '第四步 · 制作完成（封验）\n\n启动盘已就绪，请拔出 U 盘。\n\n下一步：把 U 盘插到 3A6000 上，开机时选择从 U 盘启动，就能进入枢元安装程序。\n（若主板设置里开着“安全启动”，请先把它关掉。）%s' "${done_note}")"
      if zj_ask "${text}" "完成" "再做一个"; then
        log "铸简台：制作完成"
        return 0
      fi
      log "铸简台：用户选择再做一个"
      return 12
    fi

    # 7) 失败兜底：取子进程日志里最后一条 FAIL，翻成白话 + 诊断码；给【重试】【换一个 U 盘】【安全退出】。
    fail_line="$(grep -a '] FAIL ' "${logf}" 2>/dev/null | tail -n 1 | sed 's/^.*] FAIL //' || true)"
    [[ -n "${fail_line}" ]] || fail_line="$(tail -n 20 "${logf}" 2>/dev/null || true)"
    # 提权启动器拒绝了不安全的启动文件（exit 98 摘要不符 / 99 路径或身份不过）：翻成 E10 白话。
    if [[ "${wrc}" -eq 98 || "${wrc}" -eq 99 ]]; then
      fail_line="elevated-refused: 启动文件位置、属主或摘要复核未通过（提权阶段退出码 ${wrc}）"
    fi
    code_zh="$(zj_classify "${fail_line}")"
    code="${code_zh%%$'\t'*}"; zh="${code_zh#*$'\t'}"
    log "铸简台：写入失败 rc=${wrc} code=${code} reason=${fail_line}"
    ZJ_DIAG_DETAIL="${fail_line}"
    pick="$(zj_fail_choice "${code}" "${zh}")"
    case "${pick}" in
      retry) continue ;;
      swap)  return 12 ;;
      *)     return 10 ;;
    esac
  done
}

# 图形入口：四幕主循环。找不到 zenity / 没有图形显示时返回 1，由 main 回退终端交互。
# 进入弹窗流程后一律以 exit 结束（0=完成/用户主动退出，1=异常）。
zj_gui_main() {
  ZENITY="$(command -v zenity || true)"
  if [[ -z "${ZENITY}" || ( -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ) ]]; then
    warn "未找到 zenity 或无图形显示，回退到终端交互模式"
    GUI=0
    return 1
  fi
  # 弹窗流程里每一步都显式判返回码；关掉 errexit，避免某条辅助命令失败就静默关窗。
  set +e
  GUI_ACTIVE=1
  GUI_ZENITY="${ZENITY}"
  ZJ_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/shuyuan-zj-err.XXXXXX" 2>/dev/null)"
  # 失败时不退回可预测的 /tmp/…$$ 固定名（sticky /tmp 下可能被预置符号链接跟随），直接丢弃文件通道。
  if [[ -z "${ZJ_ERR_FILE}" ]]; then ZJ_ERR_FILE="/dev/null"; fi
  log "铸简台启动（${VERSION}）"

  local wrc=0
  while :; do
    zj_act_pick_disk || exit 0
    while :; do
      zj_act_pick_image || exit 0
      wrc=0
      zj_act_write_and_finish
      wrc=$?
      if [[ "${wrc}" -ne 11 ]]; then break; fi
    done
    case "${wrc}" in
      0|10) exit 0 ;;
      12)   continue ;;
      *)    exit 1 ;;
    esac
  done
}
parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -l|--list) LIST_ONLY=1; shift ;;
      -d|--device) [[ $# -ge 2 ]] || die "$1 缺少参数"; DEVICE="$2"; shift 2 ;;
      -i|--image) [[ $# -ge 2 ]] || die "$1 缺少参数"; IMAGE="$2"; shift 2 ;;
      --check-image) CHECK_IMAGE=1; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      --verify) VERIFY=1; shift ;;
      --no-verify) VERIFY=0; shift ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      --gui) GUI=1; shift ;;
      --allow-non-usb) ALLOW_NON_USB=1; shift ;;
      --log) [[ $# -ge 2 ]] || die "$1 缺少参数"; LOG_FILE="$2"; shift 2 ;;
      # 内部参数：GUI 父进程传给提权子进程的确认阶段快照，不面向最终用户。
      --expect-device-id) [[ $# -ge 2 && -n "$2" ]] || die "$1 缺少参数"; EXPECTED_DEVICE_ID="$2"; shift 2 ;;
      --expect-sha) [[ $# -ge 2 && -n "$2" ]] || die "$1 缺少参数"; EXPECTED_IMAGE_SHA="$2"; shift 2 ;;
      --expect-size) [[ $# -ge 2 && -n "$2" ]] || die "$1 缺少参数"; EXPECTED_IMAGE_SIZE="$2"; shift 2 ;;
      # 内部参数：提权启动器注入的快照校验器路径与摘要（root 侧在 verify_image 里复核，见 verify_py_setup_elevated）。
      --verify-py) [[ $# -ge 2 ]] || die "$1 缺少参数"; VERIFY_PY="$2"; shift 2 ;;
      --verify-py-sha) [[ $# -ge 2 ]] || die "$1 缺少参数"; VERIFY_PY_SHA="$2"; shift 2 ;;
      --version) printf 'shuyuan-usb-maker (Linux) %s\n' "${VERSION}"; exit 0 ;;
      -h|--help) usage; exit 0 ;;
      *) die "未知参数: $1" ;;
    esac
  done
  if [[ -n "${EXPECTED_IMAGE_SHA}" && ! "${EXPECTED_IMAGE_SHA}" =~ ^[0-9a-f]{64}$ ]]; then
    die "--expect-sha 必须为 64 位小写十六进制 SHA-256"
  fi
  if [[ -n "${EXPECTED_IMAGE_SIZE}" && ! "${EXPECTED_IMAGE_SIZE}" =~ ^[1-9][0-9]*$ ]]; then
    die "--expect-size 必须为正整数（字节）"
  fi
}

main() {
  parse_args "$@"
  # 以提权启动器快照副本运行（SCRIPT_DIR 形如 sy-elev.XXXXXX）：退出时清掉快照目录（root 所有、0700）。
  # 两种情况都在 EXIT 时先 log_sink_close（关日志管道、等接收器落盘完，CR-041），再清快照目录。
  case "$(basename -- "${SCRIPT_DIR}")" in
    sy-elev.*) trap 'log_sink_close; rm -rf -- "${SCRIPT_DIR}" 2>/dev/null || true' EXIT ;;
    *)         trap 'log_sink_close' EXIT ;;
  esac
  log_file_setup

  if [[ "${LIST_ONLY}" -eq 1 ]]; then
    cmd_list
    exit 0
  fi

  if [[ -z "${IMAGE}" ]]; then
    IMAGE="$(find_default_image || true)"
  fi

  if [[ "${CHECK_IMAGE}" -eq 1 ]]; then
    [[ -n "${IMAGE}" ]] || die "未找到默认镜像，请用 --image 指定"
    verify_image || exit 1
    exit 0
  fi

  if [[ "${GUI}" -eq 1 && "${DRY_RUN}" -eq 0 ]]; then
    if zj_gui_main; then exit 0; else GUI=0; fi
  fi

  require_cmd lsblk dd sync sha256sum findmnt readlink df awk
  if [[ -z "${DEVICE}" ]]; then
    run_interactive_cli
  else
    [[ -n "${IMAGE}" ]] || die "未找到默认镜像，请用 --image 指定"
    verify_image || die "镜像校验未通过"
  fi

  check_device
  if [[ -z "${IMAGE}" || "${IMAGE_SHA}" == "" ]]; then
    verify_image || die "镜像校验未通过"
  fi
  if [[ "${IMAGE_SIZE}" -gt "${DEVICE_BYTES}" ]]; then
    die "镜像（${IMAGE_SIZE} bytes）大于目标设备（${DEVICE_BYTES} bytes），拒绝写入"
  fi
  check_image_not_on_target
  [[ -n "${EXPECTED_IMAGE_SHA}" ]] || EXPECTED_IMAGE_SHA="${IMAGE_SHA}"
  [[ -n "${EXPECTED_IMAGE_SIZE}" ]] || EXPECTED_IMAGE_SIZE="${IMAGE_SIZE}"
  write_image
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
