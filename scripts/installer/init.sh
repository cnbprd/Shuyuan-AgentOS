#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 枢元 OS「营室」（安装器环境，文本/串口界面，无图形栈）
# 放在 install-yingshi.img 中，由安装器专用 GRUB 引导。
# 流程：校验内核版本 -> 加载同源 USB/SCSI 模块 -> 挂载并校验 U 盘载荷
#       -> 探测目标盘（只选 NVMe 整盘，不选 U 盘自身）-> 人工确认 INSTALL
#       -> sy-gpt 建 GPT（p1 EF00 / p2-p6 8300 / p7 8305）
#       -> dd 写分区镜像 -> 读回 SHA-256 -> 格式化空 userdata -> 提示重启。

PATH=/bin:/sbin:/usr/bin:/usr/sbin
export PATH

PROMPT_TAG="[sy-install]"
PAYLOAD=/mnt/payload
ESP_MNT=/mnt/esp
PAYLOAD_RW_MNT=/mnt/syusb
LOG_ROOT_NAME=SY-LOGS
# 底座 ramdisk 没有 /tmp；先建运行目录，失败则退回根目录，最后退回 /dev/null，
# 保证“日志不可写”绝不能反过来把安装器打死（: 是特殊内建，重定向失败会退出 shell）。
RUNDIR=/tmp
mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR=/
LOG_BUF="$RUNDIR/sy-install.log"
touch "$LOG_BUF" 2>/dev/null || LOG_BUF=/dev/null
REPORT_ID=""
REPORT_DIR=""
RP_RESULT=""
RP_REASON=""
TARGET=""
PAYLOAD_OK=0
PAYLOAD_DEV=""
AUTO_CONFIRM=0
KVER_EXPECT=6.6.76

now() {
    date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo unknown-time
}

log() {
    echo "$PROMPT_TAG $*"
    echo "$(now) $PROMPT_TAG $*" >> "$LOG_BUF" 2>/dev/null
}

