#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# flash_shuyuan.sh — .syos 包的一键安装入口（默认只做只读计划，不写盘）。
# 包内会被打包为 install.sh，需在 Ubuntu Live USB / Linux 救援环境以 root 运行。
#
# 用法：
#   sudo ./install.sh --device /dev/nvme0n1                  # 只读计划（dry-run）
#   sudo ./install.sh --device /dev/nvme0n1 --apply --erase-disk
#
# 安全门禁（对齐 31 号文档 §4.1）：
#   - 没有默认盘，必须显式 --device；只接受整盘块设备
#   - 默认 dry-run；只有同时给 --apply 与 --erase-disk 才写盘
#   - 盘已挂载 / 含 swap / 含 holder / lvm-crypt-raid 成员时拒绝
#   - 写前要求输入磁盘序列号后四位确认
#   - 写后读回校验 system/vendor/eng_system 原始分区与 ESP 引导文件
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVICE=""
APPLY=0
ERASE_DISK=0
SKIP_VERIFY=0
PLAN_FILE="$(mktemp /tmp/shuyuan-install-plan.XXXXXX)"
MNT_DIR=""

cleanup() {
    rm -f "$PLAN_FILE"
    if [[ -n "$MNT_DIR" && -d "$MNT_DIR" ]]; then
        umount -q "$MNT_DIR" 2>/dev/null || true
        rmdir "$MNT_DIR" 2>/dev/null || true
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
权益说明：本脚本会调用 flash.sh 对目标整盘重新分区并写入镜像，目标盘数据会全部丢失。
用法：
  sudo ./install.sh --device /dev/nvme0n1                 只读计划（默认 dry-run）
  sudo ./install.sh --device /dev/nvme0n1 --apply --erase-disk   真正写盘
选项：
  -d, --device DEVICE   目标整盘块设备（必填，如 /dev/nvme0n1；不接受分区）
      --apply           真正执行写盘（必须与 --erase-disk 同时出现）
      --erase-disk      确认清空目标盘（必须与 --apply 同时出现）
      --skip-verify     跳过包内 SHA256SUMS 校验（不建议）
  -h, --help            显示帮助
EOF
}

error() { echo "[FAIL] $*" >&2; exit 1; }

