#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 枢元 OS 安装 U 盘制作工具 — Linux 版（v2.1.2）
# 默认把 shuyuan-install-usb.img 以 raw DD 模式写入整块 USB U 盘。
# 功能：自动发现 USB 整盘并排除系统盘、镜像 SHA-256 + GPT CRC32 + p1 EF00 校验、
#       启动警告、INSTALL 二次确认、写入进度、默认写后读回 SHA-256 校验、
#       可选 zenity 图形界面（--gui）。
set -euo pipefail

VERSION="2.1.2"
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
GUI_ACTIVE=0
GUI_ZENITY=""

IMAGE_SIZE=0
IMAGE_SHA=""
DEVICE_BYTES=0
# 确认阶段快照：目标设备身份（device_identity）与镜像 SHA-256/大小。
# CLI 在确认前采样、写盘前逐项复核；GUI 父进程把快照经 --expect-* 传给 pkexec 子进程。
DEVICE_ID=""
EXPECTED_DEVICE_ID=""
EXPECTED_IMAGE_SHA=""
EXPECTED_IMAGE_SIZE=""

usage() {
  cat <<'EOF'
枢元 OS 安装 U 盘制作工具 — Linux 版

用法:
  shuyuan-usb-maker.sh --list
  shuyuan-usb-maker.sh --check-image [--image path/to/shuyuan-install-usb.img]
  sudo shuyuan-usb-maker.sh --device /dev/sdX [--image image] [--verify]
  shuyuan-usb-maker.sh --gui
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
      --gui             启动 zenity 图形界面（没有 zenity 时回退到终端交互）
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
  if [[ -n "${LOG_FILE}" ]]; then
    mkdir -p "$(dirname "${LOG_FILE}")" 2>/dev/null || true
    touch "${LOG_FILE}" 2>/dev/null || true
    chmod 600 "${LOG_FILE}" 2>/dev/null || true
  fi
}