# 把一次安装的现场写成报告包：文本记录 + 内核日志 + 探针信息。
# 需求：安装时无论何种报错都必须留下可上传的日志；ESP(FAT32) 优先，Windows 可直接读；
# ESP 不可写时退回 U 盘载荷分区(ext4)。
report_probe() {
    PROBE_OUT="$1"
    {
        echo "# Shuyuan OS installer probe"
        echo "report_id=$REPORT_ID"
        echo "result=$RP_RESULT"
        echo "reason=$META_REASON"
        echo "time_local=$(date 2>/dev/null)"
        echo "time_utc=$(date -u 2>/dev/null)"
        echo "kernel=$(uname -r 2>/dev/null)"
        echo "target=${TARGET:-none}"
        echo "payload_dev=${PAYLOAD_DEV:-none}"
        echo "auto_confirm=$AUTO_CONFIRM"
        echo
        echo "## uname -a"
        uname -a 2>&1
        echo
        echo "## /proc/cmdline"
        cat /proc/cmdline 2>&1
        echo
        echo "## /proc/partitions"
        cat /proc/partitions 2>&1
        echo
        echo "## block devices (sysfs size in 512B sectors)"
        for b in /sys/class/block/*; do
            [ -e "$b" ] || continue
            printf '%s sectors=%s\n' "$(basename "$b")" "$(cat "$b/size" 2>/dev/null)"
        done
        echo
        echo "## /etc/sy-layout (name type size_MiB)"
        cat /etc/sy-layout 2>&1
        echo
        echo "## payload listing"
        # 载荷分区来自不可信 U 盘：列表输出设上限，避免海量目录项把探针写满 ESP。
        ls -l "$PAYLOAD" 2>&1 | head -n 200
        ls -l "$PAYLOAD/images" 2>&1 | head -n 200
        echo
        echo "## payload SHA256SUMS"
        # 不能直接 cat：若 SHA256SUMS 是指向 FIFO 或 /dev/zero 的符号链接，失败报告流程会卡死；
        # 普通大文件也只保留前 64 KiB，保证探针可写完。
        if [ -L "$PAYLOAD/SHA256SUMS" ]; then
            echo "(skipped: SHA256SUMS is a symlink)"
        elif [ -f "$PAYLOAD/SHA256SUMS" ]; then
            head -c 65536 "$PAYLOAD/SHA256SUMS" 2>&1
            echo
        else
            echo "(SHA256SUMS missing or not a regular file)"
        fi
    } > "$PROBE_OUT" 2>&1
}

write_report() {
    WR_ROOT="$1"
    [ -n "$REPORT_ID" ] || return 1
    WR_BASE="$WR_ROOT/$LOG_ROOT_NAME"
    # SY-LOGS 可能来自不可信载荷分区上预置的符号链接/普通文件，不能跟随它把报告写到根文件系统等其他位置。
    if [ -L "$WR_BASE" ] || { [ -e "$WR_BASE" ] && [ ! -d "$WR_BASE" ]; }; then
        return 1
    fi
    mkdir -p "$WR_BASE" 2>/dev/null || return 1
    [ ! -L "$WR_BASE" ] || return 1
    # init 进程 PID 恒为 1；无 RTC 或时钟不准时 date 可能跨启动重复，不能复用/覆盖旧报告目录。
    WR_DIR="$WR_BASE/$REPORT_ID"
    WR_N=2
    while [ -e "$WR_DIR" ] || [ -L "$WR_DIR" ]; do
        WR_DIR="$WR_BASE/${REPORT_ID}-${WR_N}"
        WR_N=$((WR_N + 1))
        [ "$WR_N" -le 1000 ] || return 1
    done
    mkdir "$WR_DIR" 2>/dev/null || return 1
    # 顺延后的目录名才是实际 report_id，meta/probe 与目录名保持一致。
    REPORT_ID="$(basename "$WR_DIR")"
    # meta/probe 是逐行 key=value 协议：dd/mke2fs 的 stderr 可能多行，原样写入会
    # 多出伪造的 result=/reason= 行，上传端与接收器按首条/末条解析会被污染。
    # 完整多行原因仍在 install.log 里；此处只保留首行。
    META_REASON=$(printf '%s' "$RP_REASON" | sed -n '1p')
    [ -n "$META_REASON" ] || META_REASON="unknown failure"
    if [ -s "$LOG_BUF" ]; then
        cp "$LOG_BUF" "$WR_DIR/install.log" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
        [ -s "$WR_DIR/install.log" ] || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    else
        # LOG_BUF 退回 /dev/null 时 cp 会“成功”得到空 install.log，接收器随后会因空文件拒收。
        # 写一条最小失败记录兜底，保证“任何报错都留下可上传报告”。
        {
            echo "$(now) $PROMPT_TAG install log buffer was not writable; failure happened before log could be recorded"
            echo "$(now) $PROMPT_TAG result=${RP_RESULT:-unknown} reason=$META_REASON"
        } > "$WR_DIR/install.log" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    # ESP 只剩十几 MiB：dmesg 只保留尾部 2000 行，避免写满引导分区。
    # 捕获 stderr 并兜底占位：内核收紧了 dmesg 权限时输出为空，若不兜底，
    # 日志接收器/上传脚本会以“dmesg.txt 为空”拒收整份失败报告，违背“任何报错都上传日志”。
    if ! dmesg 2>&1 | tail -n 2000 > "$WR_DIR/dmesg.txt" 2>/dev/null; then
        rm -rf "$WR_DIR" 2>/dev/null
        return 1
    fi
    if [ ! -s "$WR_DIR/dmesg.txt" ]; then
        echo "(dmesg produced no output; kernel ring buffer unavailable or empty; see probe.txt)" > "$WR_DIR/dmesg.txt" 2>/dev/null \
            || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    report_probe "$WR_DIR/probe.txt"
    if [ ! -s "$WR_DIR/probe.txt" ]; then
        {
            echo "# Shuyuan OS installer probe (minimal fallback)"
            echo "report_id=$REPORT_ID"
            echo "result=$RP_RESULT"
            echo "reason=$META_REASON"
            echo "probe_note=full probe output could not be written"
        } > "$WR_DIR/probe.txt" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    {
        echo "report_id=$REPORT_ID"
        echo "result=$RP_RESULT"
        echo "reason=$META_REASON"
        echo "time_local=$(date 2>/dev/null)"
        echo "time_utc=$(date -u 2>/dev/null)"
        echo "kernel=$(uname -r 2>/dev/null)"
        echo "target=${TARGET:-none}"
        echo "payload_dev=${PAYLOAD_DEV:-none}"
        echo "auto_confirm=$AUTO_CONFIRM"
        echo "log_version=1"
    } > "$WR_DIR/meta.txt" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    cat > "$WR_DIR/README.txt" 2>/dev/null <<'EOT'
Shuyuan OS installer error report
=================================
This folder is written by the Shuyuan OS installer ("Yingshi") when an
installation fails. Please upload it to the repository so the failure can
be diagnosed:

  1. Windows: run scripts/installer/windows/collect-install-log.ps1
     (or the same script with -Upload to commit+push into install-logs/).
  2. Linux/WSL: run scripts/installer/collect-install-log.sh --from-path <this folder>
     then scripts/installer/upload-install-log.sh install-logs/<report-id>.

Contents:
  install.log  installer transcript (steps, errors, reasons)
  dmesg.txt    kernel ring buffer (USB/NVMe/IO errors)
  probe.txt    cmdline, partitions, block devices, layout, payload listing
  meta.txt     report id, result, reason, kernel, target disk

Do not edit the files. If the report may contain sensitive data, say so in
the upload commit message; never publish this folder outside the repository.
EOT
    # 写盘失败时不能把半成品目录当成功路径返回给 save_report：上传/接收端会因
    # 缺文件或空文件拒收，调用方还误以为日志已保存。全部写完并复验协议字段后才报成功。
    for wr_file in install.log dmesg.txt probe.txt meta.txt README.txt; do
        if [ ! -f "$WR_DIR/$wr_file" ] || [ ! -s "$WR_DIR/$wr_file" ]; then
            rm -rf "$WR_DIR" 2>/dev/null
            return 1
        fi
    done
    WR_META_ID=$(sed -n '1p' "$WR_DIR/meta.txt" 2>/dev/null)
    WR_META_RESULT=$(sed -n '2p' "$WR_DIR/meta.txt" 2>/dev/null)
    if [ "$WR_META_ID" != "report_id=$REPORT_ID" ] || [ "$WR_META_RESULT" != "result=$RP_RESULT" ]; then
        rm -rf "$WR_DIR" 2>/dev/null
        return 1
    fi
    sync
    echo "$WR_DIR"
}

# 只读挂载候选 ESP 并校验 SY-INSTALL-TAG，确认目标后才 remount 为可写；
# 避免故障扫描时把任意非安装盘 vfat 分区短暂挂成可写。
try_mount_esp_rw() {
    _esp_try_dev="$1"
    ESP_DEV=""
    [ -b "$_esp_try_dev" ] || return 1
    # 本内核 FAT 默认 codepage 是 936 但只内建了 437；显式指定内建值，避免
    # "FAT-fs (sda1): codepage cp936 not found" 导致 ESP 挂不上。
    mount -t vfat -o ro,iocharset=utf8,codepage=437 "$_esp_try_dev" "$ESP_MNT" 2>"$RUNDIR/sy-esp-mount.err" || return 1
    if [ ! -f "$ESP_MNT/SY-INSTALL-TAG" ]; then
        umount "$ESP_MNT" 2>/dev/null
        return 1
    fi
    if mount -o remount,rw "$ESP_MNT" 2>>"$RUNDIR/sy-esp-mount.err"; then
        ESP_DEV="$_esp_try_dev"
        return 0
    fi
    umount "$ESP_MNT" 2>/dev/null || { ESP_DEV=""; return 1; }
    if mount -t vfat -o rw,iocharset=utf8,codepage=437 "$_esp_try_dev" "$ESP_MNT" 2>>"$RUNDIR/sy-esp-mount.err"; then
        ESP_DEV="$_esp_try_dev"
        return 0
    fi
    ESP_DEV=""
    return 1
}

mount_esp_rw() {
    ESP_DEV=""
    ESP_MODDIR="${MODDIR:-/lib/modules/$(uname -r)}"
    mkdir -p "$ESP_MNT" 2>/dev/null || return 1
    mountpoint -q "$ESP_MNT" && umount "$ESP_MNT" 2>/dev/null
    [ -f "$ESP_MODDIR/fat.ko" ] && insmod "$ESP_MODDIR/fat.ko" 2>/dev/null
    [ -f "$ESP_MODDIR/vfat.ko" ] && insmod "$ESP_MODDIR/vfat.ko" 2>/dev/null
    if [ -n "$PAYLOAD_DEV" ]; then
        # 多位数分区号必须整体剥离：旧写法 %[0-9] 只去一位，/dev/sda12 → /dev/sda11；
        # 先取出末尾连续数字串，再整段删除，兼容 sda12 / nvme0n1p12 / mmcblk0p10。
        PART_DIGITS="${PAYLOAD_DEV##*[!0-9]}"
        ESP_DEV="${PAYLOAD_DEV%"$PART_DIGITS"}1"
        try_mount_esp_rw "$ESP_DEV" || return 1
        return 0
    fi
    # 载荷分区还没找到就失败（内核版本/模块错误）时，按 SY-INSTALL-TAG 标记扫描 U 盘 ESP。
    # 不能只看 sd*：USB-NVMe 盒或未来 initramfs 把安装盘枚举成 nvme/mmcblk 时也必须
    # 能找到带标记的 ESP，否则“任何报错都留日志”会在早期失败路径失效。只有挂载后
    # 读到 SY-INSTALL-TAG 才接受，不会误把目标盘当 ESP 写入。
    for d in /sys/class/block/*; do
        [ -e "$d" ] || continue
        [ -e "$d/partition" ] || continue
        bd=$(basename "$d")
        case "$bd" in
            loop*|ram*|zram*|dm-*|md*|sr*) continue ;;
        esac
        if try_mount_esp_rw "/dev/$bd"; then
            return 0
        fi
    done
    return 1
}

mount_payload_rw() {
    mount -o remount,rw "$PAYLOAD" 2>/dev/null && {
        PAYLOAD_RW_ROOT="$PAYLOAD"
        return 0
    }
    mkdir -p "$PAYLOAD_RW_MNT"
    mount -t ext4 -o rw "$PAYLOAD_DEV" "$PAYLOAD_RW_MNT" 2>/dev/null && {
        PAYLOAD_RW_ROOT="$PAYLOAD_RW_MNT"
        return 0
    }
    return 1
}

save_report() {
    RP_RESULT="$1"
    RP_REASON="$2"
    REPORT_ID="$(date +%Y%m%dT%H%M%S 2>/dev/null || echo unknown)-$$"
    REPORT_DIR=""
    SAVED_WHERE=""
    if mount_esp_rw; then
        REPORT_DIR=$(write_report "$ESP_MNT") && SAVED_WHERE="esp:$ESP_DEV"
    else
        log "log: ESP not writable ($ESP_DEV), trying payload"
    fi
    if [ -z "$REPORT_DIR" ] && mount_payload_rw; then
        REPORT_DIR=$(write_report "$PAYLOAD_RW_ROOT") && SAVED_WHERE="payload:$PAYLOAD_DEV"
    fi
    if [ -n "$REPORT_DIR" ]; then
        log "SY_LOG_SAVED dir=$REPORT_DIR where=$SAVED_WHERE"
        log "SY_LOG_NEXT power off, unplug the USB disk, run scripts/installer/windows/collect-install-log.ps1 on Windows, upload to repo install-logs/"
    else
        log "SY_LOG_SAVED dir=none (no writable USB partition; capture the serial console instead)"
    fi
    sync
}

fail() {
    FAIL_REASON="$*"
    log "FAIL: $FAIL_REASON"
    log "SY_INSTALL_FAIL reason=$FAIL_REASON"
    save_report fail "$FAIL_REASON"
    echo "SY_INSTALL_FAIL reason=$FAIL_REASON"
    umount "$PAYLOAD" 2>/dev/null
    umount "$ESP_MNT" 2>/dev/null
    umount "$PAYLOAD_RW_MNT" 2>/dev/null
    sync
    poweroff -f
    exit 1
}

log "=== Shuyuan OS installer (text/serial, unsigned P1) ==="

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null

KVER=$(uname -r)
log "kernel=$KVER"
[ "$KVER" = "$KVER_EXPECT" ] || fail "kernel version $KVER != $KVER_EXPECT; modules are built for $KVER_EXPECT"

MODDIR="/lib/modules/$KVER"
[ -d "$MODDIR" ] || fail "missing module directory $MODDIR"

for mod in sd_mod usb-storage uas; do
    [ -f "$MODDIR/$mod.ko" ] || fail "missing module $MODDIR/$mod.ko"
    log "insmod $mod.ko"
    insmod "$MODDIR/$mod.ko" || fail "insmod $mod.ko failed"
done

# FAT/VFAT 仅用于把安装失败日志写进 U 盘 ESP（FAT32，Windows 可读）；
# 模块缺失不阻断安装，日志会退回载荷分区。
for mod in fat vfat; do
    if [ -f "$MODDIR/$mod.ko" ]; then
        log "insmod $mod.ko (for ESP log)"
        insmod "$MODDIR/$mod.ko" 2>/dev/null || log "WARN insmod $mod.ko failed; ESP logging unavailable"
    fi
done

# 内核在 kernel.config 中 USB_STORAGE=m / BLK_DEV_SD=m；模块加载后 USB 盘才出现。
log "probing USB payload (ext4, label SHUYUAN_PAYLOAD)"
mkdir -p "$PAYLOAD" "$ESP_MNT"
i=0
while [ "$i" -lt 25 ]; do
    for d in /sys/class/block/sd*; do
        [ -e "$d" ] || continue
        sd=$(basename "$d")
        # 只尝试分区节点（如 sda1/sda2）；跳过整盘 sda，避免对无分区表/整盘挂载做无效尝试。
        [ -e "$d/partition" ] || continue
        [ -b "/dev/$sd" ] || continue
        mount_err=$(mount -t ext4 -o ro "/dev/$sd" "$PAYLOAD" 2>&1)
        mount_rc=$?
        if [ "$mount_rc" -eq 0 ]; then
            if [ -f "$PAYLOAD/SHA256SUMS" ] && [ -f "$PAYLOAD/images/system.img" ]; then
                PAYLOAD_OK=1
                PAYLOAD_DEV="/dev/$sd"
                break
            fi
            umount "$PAYLOAD" 2>/dev/null
        else
            log "mount /dev/$sd ro ext4 failed rc=$mount_rc: $mount_err"
        fi
    done
    [ "$PAYLOAD_OK" = "1" ] && break
    sleep 1
    i=$((i + 1))
done
[ "$PAYLOAD_OK" = "1" ] || fail "cannot find/ext4-mount payload partition (USB_STORAGE/UAS/SD modules or payload label problem)"
log "payload mounted: $PAYLOAD_DEV -> $PAYLOAD"

# 写盘前先校验载荷清单，避免半截 U 盘或坏块被写进目标盘。
# 清单必须非空、格式严格，且后面 write_part() 只允许写已在此处校验过的 images/*。
payload_image_verified() {
    case "$VERIFIED_IMAGES" in
        *"|images/$1|"*) return 0 ;;
    esac
    return 1
}

# 返回清单校验阶段记录的哈希快照（不是写盘后重新读取源文件得到的哈希）。
payload_image_sha() {
    _sha_rest="$VERIFIED_IMAGE_SHAS"
    while [ -n "$_sha_rest" ]; do
        _sha_rest=${_sha_rest#|}
        _sha_item=${_sha_rest%%|*}
        case "$_sha_item" in
            "images/$1:"*) printf '%s\n' "${_sha_item#*:}"; return 0 ;;
        esac
        _sha_rest=${_sha_rest#"$_sha_item"}
    done
    return 1
}

verify_payload_manifest() {
    MANIFEST="$PAYLOAD/SHA256SUMS"
    if [ -L "$MANIFEST" ] || [ ! -f "$MANIFEST" ]; then
        fail "payload manifest missing or symlink: SHA256SUMS"
    fi
    # 清单文件也来自不可信 U 盘：先限制体积，避免超大单行/海量行消耗内存与启动时间。
    MANIFEST_BYTES=$(wc -c < "$MANIFEST" 2>/dev/null || echo 0)
    case "$MANIFEST_BYTES" in
        ''|*[!0-9]*) fail "cannot read payload manifest size: SHA256SUMS" ;;
    esac
    if [ "$MANIFEST_BYTES" -gt 65536 ]; then
        fail "payload SHA256SUMS too large: $MANIFEST_BYTES bytes (limit 65536)"
    fi
    if [ -L "$PAYLOAD/images" ] || [ ! -d "$PAYLOAD/images" ]; then
        fail "payload images directory missing or symlink: $PAYLOAD/images"
    fi
    VERIFIED_IMAGES=""
    VERIFIED_IMAGE_SHAS=""
    MANIFEST_ENTRIES=0
    # 末行没有换行时 read 会返回非零但已经赋值，必须处理该行；否则清单最后一项被静默跳过，
    # verify 阶段放行，直到分区写完才在 write_part 因未验证失败。
    while read -r sum file extra || [ -n "${sum:-}" ]; do
        [ -n "$sum" ] || continue
        if [ -z "${file:-}" ]; then
            fail "payload SHA256SUMS line missing path"
        fi
        if [ -n "${extra:-}" ]; then
            fail "payload SHA256SUMS malformed line: $file"
        fi
        case "$sum" in
            *[!0-9a-f]*) fail "payload SHA256SUMS invalid checksum: $file" ;;
        esac
        [ "${#sum}" -eq 64 ] || fail "payload SHA256SUMS invalid checksum length: $file"
        case "$file" in
            images/*) ;;
            *) fail "payload SHA256SUMS path not under images/: $file" ;;
        esac
        case "/$file/" in
            *"/../"*|*"/./"*|*"//"*) fail "payload SHA256SUMS unsafe path: $file" ;;
        esac
        # 只允许 images/<单级文件名>：拒绝子目录路径，避免经由可替换的中间目录/符号链接逃出载荷分区。
        case "${file#images/}" in
            ''|*/*) fail "payload SHA256SUMS path must be a direct file under images/: $file" ;;
        esac
        # VERIFIED_IMAGES 用 "|" 分隔且 payload_image_verified 用子串匹配；改为与 syos-verify /
        # flash_shuyuan 同口径的安全字符集，避免分隔符/通配符等特殊文件名进入校验名单。
        case "${file#images/}" in
            *[!A-Za-z0-9._-]*) fail "payload SHA256SUMS unsafe image name: $file" ;;
        esac
        case "$VERIFIED_IMAGES" in
            *"|$file|"*) fail "payload SHA256SUMS duplicate entry: $file" ;;
        esac
        # 不可信 U 盘可能用符号链接把 images/system.img 指向 /dev/zero（读取挂死）
        # 或 initramfs 内其他文件；必须要求真实、非空的普通文件。
        if [ -L "$PAYLOAD/$file" ] || [ ! -f "$PAYLOAD/$file" ] || [ ! -s "$PAYLOAD/$file" ]; then
            fail "payload file missing, empty or symlink: $file"
        fi
        got=$(sha256sum "$PAYLOAD/$file" | cut -d' ' -f1)
        [ "$got" = "$sum" ] || fail "payload sha256 mismatch: $file"
        VERIFIED_IMAGES="${VERIFIED_IMAGES}|$file|"
        VERIFIED_IMAGE_SHAS="${VERIFIED_IMAGE_SHAS}|$file:$sum|"
        MANIFEST_ENTRIES=$((MANIFEST_ENTRIES + 1))
        log "payload file ok: $file"
    done < "$MANIFEST"
    [ "$MANIFEST_ENTRIES" -gt 0 ] || fail "payload SHA256SUMS has no image entries"
}

