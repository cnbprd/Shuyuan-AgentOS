#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 枢元 OS 安装 U 盘制作脚本（营室安装盘写入器）
# 默认把预构建的 raw 镜像以 DD 模式写入整块 U 盘；只支持 GPT + UEFI 启动。
# 设计原则：默认只做 raw 镜像的 DD 写入，强制安全校验，支持干跑，
#           不写死盘符，不依赖 Python；手动分区/组装只是备选。
# D1085（CR-051，CR-050 同类）：确认/复验通过后不再按路径 dd if="${IMAGE}" 重开镜像——
#   改为钉死已校验的 fd（有 python3 用 IMG_FEED_PY，无 python3 降级 bash /proc/self/fd 复核），
#   dd 只从 stdin 读、只写 of="${DEVICE}"；镜像为符号链接时前置拒绝（与铸简台 D1081 同口径）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
DEFAULT_IMAGE="${ROOT_DIR}/release/installer/shuyuan-install-usb.img"
DEFAULT_ASSEMBLE_DIR="${ROOT_DIR}/release/installer/usb-root"
IMAGE="${DEFAULT_IMAGE}"
DEVICE=""
DRY_RUN=0
VERIFY=0
ASSUME_YES=0
ASSEMBLE_DIR=""
IMAGE_SIZE=0
IMAGE_SHA=""
DEVICE_BYTES=0
DEVICE_ID=""

usage() {
  cat <<'EOF'
用法:
  make-install-usb.sh --device /dev/sdX [--image path/to/shuyuan-install-usb.img]
  make-install-usb.sh --device /dev/sdX --assemble release/installer/usb-root
  make-install-usb.sh --dry-run --device /dev/sdX
参数:
  -d, --device DEV      目标整盘设备，如 /dev/sdb（不要写 /dev/sdb1）
  -i, --image FILE      raw 安装盘镜像，默认 release/installer/shuyuan-install-usb.img
  -a, --assemble DIR    从目录组装 raw 镜像后再写盘（当前为未启用骨架）
      --dry-run         只检查并打印，不写入
      --verify          写入后读回比对 SHA-256（慢，但对安装介质有用）
  -y, --yes             跳过交互确认（仍会做安全检查）
  -h, --help            显示帮助
约束:
  - 仅支持 Linux；WSL 无法直接访问物理 U 盘，请在 Linux Live 或原生 Linux 执行。
  - 镜像必须是 GPT 布局，p1 为 ESP(EF00)。
  - 写入会彻底清空目标 U 盘，请先备份；写入模式为 DD，不要用 ISO 模式。
EOF
}

die()  { echo "[FAIL] $*" >&2; exit 1; }
warn() { echo "[WARN] $*" >&2; }
info() { echo "[INFO] $*"; }

require_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "缺少命令: $c"
  done
}