log() {
  local ts msg line
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  msg="$*"
  line="[${ts}] ${msg}"
  printf '%s\n' "${line}" >&2
  if [[ -n "${LOG_FILE}" ]]; then
    printf '%s\n' "${line}" >> "${LOG_FILE}" 2>/dev/null || true
  fi
}
info() { log "INFO $*"; }
warn() { log "WARN $*"; }
die()  {
  log "FAIL $*"
  if [[ "${GUI_ACTIVE}" -eq 1 && -n "${GUI_ZENITY}" && -x "${GUI_ZENITY}" ]]; then
    "${GUI_ZENITY}" --error --title='枢元 OS 安装 U 盘制作工具' --width=560 --text="操作已中止：$*" >/dev/null 2>&1 || true
  fi
  exit 1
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
  IMAGE="$(readlink -f -- "${IMAGE}" 2>/dev/null || printf '%s' "${IMAGE}")"
  [[ -f "${IMAGE}" ]] || { warn "镜像不存在: ${IMAGE}"; return 1; }

  local verify_py json
  if verify_py="$(find_verify_py)"; then
    if command -v python3 >/dev/null 2>&1; then
      if ! json="$(python3 "${verify_py}" "${IMAGE}" --json 2>&1)"; then
        warn "镜像校验失败: ${json}"
        return 1
      fi
      IMAGE_SHA="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["sha256"])' <<<"${json}")"
      IMAGE_SIZE="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["size"])' <<<"${json}")"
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
  dd if="${IMAGE}" of="${DEVICE}" bs=4M conv=fsync status=progress || die "dd 写入失败"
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

# ---------------- GUI (zenity) ----------------
gui_dialog() {
  local kind="$1"; shift
  "${ZENITY}" "${kind}" --title='枢元 OS 安装 U 盘制作工具' --width=560 "$@"
}

gui_main() {
  ZENITY="$(command -v zenity || true)"
  if [[ -z "${ZENITY}" || ( -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ) ]]; then
    warn "未找到 zenity 或无图形显示，回退到终端交互模式"
    GUI=0
    return 1
  fi

  if ! gui_dialog --question --icon=warning --height=420 \
      --text='即将使用 DD 模式写入安装镜像。\n\n写入会彻底清空整块 U 盘的所有分区与数据，且不可恢复。\n请先备份 U 盘中的重要文件。\n\n上机启动前请确认（龙芯 3A6000 主板固件）：\n• 关闭 Secure Boot（安全启动）——当前安装镜像未签名\n• 关闭 CSM（兼容模式），启动模式设为 UEFI only\n• 启动菜单选择带 UEFI: 前缀的 U 盘' \
      --ok-label='我已了解，继续使用' --cancel-label='退出工具' --default-cancel; then
    log "用户在启动警告弹窗选择退出"
    exit 0
  fi
  log "用户已确认启动警告"
  GUI_ACTIVE=1
  GUI_ZENITY="${ZENITY}"

  local start_dir candidate
  candidate="${IMAGE:-}"
  if [[ -z "${candidate}" ]]; then
    candidate="$(find_default_image || true)"
  fi
  if [[ -n "${candidate}" ]]; then
    start_dir="$(dirname "$(readlink -f -- "${candidate}" 2>/dev/null || echo "${candidate}")")"
  else
    start_dir="${PWD}"
  fi
  IMAGE="$("${ZENITY}" --file-selection --title='选择枢元 OS 安装镜像（shuyuan-install-usb.img）' \
      --filename="${start_dir}/" \
      --file-filter='枢元安装镜像 (*.img) | *.img' \
      --file-filter='所有文件 | *')" || { log "用户在镜像选择取消"; exit 0; }
  log "用户选择镜像: ${IMAGE}"
  if ! verify_image; then
    gui_dialog --error --text="镜像校验失败：\n${IMAGE}\n请查看日志或确认镜像完整。" || true
    exit 1
  fi

  local rows=() path model size serial tran idx choice count
  while IFS=$'\t' read -r path model size serial tran; do
    [[ -n "${path}" ]] && rows+=("${path}"$'\t'"${model}"$'\t'"${size}"$'\t'"${serial}")
  done < <(enum_usb_disks)
  count="${#rows[@]}"
  if [[ "${count}" -eq 0 ]]; then
    gui_dialog --error --text='未发现 USB 整盘设备。\n请插入 U 盘（≥4 GiB）后重试。' || true
    exit 1
  fi
  local list_args=()
  list_args+=(--radiolist --print-column=2 --hide-column=2 --height=320)
  list_args+=(--column='选择' --column='设备' --column='型号' --column='容量' --column='序列号')
  idx=1
  local first=TRUE
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r path model size serial <<<"${row}"
    list_args+=("${first}" "${path}" "${model}" "$(human_size "${size}")" "${serial}")
    first=""
    idx=$((idx + 1))
  done
  DEVICE="$("${ZENITY}" --title='选择目标 U 盘（整盘）' --width=660 --text='写入前请核对型号、容量与序列号，不要选择本机硬盘：' "${list_args[@]}")" \
    || { log "用户取消选择设备"; exit 0; }
  log "用户选择设备: ${DEVICE}"
  [[ -n "${DEVICE}" ]] || { log "未选择设备"; exit 0; }

  check_device
  if ! verify_image; then
    gui_dialog --error --text="镜像校验失败：\n${IMAGE}" || true
    exit 1
  fi
  if [[ "${IMAGE_SIZE}" -gt "${DEVICE_BYTES}" ]]; then
    gui_dialog --error --text='镜像大于目标 U 盘，无法写入。' || true
    exit 1
  fi
  check_image_not_on_target || { gui_dialog --error --text='镜像文件就在目标 U 盘上，请先复制到本机硬盘。' || true; exit 1; }
  verify_device_identity
  # 把确认弹窗对应的设备身份与镜像 SHA-256/大小固定下来，经 --expect-* 交给提权子进程复核。
  EXPECTED_DEVICE_ID="${DEVICE_ID}"
  EXPECTED_IMAGE_SHA="${IMAGE_SHA}"
  EXPECTED_IMAGE_SIZE="${IMAGE_SIZE}"

  local summary
  summary="$(print_device_summary)"
  if ! gui_dialog --question --icon=warning \
      --text="写入前再次提醒：\n\n${summary}\n\n选“继续写入”后将彻底清空该 U 盘，且不可恢复。" \
      --ok-label='继续写入（清空该 U 盘）' --cancel-label='取消' --default-cancel; then
    log "用户在写入前提醒弹窗选择取消"
    exit 0
  fi
  local token=""
  token="$("${ZENITY}" --entry --title='输入 INSTALL 解锁写入' \
      --text="请输入大写 INSTALL 后点击确定：" --entry-text='' --entry-label='确认词')" \
    || { log "用户取消 INSTALL 确认"; exit 0; }
  if [[ "${token}" != "INSTALL" ]]; then
    gui_dialog --error --text='确认词不是 INSTALL，已取消写入。' || true
    log "用户输入了错误的确认词"
    exit 1
  fi

  local logf pid rc fifo fifo_dir zpid verify_flag progress_text done_note
  logf="${LOG_FILE}"
  mkdir -p "$(dirname "${logf}")" 2>/dev/null || logf="/tmp/shuyuan-usb-maker-gui-$$.log"
  rm -f "${logf}" 2>/dev/null || true
  touch "${logf}" 2>/dev/null || logf="/tmp/shuyuan-usb-maker-gui-$$.log"
  touch "${logf}"
  chmod 600 "${logf}" 2>/dev/null || true

  warn "开始 GUI 写入：设备 ${DEVICE}，镜像 ${IMAGE}"
  verify_flag="--verify"
  [[ "${VERIFY}" -eq 1 ]] || verify_flag="--no-verify"
  if [[ "${EUID}" -ne 0 ]]; then
    local pkexec_bin
    pkexec_bin="$(command -v pkexec || true)"
    if [[ -z "${pkexec_bin}" ]]; then
      gui_dialog --error --text='未找到 pkexec，无法图形化提权。\n请在终端运行：\nsudo bash '"$0"' --device '"${DEVICE}"' --image '"${IMAGE}" || true
      exit 1
    fi
    gui_dialog --info --text='接下来系统可能弹出管理员授权窗口，请选择“是/认证”。' || true
    "${pkexec_bin}" "${SELF}" --device "${DEVICE}" --image "${IMAGE}" "${verify_flag}" --yes --log "${logf}" \
      --expect-device-id "${EXPECTED_DEVICE_ID}" --expect-sha "${EXPECTED_IMAGE_SHA}" --expect-size "${EXPECTED_IMAGE_SIZE}" >/dev/null 2>&1 &
    pid=$!
  else
    "${SELF}" --device "${DEVICE}" --image "${IMAGE}" "${verify_flag}" --yes --log "${logf}" \
      --expect-device-id "${EXPECTED_DEVICE_ID}" --expect-sha "${EXPECTED_IMAGE_SHA}" --expect-size "${EXPECTED_IMAGE_SIZE}" >/dev/null 2>&1 &
    pid=$!
  fi

  # 用私有临时目录承载进度 FIFO，避免 mktemp -u 在 /tmp 上被抢占/符号链接替换。
  fifo_dir="$(mktemp -d /tmp/shuyuan-usb-progress.XXXXXX)"
  fifo="${fifo_dir}/progress"
  mkfifo "${fifo}"
  progress_text='正在写入并读回校验，请勿拔出 U 盘……'
  [[ "${VERIFY}" -eq 1 ]] || progress_text='正在写入镜像（已按 --no-verify 关闭读回校验），请勿拔出 U 盘……'
  "${ZENITY}" --progress --pulsate --auto-close --no-cancel --title='正在制作安装 U 盘' \
    --text="${progress_text}" < "${fifo}" &
  zpid=$!
  exec 9>"${fifo}"
  set +e
  wait "${pid}"
  rc=$?
  set -e
  exec 9>&-
  wait "${zpid}" 2>/dev/null || true
  rm -rf "${fifo_dir}"

  if [[ "${rc}" -eq 0 ]]; then
    done_note=""
    [[ "${VERIFY}" -eq 1 ]] || done_note=$'\n注意：本次已按 --no-verify 关闭写后读回校验。'
    gui_dialog --info --text="制作完成 ✓\n\n${DEVICE}\n镜像：${IMAGE}${done_note}\n\n可安全弹出 U 盘：3A6000 开机选带 UEFI: 前缀的 U 盘。" || true
    log "GUI 写入完成"
  else
    local tail_txt=""
    tail_txt="$(tail -n 20 "${logf}" 2>/dev/null || true)"
    gui_dialog --error --text="写入失败（退出码 ${rc}）。\n\n${tail_txt}\n\n完整日志：${logf}" || true
    log "GUI 写入失败 rc=${rc}"
    exit 1
  fi
  exit 0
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
    if gui_main; then exit 0; else GUI=0; fi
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

main "$@"