# 固定要写入目标盘的系统分区镜像（p4/p5/p7 可缺省：留空或现场格式化）。
# 必须在分区/写盘前确认这些镜像都已列入清单并校验通过，避免清单只列一个无关文件、
# write_part 逐个 "absent -> skip" 后仍打印 SY_INSTALL_OK 留下一块不可启动的盘。
verify_required_payload_images() {
    for req in efi.img system.img vendor.img eng_system.img; do
        payload_image_verified "$req" || fail "payload SHA256SUMS missing required image: images/$req"
        if [ -L "$PAYLOAD/images/$req" ] || [ ! -f "$PAYLOAD/images/$req" ]; then
            fail "required payload image missing or symlink: images/$req"
        fi
    done
}
cd "$PAYLOAD" || fail "cd payload"
verify_payload_manifest
verify_required_payload_images

# 目标盘探测：只接受 NVMe 整盘（nvmeXnY，排除 nvmeXnYpZ 分区），
# 不接受 sd*（那是安装 U 盘自身），也不写死 /dev/nvme0n1。
# 单盘自动选中；多盘列出候选并要求按编号选择，避免猜盘误写。
log "probing target NVMe disks (excluding installation media)"
COUNT=0
CANDS=""
for d in /sys/class/block/nvme*n*; do
    [ -e "$d" ] || continue
    dev=$(basename "$d")
    [ -e "$d/partition" ] && continue
    case "$dev" in
        *p[0-9]*) continue ;;
    esac
    [ -b "/dev/$dev" ] || continue
    # 安装载荷所在整盘绝不能成为目标盘：外置 NVMe/USB-NVMe 盒启动时
    # PAYLOAD_DEV 可能是 /dev/nvme0n1p2，若只按 sd* 排除会把载荷盘自身选为目标并擦掉。
    case "$PAYLOAD_DEV" in
        "/dev/$dev"|"/dev/${dev}p"[0-9]*|"/dev/$dev"[0-9]*)
            log "skip installation payload disk: /dev/$dev (payload $PAYLOAD_DEV)"
            continue
            ;;
    esac
    sz=$(cat "$d/size" 2>/dev/null)
    [ -n "$sz" ] || sz=0
    mib=$((sz / 2048))
    log "candidate target: /dev/$dev sectors=$sz (${mib}MiB)"
    if [ -z "$CANDS" ]; then CANDS="$dev"; else CANDS="$CANDS $dev"; fi
    COUNT=$((COUNT + 1))