# 镜像安全喂给 dd（D1085 / CR-051，与 Linux 铸简台 D1084 / CR-050 同款）。只用标准库、只含双引号（整体放在 bash 单引号串里，不做展开）。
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

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--device)   [[ $# -ge 2 ]] || die "$1 缺少参数"; DEVICE="$2"; shift 2 ;;
    -i|--image)    [[ $# -ge 2 ]] || die "$1 缺少参数"; IMAGE="$2"; shift 2 ;;
    -a|--assemble) [[ $# -ge 2 ]] || die "$1 缺少参数"; ASSEMBLE_DIR="$2"; shift 2 ;;
    --dry-run)     DRY_RUN=1; shift ;;
    --verify)      VERIFY=1; shift ;;
    -y|--yes)      ASSUME_YES=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

[[ -n "${DEVICE}" ]] || { usage; die "必须指定 --device"; }

# WSL 检测：WSL 默认看不到物理 U 盘块设备。
if grep -qi microsoft /proc/version 2>/dev/null || [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
  warn "检测到 WSL 环境。WSL 通常无法直接访问物理 U 盘；请改用 Linux Live USB 或原生 Linux。"
  if [[ "${DRY_RUN}" -ne 1 ]]; then
    die "拒绝在 WSL 中执行真实写入。"
  fi
fi

require_cmd lsblk sha256sum dd sync stat findmnt readlink

# 读取目标设备当前稳定身份快照。任一核心查询失败返回非零（fail-closed）。
device_identity() {
  local dev="${1:-${DEVICE}}" kname sysfs size tran model serial wwn devno
  [[ -n "${dev}" && -b "${dev}" ]] || return 1
  dev="$(readlink -f "${dev}" 2>/dev/null)" || return 1
  kname="$(basename "${dev}")"
  sysfs="$(readlink -f "/sys/class/block/${kname}" 2>/dev/null)" || return 1
  [[ -n "${sysfs}" && -d "${sysfs}" ]] || return 1
  tran="$(lsblk -ndo TRAN "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  model="$(lsblk -ndo MODEL "${dev}" 2>/dev/null | tr -s '[:space:]' ' ' | sed 's/^ //;s/ $//')" || return 1
  serial="$(lsblk -ndo SERIAL "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  wwn="$(lsblk -ndo WWN "${dev}" 2>/dev/null | tr -d '[:space:]' || true)"
  devno="$(lsblk -dno MAJ:MIN "${dev}" 2>/dev/null | tr -d '[:space:]')" || return 1
  [[ "${devno}" =~ ^[0-9]+:[0-9]+$ ]] || return 1
  if command -v blockdev >/dev/null 2>&1; then
    size="$(blockdev --getsize64 "${dev}" 2>/dev/null)" || return 1
  else
    size="$(lsblk -bndo SIZE "${dev}" 2>/dev/null | head -n1 | tr -d '[:space:]')" || return 1
  fi
  [[ "${size}" =~ ^[0-9]+$ ]] || return 1
  printf 'path=%s|kname=%s|sysfs=%s|devno=%s|size=%s|tran=%s|model=%s|serial=%s|wwn=%s' \
    "${dev}" "${kname}" "${sysfs}" "${devno}" "${size}" "${tran}" "${model}" "${serial}" "${wwn}"
}

verify_device_identity() {
  [[ -n "${DEVICE_ID}" ]] || die "缺少确认阶段的目标设备身份快照，拒绝写入"
  local current
  current="$(device_identity "${DEVICE}")" \
    || die "无法重新读取目标设备 ${DEVICE} 的身份信息（可能已拔出），拒绝写入"
  if [[ "${current}" != "${DEVICE_ID}" ]]; then
    die "目标设备 ${DEVICE} 在确认后发生变化（可能已拔出或被重新枚举为另一块盘），拒绝写入；请重新运行工具核对目标盘"
  fi
}

verify_confirmed_image() {
  [[ -n "${IMAGE_SHA}" ]] || die "缺少确认阶段的镜像 SHA-256 快照，拒绝写入"
  local now_size now_sha
  now_size="$(stat -c '%s' "${IMAGE}" 2>/dev/null)" || die "确认后无法读取镜像: ${IMAGE}"
  if [[ "${now_size}" != "${IMAGE_SIZE}" ]]; then
    die "镜像大小在确认后发生变化（确认 ${IMAGE_SIZE} bytes，当前 ${now_size} bytes），拒绝写入"
  fi
  now_sha="$(sha256sum "${IMAGE}" 2>/dev/null | awk '{print $1}')" || die "确认后镜像校验失败: ${IMAGE}"
  if [[ "${now_sha}" != "${IMAGE_SHA}" ]]; then
    die "镜像 SHA-256 在确认后发生变化（确认 ${IMAGE_SHA}，当前 ${now_sha}），拒绝写入"
  fi
  info "确认后镜像复核通过: SHA-256 ${now_sha}"
}

# 1. 设备安全检查
check_device() {
  [[ -b "${DEVICE}" ]] || die "${DEVICE} 不是块设备"
  DEVICE="$(readlink -f "${DEVICE}")"
  [[ -b "${DEVICE}" ]] || die "${DEVICE} 解析后不是块设备"

  local type
  type="$(lsblk -ndo TYPE "${DEVICE}")" || die "lsblk 无法读取设备类型: ${DEVICE}"
  [[ "${type}" == "disk" ]] || die "${DEVICE} 不是整盘设备（TYPE=${type:-unknown}），不要指定分区"

  # 已挂载的盘或分区一律拒绝。先完整捕获 lsblk 输出再匹配：
  # 旧写法 `lsblk | grep -q` 在输出较大时会让 grep 提前退出、lsblk 收到 SIGPIPE(141)，
  # 在 pipefail 下 if 条件变假，反而把“已挂载”当成“未挂载”放行。
  local mountpoints
  mountpoints="$(lsblk -nr -o MOUNTPOINT "${DEVICE}")" \
    || die "lsblk 无法读取挂载状态: ${DEVICE}"
  if grep -q '[^[:space:]]' <<<"${mountpoints}"; then
    die "${DEVICE} 或其分区已挂载，请先 umount"
  fi

  # 拒绝 swap / LVM / LUKS / RAID 成员盘；无法读取时 fail-closed。
  local fstypes
  fstypes="$(lsblk -nr -o FSTYPE "${DEVICE}")" \
    || die "lsblk 无法读取文件系统类型: ${DEVICE}"
  if grep -qE '^(swap|LVM2_member|crypto_LUKS|linux_raid_member)$' <<<"${fstypes}"; then
    die "${DEVICE} 或其分区是 swap/LVM/LUKS/RAID 成员，拒绝写入"
  fi

  # 排除系统根盘：从 / 的挂载源沿设备栈回溯到整盘，兼容分区、LVM、dm、
  # btrfs 子卷（findmnt 会给出 /dev/sda[/@]）等形态。读取失败一律拒绝写入。
  local root_src root_real root_chain line name kind cand root_backing
  root_src="$(findmnt -n -o SOURCE /)" || die "无法读取系统根挂载源，拒绝继续"
  root_src="${root_src%%$'\n'*}"
  [[ -n "${root_src}" ]] || die "无法确定系统根挂载源，拒绝继续"
  root_src="${root_src%%\[*}"
  root_real="$(readlink -f "${root_src}" 2>/dev/null || true)"
  if [[ -n "${root_real}" && -b "${root_real}" ]]; then
    root_chain="$(lsblk -s -nr -o NAME,TYPE -- "${root_real}")" \
      || die "lsblk 无法解析系统根设备链: ${root_real}"
    root_backing=""
    while IFS= read -r line; do
      [[ -n "${line}" ]] || continue
      read -r name kind <<<"${line}" || true
      if [[ "${kind}" == "disk" ]]; then
        case "${name}" in
          /dev/*) cand="${name}" ;;
          *) cand="/dev/${name}" ;;
        esac
        cand="$(readlink -f "${cand}" 2>/dev/null || echo "${cand}")"
        root_backing="${cand}"
        break
      fi
    done <<<"${root_chain}"
    if [[ -n "${root_backing}" && "${root_backing}" == "${DEVICE}" ]]; then
      die "拒绝写入系统根盘 ${DEVICE}"
    fi
    if [[ -z "${root_backing}" ]]; then
      warn "无法把系统根设备 ${root_real} 回溯到整盘（可能为 loop/虚拟设备），依赖挂载检查兜底"
    fi
  else
    warn "系统根挂载源 ${root_src} 不是块设备（可能是 overlay/NFS），依赖挂载检查兜底"
  fi

  # 传输类型提示（不强制，防止特殊测试环境误拦）。
  local tran
  tran="$(lsblk -ndo TRAN "${DEVICE}" 2>/dev/null || true)"
  if [[ -n "${tran}" && "${tran}" != "usb" ]]; then
    warn "设备传输类型为 ${tran}，不是 USB；请确认没有选错盘"
  fi

  # 排除明显过小的设备（安装盘至少 4GB；实际建议 8GB+）。
  local bytes
  if command -v blockdev >/dev/null 2>&1; then
    bytes="$(blockdev --getsize64 "${DEVICE}" 2>/dev/null || echo 0)"
  else
    bytes="$(lsblk -bndo SIZE "${DEVICE}" 2>/dev/null | head -n1 || echo 0)"
  fi
  [[ "${bytes}" =~ ^[0-9]+$ ]] || bytes=0
  if [[ "${bytes}" -lt $((4 * 1024 * 1024 * 1024)) ]]; then
    die "${DEVICE} 容量小于 4GB（${bytes} bytes），不适合作为安装盘"
  fi
  DEVICE_BYTES="${bytes}"
  DEVICE_ID="$(device_identity "${DEVICE}")" \
    || die "无法读取 ${DEVICE} 的稳定身份信息（型号/序列号/主次设备号/容量或 sysfs 路径），拒绝写入"
  if [[ "${DEVICE_ID}" != *"|size=${DEVICE_BYTES}|"* ]]; then
    die "${DEVICE} 的容量在设备检查期间发生变化，拒绝写入"
  fi
}

# 2. 镜像检查
check_image() {
  # D1085（CR-051）：镜像本身是符号链接（含悬空）时直接拒绝，与铸简台（D1081）同口径——
  # 不能通过链接把校验/写入目标调到别处。只判最终组件；父目录里的符号链接随后由 readlink -f 规范化。
  if [[ -L "${IMAGE}" ]]; then
    die "镜像文件不能是符号链接: ${IMAGE}"
  fi
  IMAGE="$(readlink -f -- "${IMAGE}" 2>/dev/null || printf '%s' "${IMAGE}")"
  [[ -f "${IMAGE}" ]] || die "镜像不存在: ${IMAGE}"
  IMAGE_SIZE="$(stat -c '%s' "${IMAGE}")"
  [[ "${IMAGE_SIZE}" -gt 0 ]] || die "镜像为空: ${IMAGE}"

  # 拒绝把 Git LFS 指针当镜像写入。
  if [[ "${IMAGE_SIZE}" -lt 4096 ]] && grep -q "git-lfs" "${IMAGE}" 2>/dev/null; then
    die "镜像疑似 Git LFS 指针，不是真实 raw 镜像"
  fi

  # 始终计算并保存镜像 SHA-256，作为确认阶段快照；存在旁路 .sha256 时同时比对。
  local got
  got="$(sha256sum "${IMAGE}" 2>/dev/null | awk '{print $1}')" || die "无法计算镜像 SHA-256: ${IMAGE}"
  [[ "${got}" =~ ^[0-9a-f]{64}$ ]] || die "镜像 SHA-256 计算失败: ${IMAGE}"
  IMAGE_SHA="${got}"
  if [[ -f "${IMAGE}.sha256" ]]; then
    local want
    want="$(awk 'NR==1{print $1}' "${IMAGE}.sha256")"
    want="${want,,}"
    [[ "${want}" =~ ^[0-9a-f]{64}$ ]] || die "校验文件格式无效: ${IMAGE}.sha256"
    [[ "${want}" == "${got}" ]] || die "镜像与 ${IMAGE}.sha256 不一致"
    info "镜像 SHA-256 校验通过: ${got}"
  else
    warn "未找到 ${IMAGE}.sha256，跳过旁路校验（已记录实际 SHA-256 供确认后复核）"
  fi

  # GPT 与 p1 类型码校验。
  if command -v sgdisk >/dev/null 2>&1; then
    sgdisk -v "${IMAGE}" >/dev/null 2>&1 || die "镜像不是有效 GPT 布局: ${IMAGE}"
    sgdisk -i 1 "${IMAGE}" 2>/dev/null | grep -qi 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' \
      || die "镜像 p1 不是 EFI System (EF00): ${IMAGE}"
    info "镜像 GPT 与 p1=EF00 校验通过"
  else
    warn "未找到 sgdisk，改用原始字节校验 GPT 签名"
    [[ "$(dd if="${IMAGE}" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')" == "55aa" ]] \
      || die "镜像缺少 MBR 55AA 签名"
    [[ "$(dd if="${IMAGE}" bs=1 skip=512 count=8 status=none)" == "EFI PART" ]] \
      || die "镜像缺少 GPT 'EFI PART' 签名"
    warn "无 sgdisk：已校验 GPT 签名，但未校验 p1 类型码 EF00"
  fi
}

# 3. 组装模式（备选）：默认不启用，避免误删预构建 raw 镜像。
assemble_image() {
  [[ -d "${ASSEMBLE_DIR}" ]] || die "组装目录不存在: ${ASSEMBLE_DIR}"
  die "--assemble 当前为未启用骨架（不替代预构建镜像）；请先运行 scripts/installer/build-install-usb-image.sh，再用 --image 指定 raw 镜像"
}

# D1085（CR-051，CR-050 同类）：确认/复验通过后不再按路径重开 ${IMAGE} 给 dd —— 校验的是哪一份 inode，写进 U 盘的就必须是同一份。
# 同 uid 进程在 verify_confirmed_image 之后把 ${IMAGE} 换成符号链接（如指向 root-only 文件）或另一份同大小镜像时：
# 旧版 root 的 dd 跟着路径读走替换对象（root 文件内容被写进攻击者可读的 U 盘 / 确认过的镜像被偷换 / 换 FIFO 阻塞）。
# 两种打开方式都只认「已校验的规范化路径 + 普通文件 + IMAGE_SIZE + 同一对象重算 SHA-256 == IMAGE_SHA」：
#   - 有 python3：IMG_FEED_PY 一次 O_NOFOLLOW|O_NONBLOCK 打开并复核，再 dup2 到 stdin 让 dd 从同一 fd 读（符号链接 ELOOP、FIFO 不阻塞）；
#   - 没有 python3（降级环境，本脚本不依赖 Python）：bash `exec {fd}<` + /proc/self/fd/<fd> 复核（readlink / 类型 / 大小 / sha256sum），dd if=/proc/self/fd/<fd>；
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
  exec {fd}<"${IMAGE}" || die "无法打开安装镜像: ${IMAGE}"
  if ! pin_image_fd_and_check "${fd}"; then
    # 注意：这里只能写裸 `exec {fd}<&-`。写成 `exec {fd}<&- 2>/dev/null || true` 会把「无命令的 exec」的
    # 重定向永久作用到 shell 自身：stderr 从此指向 /dev/null，后面的 [WARN]/[FAIL]（含 die）全部被吞掉（D1085 实测踩过）。
    exec {fd}<&-
    die "写入前镜像复核未通过，已拒绝写入"
  fi
  dd if="/proc/self/fd/${fd}" of="${DEVICE}" bs=4M conv=fsync status=progress
  rc=$?
  exec {fd}<&-
  return "${rc}"
}

# 4. 写入
write_image() {
  verify_device_identity
  info "目标设备: ${DEVICE}"
  lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,MOUNTPOINT "${DEVICE}" || true
  info "镜像: ${IMAGE}（${IMAGE_SIZE} bytes，SHA-256 ${IMAGE_SHA}）"

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    info "[dry-run] 检查通过，跳过确认与写入"
    return 0
  fi

  if [[ "${ASSUME_YES}" -ne 1 ]]; then
    echo
    echo "即将彻底清空 ${DEVICE}，输入 INSTALL 确认："
    local confirm=""
    read -r confirm || true
    [[ "${confirm}" == "INSTALL" ]] || die "用户取消"
  fi

  # 用户确认后、dd 打开块设备/镜像前重新核对：防确认窗口内拔插换盘或换源镜像。
  verify_device_identity
  verify_confirmed_image

  info "开始写入（DD 模式，bs=4M，conv=fsync）..."
  # D1085（CR-051）：dd 不再按路径重开 ${IMAGE}；先钉死已校验的 fd 并复核（详见 write_verified_image）。
  write_verified_image || die "dd 写入失败"
  sync
  command -v blockdev >/dev/null 2>&1 && blockdev --flushbufs "${DEVICE}" 2>/dev/null || true

  info "重读分区表"
  command -v partprobe >/dev/null 2>&1 && partprobe "${DEVICE}" 2>/dev/null || true
  command -v blockdev >/dev/null 2>&1 && blockdev --rereadpt "${DEVICE}" 2>/dev/null || true
  sleep 1

  info "分区表结果:"
  lsblk -f "${DEVICE}" || true
  if command -v sgdisk >/dev/null 2>&1; then
    sgdisk -p "${DEVICE}" | sed -n '1,40p' || true
    sgdisk -i 1 "${DEVICE}" 2>/dev/null | grep -qi 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' \
      || die "写入后 p1 不是 EF00（EFI System），停止并检查镜像/设备"
    info "写入后 p1 类型码校验通过: EF00 (EFI System)"
  else
    warn "未找到 sgdisk，跳过写入后 p1=EF00 的精确校验"
  fi
  if command -v partx >/dev/null 2>&1; then
    partx -s "${DEVICE}" | head -n 20 || true
  fi

  local dev_bytes=0
  if command -v blockdev >/dev/null 2>&1; then
    dev_bytes="$(blockdev --getsize64 "${DEVICE}" 2>/dev/null || echo 0)"
  else
    dev_bytes="$(lsblk -bndo SIZE "${DEVICE}" 2>/dev/null | head -n1 || echo 0)"
  fi
  if [[ "${dev_bytes}" =~ ^[0-9]+$ ]] && [[ "${dev_bytes}" -gt "${IMAGE_SIZE}" ]]; then
    warn "U 盘容量（${dev_bytes} B）大于镜像（${IMAGE_SIZE} B）：GPT 备份头位于镜像末尾而非设备末尾，多数固件按主 GPT 正常启动；如工具报警可用 sgdisk -e 手工修复（可选，会改变设备字节）"
  fi
}

# 5. 可选的读回校验（只校验镜像长度范围）
verify_image() {
  [[ "${VERIFY}" -eq 1 ]] || return 0
  [[ "${DRY_RUN}" -eq 0 ]] || return 0
  info "读回校验（只校验镜像长度范围，比对确认阶段快照）..."
  local src dst
  src="${IMAGE_SHA}"
  [[ "${src}" =~ ^[0-9a-f]{64}$ ]] || die "读回校验缺少确认阶段镜像 SHA-256 快照"
  if ! dst="$(dd if="${DEVICE}" bs=4M iflag=count_bytes count="${IMAGE_SIZE}" status=none | sha256sum | awk '{print $1}')"; then
    die "读回校验读取设备失败: ${DEVICE}"
  fi
  [[ "${dst}" =~ ^[0-9a-f]{64}$ ]] || die "读回校验结果无效: dst=${dst}"
  [[ "${src}" == "${dst}" ]] || die "读回校验不一致: src=${src} dst=${dst}"
  info "读回校验通过"
}

main() {
  check_device
  if [[ -n "${ASSEMBLE_DIR}" ]]; then
    assemble_image
  fi
  check_image
  if [[ "${DEVICE_BYTES}" -gt 0 && "${IMAGE_SIZE}" -gt "${DEVICE_BYTES}" ]]; then
    die "镜像（${IMAGE_SIZE} bytes）大于目标设备（${DEVICE_BYTES} bytes），拒绝写入"
  fi
  write_image
  verify_image
  info "完成。请在 3A6000 上：关闭 Secure Boot / CSM → 选择 UEFI U 盘启动 → 进入营室安装器。"
}

main "$@"