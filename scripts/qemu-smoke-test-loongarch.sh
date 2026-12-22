#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch64 QEMU 五层 SA 冒烟测试。
# 在 WSL 内运行，验证 Publish SA 9901-9905、shuyuan_status 与跨 SA demo。
#
# 用法：
#   bash scripts/qemu-smoke-test-loongarch.sh
# 可覆盖环境变量：
#   OHOS_ROOT=/root/oh OUT_DIR=$OHOS_ROOT/out/qemu-loongarch64-linux
#   BOOT_TIMEOUT=75 QEMU_BIN=/opt/qemu-8.1/bin/qemu-system-loongarch64
#   EFI_FW=/usr/share/edk2/loongarch64/QEMU_EFI.fd
#   SKIP_INJECT=0|1
# 退出码：0 通过；1 运行/校验失败；2 参数或环境配置非法。

set -euo pipefail
export LC_ALL=C

DEFAULT_OHOS_ROOT=/root/oh
DEFAULT_BOOT_TIMEOUT=150
DEFAULT_QEMU_BIN=/opt/qemu-8.1/bin/qemu-system-loongarch64
DEFAULT_EFI_FW=/usr/share/edk2/loongarch64/QEMU_EFI.fd

usage() {
    printf '%s\n' \
'用法: qemu-smoke-test-loongarch.sh' \
'' \
'环境变量:' \
"  OHOS_ROOT     源码树根目录（默认 ${DEFAULT_OHOS_ROOT}，必须已存在）" \
'  OUT_DIR       构建产物目录（默认 $OHOS_ROOT/out/qemu-loongarch64-linux）' \
'  BOOT_TIMEOUT  启动超时秒数（1-86400，默认 150）' \
"  QEMU_BIN      QEMU 可执行文件（默认 ${DEFAULT_QEMU_BIN}；未设置且默认不可用时回退 PATH）" \
"  EFI_FW        UEFI 固件路径（默认 ${DEFAULT_EFI_FW}）" \
'  SKIP_INJECT   1=跳过镜像注入（默认 0）' \
'' \
'选项:' \
'  -h, --help    显示本帮助'
}

err() { printf 'ERROR: %s\n' "$*" >&2; }
die_config() { err "$*"; exit 2; }
die_runtime() { err "$*"; exit 1; }