done
[ "$COUNT" -gt 0 ] || fail "no target NVMe whole disk found"
if [ "$COUNT" = "1" ]; then
    TARGET="$CANDS"
else
    log "multiple NVMe disks found; refusing to guess target"
    i=0
    for dev in $CANDS; do
        i=$((i + 1))
        log "  [$i] /dev/$dev"
    done
    printf "Select target NVMe disk [1-%d]: " "$COUNT"
    IFS= read -r sel || [ -n "${sel:-}" ] || fail "no target disk selection"
    SEL_RAW=$sel
    case "$sel" in
        ''|*[!0-9]*) fail "invalid target disk selection: $SEL_RAW" ;;
    esac
    # 允许前导零（"01"）：先按十进制规范化，再做范围与索引比较，避免 [ "$i" = "$sel" ] 匹配失败。
    while [ "${sel#0}" != "$sel" ]; do sel=${sel#0}; done
    if [ -z "$sel" ] || [ "${#sel}" -gt 6 ] || [ "$sel" -lt 1 ] || [ "$sel" -gt "$COUNT" ]; then
        fail "target disk selection out of range: $SEL_RAW"
    fi
    i=0
    for dev in $CANDS; do
        i=$((i + 1))
        [ "$i" -eq "$sel" ] && TARGET="$dev"
    done
    [ -n "$TARGET" ] || fail "target disk selection failed"
fi
log "selected target: /dev/$TARGET"

# 预检目标盘容量（在请求 INSTALL 确认之前失败，避免用户确认后才发现盘太小）。
[ -f /etc/sy-layout ] || fail "missing /etc/sy-layout"
REQ_FIXED_MIB=0
while read -r _name _type mib; do
    case "${mib:-}" in
        ''|*[!0-9]*) continue ;;
    esac
    if [ "$mib" -gt 0 ]; then
        REQ_FIXED_MIB=$((REQ_FIXED_MIB + mib))
    fi