backing_disk_of() {
    local src="$1" real="" chain="" line name kind cand=""
    [[ -n "$src" ]] || return 1
    src="${src%%\[*}"
    real="$(readlink -f "$src" 2>/dev/null)" || return 1
    [[ -b "$real" ]] || return 1
    chain="$(lsblk -s -nr -o NAME,TYPE -- "$real" 2>/dev/null)" || return 1
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        read -r name kind <<<"$line" || true
        if [[ "$kind" == "disk" ]]; then
            case "$name" in
                /dev/*) cand="$name" ;;
                *) cand="/dev/$name" ;;
            esac
            cand="$(readlink -f "$cand" 2>/dev/null || printf '%s' "$cand")"
            printf '%s\n' "$cand"
            return 0
        fi
    done <<<"$chain"
    return 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--device) DEVICE="${2:-}"; shift 2 ;;
        --apply) APPLY=1; shift ;;
        --erase-disk) ERASE_DISK=1; shift ;;
        --skip-verify) SKIP_VERIFY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知参数: $1（--help 查看用法）" ;;
    esac
done

if [[ -z "$DEVICE" ]]; then
    usage
    echo
    echo "当前可见整盘（只列出，不自动选择）："
    lsblk -dno NAME,MODEL,SERIAL,SIZE,TYPE 2>/dev/null | awk '$NF=="disk"{printf "  /dev/%s  %s  %s  %s\n",$1,$2,$3,$4}' || true
    exit 2
fi
if [[ "$APPLY" -ne "$ERASE_DISK" ]]; then
    error "--apply 与 --erase-disk 必须同时给出，缺一不写盘"
fi
[[ -f "$BASE_DIR/manifest.json" ]] || error "未找到 $BASE_DIR/manifest.json；请在解包后的 syos 目录内运行 install.sh"
[[ -x "$BASE_DIR/flash_tool/flash.sh" || -f "$BASE_DIR/flash_tool/flash.sh" ]] || error "缺少 flash_tool/flash.sh"
command -v python3 >/dev/null 2>&1 || error "缺少 python3"
command -v lsblk >/dev/null 2>&1 || error "缺少 lsblk"
command -v findmnt >/dev/null 2>&1 || error "缺少 findmnt"

# 只接受整盘块设备；先按名字拒绝分区，再检查块设备存在
if [[ ! "$DEVICE" =~ ^/dev/(nvme[0-9]+n[0-9]+|sd[a-z]+|vd[a-z]+|hd[a-z]+|xvd[a-z]+)$ ]]; then
    error "只接受整盘块设备（如 /dev/nvme0n1、/dev/sdX），不接受分区或其他路径: $DEVICE"
fi
DEV="$(readlink -f "$DEVICE" 2>/dev/null)" || error "无法解析设备路径: $DEVICE"
if [[ ! "$DEV" =~ ^/dev/(nvme[0-9]+n[0-9]+|sd[a-z]+|vd[a-z]+|hd[a-z]+|xvd[a-z]+)$ ]]; then
    error "解析后的设备不是支持的整盘块设备: $DEV"
fi
[[ -b "$DEV" ]] || error "设备不存在或不是块设备: $DEV"

first_line() {
    printf '%s\n' "${1%%$'\n'*}"
}

# 磁盘元数据查询失败一律中止，不能拿空串/0 继续做安全判断。
MODEL_RAW="$(lsblk -dno MODEL "$DEV" 2>/dev/null)" || error "无法读取目标盘型号: $DEV"
SERIAL_RAW="$(lsblk -dno SERIAL "$DEV" 2>/dev/null)" || error "无法读取目标盘序列号: $DEV"
SIZE_RAW="$(lsblk -dno SIZE "$DEV" 2>/dev/null)" || error "无法读取目标盘容量描述: $DEV"
SIZE_BYTES_RAW="$(lsblk -dbno SIZE "$DEV" 2>/dev/null)" || error "无法读取目标盘字节容量: $DEV"
MODEL="$(first_line "$MODEL_RAW" | xargs || true)"
SERIAL="$(first_line "$SERIAL_RAW" | tr -d '[:space:]')"
SIZE="$(first_line "$SIZE_RAW" | xargs || true)"
SIZE_BYTES="$(first_line "$SIZE_BYTES_RAW" | tr -d '[:space:]')"
[[ "$SIZE_BYTES" =~ ^[0-9]+$ ]] || error "目标盘字节容量无效: ${SIZE_BYTES:-unknown}"
echo "== 目标盘 =="
echo "device: $DEV"
echo "model:  ${MODEL:-unknown}"
echo "serial: ${SERIAL:-unknown}"
echo "size:   ${SIZE:-unknown} (${SIZE_BYTES} B)"

# 容量门槛（manifest.requires.min_disk_gb，按 GiB 计）
MIN_GB="$(python3 - "$BASE_DIR/manifest.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
print(int(m.get("requires", {}).get("min_disk_gb", 0)))
PY
)"
if [[ "$MIN_GB" -gt 0 ]]; then
    MIN_BYTES=$((MIN_GB * 1024 * 1024 * 1024))
    [[ "$SIZE_BYTES" -ge "$MIN_BYTES" ]] || error "目标盘容量不足：需要至少 ${MIN_GB} GiB（实际 ${SIZE_BYTES} B）"
fi

# 拒绝已挂载、swap、holder、lvm/crypt/raid 成员。所有 lsblk 查询失败都 fail-closed。
MOUNTS="$(lsblk -nr -o MOUNTPOINT "$DEV" 2>/dev/null)" || error "lsblk 无法读取挂载状态: $DEV"
if grep -q '[^[:space:]]' <<<"$MOUNTS"; then
    error "目标盘或其分区已挂载：$MOUNTS"
fi
FSTYPES="$(lsblk -nr -o FSTYPE "$DEV" 2>/dev/null)" || error "lsblk 无法读取文件系统类型: $DEV"
if grep -qE '^(swap|LVM2_member|crypto_LUKS|linux_raid_member|zfs_member|bcache)$' <<<"$FSTYPES"; then
    error "目标盘或其分区包含 swap/LVM/LUKS/RAID/ZFS/BCache 成员"
fi
DEVTYPES="$(lsblk -nr -o TYPE "$DEV" 2>/dev/null)" || error "lsblk 无法读取设备类型列表: $DEV"
if grep -Eq '^(lvm|crypt|raid[0-9]*)$' <<<"$DEVTYPES"; then
    error "目标盘含 LVM/crypt/RAID 上层设备"
fi
if [[ -r /proc/swaps ]] && grep -qE "^${DEV}([0-9]+)?[[:space:]]" /proc/swaps 2>/dev/null; then
    error "目标盘正被用作 swap，拒绝写入"
fi
BLOCKS="$(lsblk -nr -o NAME "$DEV" 2>/dev/null)" || error "lsblk 无法枚举目标盘子设备: $DEV"
while IFS= read -r blk; do
    [[ -n "$blk" ]] || continue
    blk="${blk##*/}"
    holder_dir="/sys/class/block/${blk}/holders"
    [[ -d "$holder_dir" ]] || error "无法确认 ${blk} 是否被占用（缺少 ${holder_dir}），拒绝写入"
    holders_out="$(ls -A "$holder_dir" 2>&1)" || error "无法读取 ${blk} 的 holder 列表: $holders_out"
    if [[ -n "$holders_out" ]]; then
        error "目标盘或其分区存在 holder: $blk ($(printf '%s' "$holders_out" | tr '\n' ' '))"
    fi