if (($# > 1)); then
    die_config "too many arguments (this script accepts only -h/--help)"
fi
if (($# == 1)); then
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die_config "unknown argument: $1"
            ;;
    esac
fi

env_or_default() {
    local name=$1 default=$2 value
    if [[ -v $name ]]; then
        value=${!name}
        if [[ -z $value ]]; then
            die_config "$name must not be empty"
        fi
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

validate_timeout() {
    local value=$1
    [[ $value =~ ^[1-9][0-9]{0,5}$ ]] || die_config "BOOT_TIMEOUT must be an integer in 1..86400"
    if ((value > 86400)); then
        die_config "BOOT_TIMEOUT must be an integer in 1..86400"
    fi
}

validate_path_text() {
    local label=$1 value=$2
    [[ -n $value ]] || die_config "$label must not be empty"
    if [[ $value =~ [[:cntrl:]] ]]; then
        die_config "$label contains control characters"
    fi
    if [[ $value == -* ]]; then
        die_config "$label must not start with '-'"
    fi
}

check_components() {
    local label=$1 path=$2 allow_missing=$3
    local prefix="" part
    local -a parts=()
    IFS='/' read -r -a parts <<< "${path#/}"
    for part in "${parts[@]}"; do
        [[ -n $part ]] || continue
        prefix+="/$part"
        if [[ -L $prefix ]]; then
            die_config "$label contains a symlink component: $prefix"
        fi
        if [[ ! -e $prefix ]]; then
            if [[ $allow_missing -eq 1 ]]; then
                return 0
            fi
            die_config "$label does not exist: $prefix"
        fi
        if [[ ! -d $prefix ]]; then
            die_config "$label component is not a directory: $prefix"
        fi
    done
}

resolve_existing_dir() {
    local label=$1 raw=$2 lexical physical
    validate_path_text "$label" "$raw"
    lexical=$(realpath -m -s -- "$raw") || die_runtime "cannot resolve $label: $raw"
    if [[ $lexical == "/" ]]; then
        die_config "$label must not be /"
    fi
    check_components "$label" "$lexical" 0
    physical=$(cd -P -- "$lexical" && pwd) || die_runtime "cannot enter $label: $lexical"
    RESOLVED_PATH=$physical
}

require_cmd() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die_runtime "missing host tool: $tool"
    done
}

require_regular_file() {
    local label=$1 path=$2 links
    if [[ -L $path ]]; then
        die_runtime "refusing symlink $label: $path"
    fi
    if [[ ! -e $path ]]; then
        die_runtime "missing $label: $path"
    fi
    if [[ ! -f $path || ! -s $path || ! -r $path ]]; then
        die_runtime "$label must be a non-empty readable regular file: $path"
    fi
    links=$(stat -c %h -- "$path" 2>/dev/null) || die_runtime "cannot stat $label: $path"
    if [[ $links != 1 ]]; then
        die_runtime "refusing hard-linked $label: $path"
    fi
}

debugfs_clean_stderr() {
    sed -e '/^debugfs [0-9]/d' -e '/^[[:space:]]*$/d' "$1"
}

# 返回 0=存在，1=不存在，2=debugfs 报错/镜像损坏。
debugfs_stat_exists() {
    local path=$1 image=$2
    local out="$WORK_DIR/.debugfs.out" stderr_file="$WORK_DIR/.debugfs.err" clean
    debugfs -R "stat $path" "$image" > "$out" 2> "$stderr_file" || true
    clean=$(debugfs_clean_stderr "$stderr_file")
    if [[ -n $clean ]]; then
        if [[ $clean == *"File not found by ext2_lookup"* ]]; then
            return 1
        fi
        err "debugfs stat failed for $path: $clean"
        return 2
    fi
    if grep -q '^Inode:' "$out"; then
        return 0
    fi
    err "unexpected debugfs stat output for $path"
    return 2
}

# 返回 0=删除成功或本来就不存在，1=debugfs 报错。
debugfs_rm_if_present() {
    local path=$1 image=$2
    local out="$WORK_DIR/.debugfs.out" stderr_file="$WORK_DIR/.debugfs.err" clean
    debugfs -w -R "rm $path" "$image" > "$out" 2> "$stderr_file" || true
    clean=$(debugfs_clean_stderr "$stderr_file")
    if [[ -n $clean && $clean != *"File not found by ext2_lookup"* ]]; then
        err "debugfs rm failed for $path: $clean"
        return 1
    fi
    return 0
}

# 先删除目标路径再写入，避免 debugfs 在“文件已存在”时仍返回 0 导致静默未注入。
debugfs_inject_file() {
    local relsrc=$1 dest=$2 image=$3
    local out="$WORK_DIR/.debugfs.out" stderr_file="$WORK_DIR/.debugfs.err" clean
    debugfs_rm_if_present "$dest" "$image" || return 1
    : > "$out"
    : > "$stderr_file"
    (
        cd -- "$WORK_DIR" || exit 1
        debugfs -w -R "write $relsrc $dest" "$image" > "$out" 2> "$stderr_file"
    ) || true
    clean=$(debugfs_clean_stderr "$stderr_file")
    if [[ -n $clean ]]; then
        err "debugfs write failed for $dest: $clean"
        return 1
    fi
    if ! grep -q '^Allocated inode:' "$out"; then
        err "unexpected debugfs write output for $dest"
        return 1
    fi
    return 0
}

# 缺失文件输出空文件并返回 0；只有 debugfs/镜像错误才返回 1。
debugfs_extract_file() {
    local path=$1 outfile=$2 image=$3
    local stderr_file="$WORK_DIR/.debugfs.err" clean
    : > "$outfile"
    debugfs -R "cat $path" "$image" > "$outfile" 2> "$stderr_file" || true
    clean=$(debugfs_clean_stderr "$stderr_file")
    if [[ -n $clean ]]; then
        if [[ $clean == *"File not found by ext2_lookup"* ]]; then
            : > "$outfile"
            return 0
        fi
        err "debugfs cat failed for $path: $clean"
        return 1
    fi
    return 0
}

clear_userdata_log() {
    local path=$1 rc=0
    debugfs_rm_if_present "$path" "$USERDATA_IMG" || return 1
    if debugfs_stat_exists "$path" "$USERDATA_IMG"; then
        err "stale log still present after rm: $path"
        return 1
    else
        rc=$?
    fi
    if [[ $rc -ne 1 ]]; then
        err "cannot verify removal of stale log: $path"
        return 1
    fi
    return 0
}

OHOS_ROOT_RAW=$(env_or_default OHOS_ROOT "$DEFAULT_OHOS_ROOT")
OUT_DIR_RAW=""
OUT_DIR_EXPLICIT=0
if [[ -v OUT_DIR ]]; then
    OUT_DIR_RAW=$(env_or_default OUT_DIR "")
    OUT_DIR_EXPLICIT=1
fi
BOOT_TIMEOUT=$(env_or_default BOOT_TIMEOUT "$DEFAULT_BOOT_TIMEOUT")
SKIP_INJECT=$(env_or_default SKIP_INJECT 0)
QEMU_BIN_RAW=$(env_or_default QEMU_BIN "$DEFAULT_QEMU_BIN")
QEMU_EXPLICIT=0
if [[ -v QEMU_BIN ]]; then
    QEMU_EXPLICIT=1
fi
EFI_FW_RAW=$(env_or_default EFI_FW "$DEFAULT_EFI_FW")

validate_timeout "$BOOT_TIMEOUT"
case "$SKIP_INJECT" in
    0|1) ;;
    *) die_config "SKIP_INJECT must be 0 or 1" ;;
esac
validate_path_text "OHOS_ROOT" "$OHOS_ROOT_RAW"
if [[ $OUT_DIR_EXPLICIT -eq 1 ]]; then
    validate_path_text "OUT_DIR" "$OUT_DIR_RAW"
fi
validate_path_text "QEMU_BIN" "$QEMU_BIN_RAW"
validate_path_text "EFI_FW" "$EFI_FW_RAW"

require_cmd mktemp cp debugfs timeout grep sed realpath stat rm

resolve_existing_dir "OHOS_ROOT" "$OHOS_ROOT_RAW"
OHOS_ROOT=$RESOLVED_PATH
if [[ ! -r $OHOS_ROOT || ! -x $OHOS_ROOT ]]; then
    die_runtime "OHOS_ROOT is not readable: $OHOS_ROOT"
fi

resolve_existing_dir "OHOS_ROOT/out" "$OHOS_ROOT/out"
WORK_PARENT=$RESOLVED_PATH

if [[ $OUT_DIR_EXPLICIT -eq 0 ]]; then
    OUT_DIR_RAW="$OHOS_ROOT/out/qemu-loongarch64-linux"
fi
resolve_existing_dir "OUT_DIR" "$OUT_DIR_RAW"
OUT_DIR=$RESOLVED_PATH
if [[ ! -r $OUT_DIR || ! -x $OUT_DIR ]]; then
    die_runtime "OUT_DIR is not readable: $OUT_DIR"
fi

resolve_existing_dir "IMG_DIR" "$OUT_DIR/packages/phone/images"
IMG_DIR=$RESOLVED_PATH
if [[ ! -r $IMG_DIR || ! -x $IMG_DIR ]]; then
    die_runtime "IMG_DIR is not readable: $IMG_DIR"
fi

if [[ $QEMU_EXPLICIT -eq 1 ]]; then
    QEMU_BIN=$(realpath -m -s -- "$QEMU_BIN_RAW") || die_runtime "cannot resolve QEMU_BIN: $QEMU_BIN_RAW"
    if [[ ! -f $QEMU_BIN || ! -x $QEMU_BIN ]]; then
        die_config "QEMU_BIN is not an executable regular file: $QEMU_BIN_RAW"
    fi
else
    if [[ -f $DEFAULT_QEMU_BIN && -x $DEFAULT_QEMU_BIN ]]; then
        QEMU_BIN=$(realpath -m -s -- "$DEFAULT_QEMU_BIN") || die_runtime "cannot resolve QEMU_BIN: $DEFAULT_QEMU_BIN"
    else
        QEMU_BIN=$(type -P qemu-system-loongarch64 || true)
        if [[ -z $QEMU_BIN ]]; then
            die_runtime "missing QEMU_BIN: $DEFAULT_QEMU_BIN (and qemu-system-loongarch64 not in PATH)"
        fi
        if [[ ! -f $QEMU_BIN || ! -x $QEMU_BIN ]]; then
            die_runtime "qemu-system-loongarch64 is not executable: $QEMU_BIN"
        fi
    fi
fi

EFI_FW=$(realpath -m -s -- "$EFI_FW_RAW") || die_runtime "cannot resolve EFI_FW: $EFI_FW_RAW"
require_regular_file "EFI_FW" "$EFI_FW"

src=${BASH_SOURCE[0]}
case "$src" in
    */*) src_dir=${src%/*} ;;
    *) src_dir=. ;;
esac
SCRIPT_DIR=$(cd -P -- "$src_dir/.." && pwd) || die_runtime "cannot resolve script directory"
VERIFY_CFG="$SCRIPT_DIR/scripts/loongarch/shuyuan_verify.cfg"
VERIFY_SH="$SCRIPT_DIR/scripts/loongarch/shuyuan_verify.sh"
require_regular_file "VERIFY_CFG" "$VERIFY_CFG"
require_regular_file "VERIFY_SH" "$VERIFY_SH"

for f in system.img vendor.img userdata.img updater.img ramdisk.img vmlinuz.efi; do
    p="$IMG_DIR/$f"
    if [[ -L $p ]]; then
        die_runtime "refusing symlink image: $p"
    fi
    if [[ ! -e $p ]]; then
        die_runtime "missing $p"
    fi
    require_regular_file "image" "$p"
done

RUST_STD="$OHOS_ROOT/prebuilts/rustc/linux-x86_64/current/lib/rustlib/loongarch64-unknown-linux-ohos/lib/libstd-f1636c2f209c4a8e.so"
if [[ $SKIP_INJECT -eq 0 && ( -e $RUST_STD || -L $RUST_STD ) ]]; then
    require_regular_file "Rust std" "$RUST_STD"
fi

umask 077
WORK_DIR=$(mktemp -d "$WORK_PARENT/loong-smoke.XXXXXX") || die_runtime "cannot create work directory under: $WORK_PARENT"
LOG="$WORK_DIR/qemu.log"
SYS_IMG="$WORK_DIR/system.img"
USERDATA_IMG="$WORK_DIR/userdata.img"

cp -- "$IMG_DIR/system.img" "$SYS_IMG" || die_runtime "failed to copy system.img into workspace"
cp -- "$IMG_DIR/userdata.img" "$USERDATA_IMG" || die_runtime "failed to copy userdata.img into workspace"
cp -- "$VERIFY_CFG" "$WORK_DIR/verify.cfg" || die_runtime "failed to copy verify.cfg into workspace"
cp -- "$VERIFY_SH" "$WORK_DIR/verify.sh" || die_runtime "failed to copy verify.sh into workspace"

if [[ $SKIP_INJECT -eq 0 ]]; then
    rc=0
    if debugfs_stat_exists "/system/lib64/libstd-f1636c2f209c4a8e.so" "$SYS_IMG"; then
        rc=0
    else
        rc=$?
    fi
    case "$rc" in
        0)
            ;;
        1)
            if [[ -e $RUST_STD || -L $RUST_STD ]]; then
                printf 'WARN: hash-named Rust std missing, injecting %s\n' "$RUST_STD" >&2
                cp -- "$RUST_STD" "$WORK_DIR/ruststd.so" || die_runtime "failed to copy Rust std into workspace"
                debugfs_inject_file "ruststd.so" "/system/lib64/libstd-f1636c2f209c4a8e.so" "$SYS_IMG" ||
                    die_runtime "failed to inject Rust std into system image"
            fi
            ;;
        *)
            die_runtime "failed to inspect system image for Rust std"
            ;;
    esac
    debugfs_inject_file "verify.cfg" "/etc/init/shuyuan_verify.cfg" "$SYS_IMG" ||
        die_runtime "failed to inject $VERIFY_CFG"
    debugfs_inject_file "verify.sh" "/system/bin/shuyuan_verify.sh" "$SYS_IMG" ||
        die_runtime "failed to inject $VERIFY_SH"
fi

# 清掉 userdata 里上一次运行可能残留的日志，避免 QEMU 没跑起来时旧日志造成假通过。
# debugfs 对“文件不存在/镜像打开失败”很多情况也返回 0，所以每一步都要解析 stderr 并用 stat 复核。
for f in /shuyuan_status.log /shuyuan_demo.log /shuyuan_selinux.log; do
    clear_userdata_log "$f" || die_runtime "failed to clear stale log $f from userdata copy"
done

set +e
timeout "${BOOT_TIMEOUT}s" "$QEMU_BIN" -M virt -smp 4 -m 1024 -nographic -no-reboot \
    -cpu la464-loongarch-cpu \
    -drive if=none,file="$IMG_DIR/updater.img",format=raw,id=updater \
    -device virtio-blk-pci,drive=updater \
    -drive if=none,file="$SYS_IMG",format=raw,id=system \
    -device virtio-blk-pci,drive=system \
    -drive if=none,file="$IMG_DIR/vendor.img",format=raw,id=vendor \
    -device virtio-blk-pci,drive=vendor \
    -drive if=none,file="$USERDATA_IMG",format=raw,id=userdata \
    -device virtio-blk-pci,drive=userdata \
    -kernel "$IMG_DIR/vmlinuz.efi" -initrd "$IMG_DIR/ramdisk.img" \
    -bios "$EFI_FW" \
    -chardev stdio,id=char0,mux=on,signal=off \
    -serial chardev:char0 -mon chardev:char0 \
    -append "console=ttyS0,115200 init=/bin/init hardware=qemu.loongarch64.linux default_boot_device=a003e00.virtio_mmio root=/dev/ram0 rw ohos.required_mount.system=/dev/block/vdb@/usr@ext4@ro,barrier=1@wait,required ohos.required_mount.vendor=/dev/block/vdc@/vendor@ext4@ro,barrier=1@wait,required sn=0023456789" \
    > "$LOG" 2>&1
RC=$?
set -e

if [[ $RC -ne 0 && $RC -ne 124 ]]; then
    printf 'FAIL: QEMU/timeout exited unexpectedly with %s\n' "$RC" >&2
    printf 'QEMU exit: %s (124 = timeout, expected)\n' "$RC"
    printf 'Evidence: %s\n' "$WORK_DIR"
    printf 'SMOKE FAILED\n' >&2
    exit 1
fi

debugfs_extract_file "/shuyuan_status.log" "$WORK_DIR/status.log" "$USERDATA_IMG" ||
    die_runtime "failed to read /shuyuan_status.log from userdata copy"
debugfs_extract_file "/shuyuan_demo.log" "$WORK_DIR/demo.log" "$USERDATA_IMG" ||
    die_runtime "failed to read /shuyuan_demo.log from userdata copy"
debugfs_extract_file "/shuyuan_selinux.log" "$WORK_DIR/selinux.log" "$USERDATA_IMG" ||
    die_runtime "failed to read /shuyuan_selinux.log from userdata copy"

if [[ -s "$WORK_DIR/selinux.log" ]]; then
    printf '%s\n' '--- SELinux 观测（不参与通过/失败判定）'
    sed 's/^/     /' "$WORK_DIR/selinux.log"
fi

fail=0
if [[ $SKIP_INJECT -eq 1 ]]; then
    # enforcing 判定模式：镜像里预置了原生验证客户端，没有 shell 也没有 /data 日志，
    # 判定改看内核日志——策略加载、五层注册、两个客户端的退出码。
    printf '%s\n' '--- enforcing 判定（按内核日志，不读 /data 日志）'
    if grep -q "load_policy success" "$LOG"; then
        printf 'OK   policy load_policy success\n'
    else
        printf 'FAIL policy 未加载\n'
        fail=1
    fi
    # 判据只取两条硬信号：策略加载成功 + 两个原生客户端退出码为 0。
    # `insert SA` 只作参考——SAMGR 的串口打点通道偶发整体静默（同一镜像换轮次就没了），
    # 拿它当判据会出假失败；客户端 exit 0 本身已证明五层可查、跨 SA 可调。
    for id in 9901 9902 9903 9904 9905; do
        if grep -q "insert SA:$id" "$LOG"; then
            printf 'INFO SAMgr insert SA:%s\n' "$id"
        else
            printf 'INFO SAMgr insert SA:%s 未打点（通道静默，不影响判定）\n' "$id"
        fi
    done
    for svc in shuyuan_status_native shuyuan_demo_native shuyuan_guard_native; do
        if grep -Eq "Child process ${svc}\\(pid [0-9]+\\) exit with code : 0([^0-9]|$)" "$LOG"; then
            printf 'OK   %s exit code 0\n' "$svc"
        else
            printf 'FAIL %s exit code（期望 0）\n' "$svc"
            fail=1
        fi
    done
    avc_count=$(grep -ac -- 'avc:' "$LOG" 2>/dev/null || true)
    printf 'avc 条数: %s\n' "${avc_count:-0}"
else
    for id in 9901 9902 9903 9904 9905; do
        if grep -Eq "Publish SA:${id} result:0([^0-9]|$)" "$LOG"; then
            printf 'OK   Publish SA:%s result:0\n' "$id"
        elif grep -Eq "sa=${id} .*present=1 ready=1 ret=0([^0-9]|$)" "$WORK_DIR/status.log"; then
            # 启用 SELinux 后 SA 的 stdout 不再进内核日志；SAMgr 查询 present=1 才是发布成功的硬证据
            printf 'OK   Publish SA:%s（日志缺失，SAMgr 查询 present=1）\n' "$id"
        else
            printf 'FAIL Publish SA:%s\n' "$id"
            fail=1
        fi
        if grep -Eq "sa=${id} .*present=1 ready=1 ret=0([^0-9]|$)" "$WORK_DIR/status.log"; then
            printf 'OK   status SA:%s present=1 ready=1 ret=0\n' "$id"
        else
            printf 'FAIL status SA:%s\n' "$id"
            fail=1
        fi
    done
    if grep -q "summary=5/5 ready" "$WORK_DIR/status.log" &&
        grep -Eq "status_rc=0([^0-9]|$)" "$WORK_DIR/status.log"; then
        printf 'OK   shuyuan_status summary=5/5 ready\n'
    else
        printf 'FAIL shuyuan_status\n'
        fail=1
    fi

    check_demo_marker() {
        local label=$1 pattern=$2
        if grep -Eq "$pattern" "$WORK_DIR/demo.log"; then
            printf 'OK   demo %s\n' "$label"
        else
            printf 'FAIL demo %s\n' "$label"
            fail=1
        fi
    }
    check_demo_marker "authorize verdict=0" "authorize verdict=0([^0-9]|$)"
    check_demo_marker "collab dispatched: C-" "collab dispatched: C-"
    check_demo_marker "task closed, final=done" "task closed, final=done"
    check_demo_marker "status=done final=done" "status=done final=done"
    check_demo_marker "demo_rc=0" "demo_rc=0([^0-9]|$)"
fi

printf 'QEMU exit: %s (124 = timeout, expected)\n' "$RC"
printf 'Evidence: %s\n' "$WORK_DIR"
if [[ $fail -ne 0 ]]; then
    printf 'SMOKE FAILED\n'
    exit 1
fi
if [[ $SKIP_INJECT -eq 1 ]]; then
    printf 'SMOKE OK (enforcing)\n'
else
    printf 'SMOKE OK\n'
fi