done < /etc/sy-layout
TARGET_SECTORS=$(cat "/sys/class/block/$TARGET/size" 2>/dev/null || echo 0)
case "$TARGET_SECTORS" in
    ''|*[!0-9]*) TARGET_SECTORS=0 ;;
esac
TARGET_MIB=$((TARGET_SECTORS / 2048))
# 固定分区之外至少预留 64 MiB 给 p7（userdata）与 GPT 对齐/备份头开销。
MIN_TARGET_MIB=$((REQ_FIXED_MIB + 64))
if [ "$TARGET_MIB" -lt "$MIN_TARGET_MIB" ]; then
    fail "target too small: /dev/$TARGET has ${TARGET_MIB} MiB, need at least ${MIN_TARGET_MIB} MiB"
fi
log "target capacity ok: ${TARGET_MIB} MiB >= required ${MIN_TARGET_MIB} MiB (fixed ${REQ_FIXED_MIB} MiB + 64 MiB for p7/userdata)"

# 可选无人值守参数（仅 QEMU 冒烟/批量测试使用；最终 U 盘 grub.cfg 默认不带）。
case " $(cat /proc/cmdline) " in
    *" sy.auto=1 "*) AUTO_CONFIRM=1; log "sy.auto=1: skip interactive INSTALL prompt" ;;