done <<<"$BLOCKS"

# 排除系统盘/根盘所在整盘（含 /boot/efi 等常见系统挂载点）。查询/回溯失败一律拒绝。
for mp in / /boot /boot/efi /home /usr /var; do
    [[ -e "$mp" ]] || continue
    src="$(findmnt -n -o SOURCE --target "$mp" 2>/dev/null)" || error "无法读取系统挂载点 $mp 的源设备，拒绝写入"
    src="$(first_line "$src")"
    [[ -n "$src" ]] || error "无法确定系统挂载点 $mp 的源设备，拒绝写入"
    src="${src%%\[*}"
    if [[ -b "$src" ]]; then
        sys_disk="$(backing_disk_of "$src")" || error "无法解析系统挂载点 $mp 的源设备链: $src，拒绝写入"
        if [[ "$sys_disk" == "$DEV" ]]; then
            error "拒绝写入系统盘：$mp 挂载在 $src（底层整盘 $sys_disk）"
        fi
    fi
done

# 包内校验
if [[ "$SKIP_VERIFY" -eq 0 ]]; then
    [[ -f "$BASE_DIR/SHA256SUMS" ]] || error "缺少 $BASE_DIR/SHA256SUMS"
    echo "[INFO] 校验包内清单路径与覆盖范围..."
    if ! python3 - "$BASE_DIR" <<'PY'
import os, re, stat, sys
from pathlib import Path

root = Path(sys.argv[1])
errors = []


def safe_rel(rel):
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel or rel.startswith("/"):
        return False
    parts = rel.split("/")
    return all(p not in ("", ".", "..") for p in parts)


sums = {}
try:
    text = (root / "SHA256SUMS").read_text(encoding="utf-8")
except (OSError, UnicodeError) as exc:
    errors.append("无法读取 SHA256SUMS: %s" % exc)
    text = ""
for lineno, line in enumerate(text.splitlines(), 1):
    if not line.strip():
        continue
    m = re.match(r"^([0-9a-fA-F]{64}) [ *](.*)$", line)
    if not m:
        errors.append("SHA256SUMS 第 %d 行格式非法" % lineno)
        continue
    rel = m.group(2)
    if not safe_rel(rel):
        errors.append("SHA256SUMS 第 %d 行路径越界或非法: %r" % (lineno, rel))
        continue
    if rel in sums:
        errors.append("SHA256SUMS 重复条目: %s" % rel)
        continue
    sums[rel] = m.group(1).lower()

actual = set()
for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
    for name in list(dirnames) + list(filenames):
        p = Path(dirpath) / name
        try:
            st = p.lstat()
        except OSError as exc:
            errors.append("无法读取包内文件 %s: %s" % (p, exc))
            continue
        rel = p.relative_to(root).as_posix()
        if stat.S_ISLNK(st.st_mode) or not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):
            errors.append("包内存在非普通文件/目录: %s" % rel)
        elif stat.S_ISREG(st.st_mode) and rel != "SHA256SUMS":
            actual.add(rel)