esac

if [ "$AUTO_CONFIRM" != "1" ]; then
    printf "Type INSTALL to erase /dev/%s and write Shuyuan OS: " "$TARGET"
    read answer
    [ "$answer" = "INSTALL" ] || fail "user did not type INSTALL (cancelled)"
fi

log "partitioning /dev/$TARGET from /etc/sy-layout"
sy-gpt "/dev/$TARGET" /etc/sy-layout > "$RUNDIR/sy-gpt.out" 2>&1
GPT_RC=$?
cat "$RUNDIR/sy-gpt.out"
cat "$RUNDIR/sy-gpt.out" >> "$LOG_BUF" 2>/dev/null
[ "$GPT_RC" -eq 0 ] || fail "sy-gpt failed rc=$GPT_RC"

# 等内核/设备节点出现（sy-gpt 已发 BLKRRPART）；等待全部 7 个分区节点，避免只等部分节点导致写盘竞争。
i=0
MISSING=""
while [ "$i" -lt 20 ]; do
    MISSING=""
    for pn in 1 2 3 4 5 6 7; do
        [ -b "/dev/${TARGET}p${pn}" ] || MISSING="$MISSING p${pn}"
    done
    [ -z "$MISSING" ] && break
    sleep 1
    i=$((i + 1))
done
[ -z "$MISSING" ] || fail "partition nodes did not appear after sy-gpt:$MISSING"