missing = sorted(actual - set(sums))
extra = sorted(set(sums) - actual)
if missing:
    errors.append("SHA256SUMS 未覆盖文件: " + ", ".join(missing[:10]))
if extra:
    errors.append("SHA256SUMS 列出但包内不存在: " + ", ".join(extra[:10]))
if errors:
    print("[FAIL] 包内 SHA256SUMS 清单校验失败:")
    for e in errors:
        print("  -", e)
    sys.exit(1)
PY
    then
        error "包内校验清单不安全或不完整，拒绝安装"
    fi
    echo "[INFO] 校验包内 SHA256SUMS（读约 2 GiB，可能需要几十秒）..."
    if ! (cd "$BASE_DIR" && sha256sum -c --quiet SHA256SUMS); then
        error "包内 SHA256SUMS 校验失败，拒绝安装"
    fi
    echo "[PASS] 包内 SHA256SUMS 校验通过"
else
    echo "[WARN] 已跳过我包内 SHA256SUMS 校验（--skip-verify）"
fi

# 由 manifest.json 打印计划，并生成“分区号|名称|文件|sha256|大小”表
echo
echo "== 安装计划（只读）=="
if ! python3 - "$BASE_DIR" "$PLAN_FILE" <<'PY'
import json, re, sys
from pathlib import Path

base = Path(sys.argv[1])
plan_file = Path(sys.argv[2])


def safe_rel(rel):
    if not isinstance(rel, str) or not rel or "\x00" in rel or "\\" in rel or rel.startswith("/"):
        return False
    parts = rel.split("/")
    return all(p not in ("", ".", "..") for p in parts)


m = json.loads((base / "manifest.json").read_text(encoding="utf-8"))
if not isinstance(m, dict):
    raise SystemExit("manifest.json 顶层不是对象")
print(f"package: {m.get('build_id')}  board={m.get('board')}  product_config={m.get('product_config')}  selinux={m.get('security', {}).get('selinux')}")
print(f"format: {m.get('format')}  signature: {m.get('signature', {}).get('status')}")
print(f"partition_table: {m.get('partition_table')}  firmware: uefi  min_disk_gb: {m.get('requires', {}).get('min_disk_gb')}")
lines = []
images = m.get("images", [])
if not isinstance(images, list):
    raise SystemExit("manifest images 不是数组")
for idx, img in enumerate(images, start=1):
    if not isinstance(img, dict):
        raise SystemExit("manifest images 含非对象项")
    name = img.get("name", "?")
    if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", name):
        raise SystemExit(f"manifest image 名称非法: {name!r}")
    rel = img.get("file")
    if rel is not None:
        if not safe_rel(rel) or not (base / rel).is_file() or (base / rel).is_symlink():
            raise SystemExit(f"manifest image 路径越界或不存在: {name}: {rel!r}")
        print(f"  p{idx}  {name:<10} <- {rel}  size={img.get('size')}  sha256={str(img.get('sha256'))[:12]}…")
        lines.append(f"{idx}|{name}|{rel}|{img.get('sha256')}|{img.get('size')}")
    else:
        print(f"  p{idx}  {name:<10} <- (无镜像)  status={img.get('status')}  （flash.sh 会格式化为空 ext4）")
        lines.append(f"{idx}|{name}|-|-|0")
for w in m.get("warnings", []):
    print(f"  [WARN] {w}")
plan_file.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
then
    error "manifest 校验失败，拒绝安装"
fi

if [[ "$APPLY" -eq 0 ]]; then
    echo
    echo "[DRY-RUN] 未写盘。确认目标盘后执行："
    echo "  sudo $0 --device $DEV --apply --erase-disk"
    exit 0
fi

# 写路径前置检查：工具、镜像、签名状态提醒
MISSING_TOOLS=()
for t in fdisk dd jq wipefs sync numfmt mkfs.vfat mkfs.ext4 partprobe blockdev mount umount mkswap sha256sum; do
    command -v "$t" >/dev/null 2>&1 || MISSING_TOOLS+=("$t")