write_part() {
    W_PN=$1
    W_IMG=$2
    W_REQUIRED=${3:-optional}
    W_DEV="/dev/${TARGET}p${W_PN}"
    if [ -L "$PAYLOAD/images/$W_IMG" ] || [ ! -f "$PAYLOAD/images/$W_IMG" ]; then
        if [ "$W_REQUIRED" = "required" ]; then
            fail "required payload image missing or symlink: images/$W_IMG"
        fi
        log "p$W_PN: images/$W_IMG absent -> skip (partition stays empty)"
        return 0
    fi
    payload_image_verified "$W_IMG" || fail "payload image not listed in verified SHA256SUMS: images/$W_IMG"
    # 读回必须对照清单校验阶段保存的哈希快照；若写盘后重新 sha256 源文件，恶意/不稳定 U 盘
    # 在确认后换内容时，写入与“源文件”会一起变成新内容，从而掩盖清单不符。
    W_EXPECT=""
    if command -v payload_image_sha >/dev/null 2>&1; then
        W_EXPECT=$(payload_image_sha "$W_IMG" 2>/dev/null || true)
    fi
    if [ -n "$W_EXPECT" ]; then
        case "$W_EXPECT" in
            *[!0-9a-f]*) fail "invalid verified sha256 snapshot for images/$W_IMG" ;;
        esac
        [ "${#W_EXPECT}" -eq 64 ] || fail "invalid verified sha256 snapshot length for images/$W_IMG"
    fi
    [ -b "$W_DEV" ] || fail "missing partition device $W_DEV"
    set -- $(wc -c < "$PAYLOAD/images/$W_IMG")
    W_SIZE=$1
    [ -n "$W_SIZE" ] || fail "cannot get size of $W_IMG"
    # 写前必须确认镜像不超过目标分区大小：旧实现直接 dd，镜像过大时会先覆盖后续分区，
    # 直到读回校验失败才中止，目标盘已被写坏。分区大小取自同一内核导出的 sysfs。
    W_PART_SECTORS=$(cat "/sys/class/block/${TARGET}p${W_PN}/size" 2>/dev/null || echo 0)
    case "$W_PART_SECTORS" in
        ''|*[!0-9]*) W_PART_SECTORS=0 ;;
    esac
    if [ "$W_PART_SECTORS" -le 0 ]; then
        fail "cannot read partition size for /dev/${TARGET}p${W_PN}"
    fi
    W_PART_BYTES=$((W_PART_SECTORS * 512))
    if [ "$W_SIZE" -gt "$W_PART_BYTES" ]; then
        fail "image $W_IMG is larger than partition p$W_PN: $W_SIZE bytes > $W_PART_BYTES bytes"
    fi
    log "p$W_PN: writing $W_IMG ($W_SIZE bytes) -> $W_DEV (partition $W_PART_BYTES bytes)"
    if ! dd if="$PAYLOAD/images/$W_IMG" of="$W_DEV" bs=4194304 2>"$RUNDIR/sy-dd.err"; then
        cat "$RUNDIR/sy-dd.err" >> "$LOG_BUF" 2>/dev/null
        fail "dd $W_IMG failed: $(cat "$RUNDIR/sy-dd.err" 2>/dev/null)"
    fi
    sync
    W_SRC=$(sha256sum "$PAYLOAD/images/$W_IMG" | cut -d' ' -f1)
    W_GOT=$(head -c "$W_SIZE" "$W_DEV" | sha256sum | cut -d' ' -f1)
    [ "$W_SRC" = "$W_GOT" ] || fail "readback sha256 mismatch p$W_PN ($W_IMG)"
    if [ -n "$W_EXPECT" ] && [ "$W_GOT" != "$W_EXPECT" ]; then
        fail "readback sha256 mismatch verified manifest hash p$W_PN ($W_IMG)"
    fi
    log "p$W_PN: readback sha256 ok $W_GOT"
}

# 分区与镜像对应关系来自 policy/partition.json（构建 build-install-usb-image.sh 时写入）。
# p1=efi.img p2=system.img p3=vendor.img p4=sys_prod(img 缺) p5=chip_prod(img 缺) p6=eng_system.img p7=userdata(img 缺)
write_part 1 efi.img required
write_part 2 system.img required
write_part 3 vendor.img required
write_part 4 sys_prod.img
write_part 5 chip_prod.img
write_part 6 eng_system.img required
write_part 7 userdata.img

# 目标盘 p1 已写入的是目标系统专用 efi.img（内含 grub.cfg 指向 nvme0n1p2/3/7 与 vmlinux.efi/ramdisk.img），
# 不是安装 U 盘的安装器 GRUB；所以重启不会再次进入安装器。
log "target GRUB: p1 contains target efi.img (grub.cfg -> ${TARGET}p2/p3/p7, vmlinux.efi + ramdisk.img)"

# 首版载荷没有 userdata.img（与 flash.sh 不加 -u 一致）；空盘首次安装时格式化一个干净 ext4，
# 保证目标系统启动时 /data 可挂载。若将来提供 userdata.img，上面的 write_part 会覆盖写入。
if [ ! -f "$PAYLOAD/images/userdata.img" ]; then
    log "p7: no userdata.img -> mkfs.ext4 fresh userdata on /dev/${TARGET}p7"
    if ! mke2fs -t ext4 -F -L userdata "/dev/${TARGET}p7" > "$RUNDIR/sy-mkfs.out" 2>&1; then
        cat "$RUNDIR/sy-mkfs.out" >> "$LOG_BUF" 2>/dev/null
        fail "mke2fs userdata failed: $(cat "$RUNDIR/sy-mkfs.out" 2>/dev/null)"
    fi
    if ! e2fsck -fn "/dev/${TARGET}p7" > "$RUNDIR/sy-fsck.out" 2>&1; then
        cat "$RUNDIR/sy-fsck.out" >> "$LOG_BUF" 2>/dev/null
        fail "e2fsck userdata failed: $(cat "$RUNDIR/sy-fsck.out" 2>/dev/null)"
    fi
    log "p7: userdata ext4 formatted and fsck clean"
fi

sync
log "SY_INSTALL_OK device=/dev/$TARGET verified=sha256 partitions=7"
log "SY_LOG_NOTE result=ok report=none (reports are written on failure only)"
log "remove installation USB disk, then power off/reboot"

umount "$PAYLOAD" 2>/dev/null
sync
sleep 3
# 底座 toybox 只提供了 poweroff 符号链接，没有 reboot；用 poweroff -f 结束安装器，
# 用户拔掉 U 盘后按电源键重新上电即从目标盘启动。
poweroff -f
sleep 5
exit 0