done
if [[ ${#MISSING_TOOLS[@]} -gt 0 ]]; then
    error "缺少刷机依赖工具：${MISSING_TOOLS[*]}（Ubuntu 可装 util-linux e2fsprogs dosfstools jq）"
fi
for req in images/efi.img images/system.img images/vendor.img images/eng_system.img images/vmlinux.efi images/ramdisk.img policy/partition.json; do
    [[ -f "$BASE_DIR/$req" ]] || error "缺少必需文件: $req"
done
if grep -q '"status": "unsigned"' "$BASE_DIR/manifest.json"; then
    echo "[WARN] 这是 UNSIGNED 开发包（未做 ed25519 签名）"
fi

echo
echo "!! 即将清空目标盘：$DEV（$MODEL / $SERIAL / $SIZE）!!"
echo "!! 将重新分区并写入 images/；不会写 userdata、不要加 -u !! "
[[ ${#SERIAL} -ge 4 ]] || error "无法读取目标盘序列号（至少 4 位），拒绝继续"
SUFFIX="${SERIAL: -4}"
read -r -p "请输入上面显示的磁盘序列号后四位确认清盘（不一致将取消）: " ANSWER || true
echo
if [[ "$ANSWER" != "$SUFFIX" ]]; then
    error "序列号确认不匹配，已取消（未写盘）"
fi

echo "[INFO] 调用 flash.sh 开始写盘..."
"$BASE_DIR/flash_tool/flash.sh" -d "$DEV" -i "$BASE_DIR/images" -c "$BASE_DIR/policy/partition.json" -r

echo "[INFO] 写盘完成，开始读回校验..."
sync
SEP=""
if [[ "$DEV" =~ nvme[0-9]+n[0-9]+$ ]]; then SEP="p"; fi
while IFS='|' read -r IDX NAME REL SHA SIZE_IMG; do
    [[ -n "$IDX" ]] || continue
    [[ "$REL" != "-" ]] || continue
    [[ "$NAME" != "efi" ]] || continue
    PART="${DEV}${SEP}${IDX}"
    [[ -b "$PART" ]] || error "读回校验失败：找不到分区设备 $PART"
    echo "[INFO] 读回 p${IDX} ${NAME}（${SIZE_IMG} B）..."
    ACTUAL="$(head -c "$SIZE_IMG" "$PART" | sha256sum | awk '{print $1}')"
    if [[ "$ACTUAL" != "$SHA" ]]; then
        error "读回校验失败：${NAME} 实际 ${ACTUAL} != 预期 ${SHA}（刷写可能未成功，不要重启）"
    fi
    echo "[PASS] 读回 p${IDX} ${NAME} sha256 一致"
done < "$PLAN_FILE"

# ESP 引导文件校验（efi.img 写入后被 flash.sh 追加 vmlinux.efi/ramdisk.img，不能按原始镜像哈希比对）
EFI_IDX="$(awk -F'|' '$2=="efi"{print $1; exit}' "$PLAN_FILE")"
if [[ -n "$EFI_IDX" ]]; then
    EFI_PART="${DEV}${SEP}${EFI_IDX}"
    MNT_DIR="$(mktemp -d /tmp/shuyuan-efi-check.XXXXXX)"
    if mount -o ro "$EFI_PART" "$MNT_DIR"; then
        for f in vmlinux.efi ramdisk.img; do
            if cmp -s "$BASE_DIR/images/$f" "$MNT_DIR/$f"; then
                echo "[PASS] ESP /$f 与包内一致"
            else
                error "ESP /$f 与包内不一致（读回校验失败）"
            fi
        done
        if ! umount "$MNT_DIR"; then
            error "卸载 ESP 校验挂载点失败：$MNT_DIR"
        fi
        rmdir "$MNT_DIR" || true
        MNT_DIR=""
    else
        error "无法挂载 ESP 进行引导文件校验（$EFI_PART），拒绝报告安装成功；请检查分区/vfat 挂载能力后重装"
    fi
fi

echo
echo "[RESULT] 一键安装完成：已重新分区、写入并读回校验通过。"
echo "下一步：确认启动顺序为 UEFI only / Secure Boot off，插串口抓首启日志（5/5 ready）。"