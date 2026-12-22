#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 把本轮构建产物注入 QEMU system 镜像，产出可启动的验收镜像。
#
# 为什么要有这个脚本：`debugfs -R "write <src> <dst>"` 的源路径一旦含空格，
# 参数会在空格处被截断、**静默失败**（不报错、不写入），事后只能靠“设备上跑出
# 旧行为”才发现。本脚本一律先把产物复制到无空格临时目录，写完再用 `stat` 逐个
# 回读大小做断言，绝不相信“命令返回 0 就当写进去了”。
#
# 用法：scripts/qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]
# 输出先写同目录临时镜像，全部注入/权限回读/e2fsck 通过后才原子替换目标；
# 拒绝输入/产物/输出符号链接、空产物与非普通输出，失败保留旧输出并清理临时文件。

set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo "usage: qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]" >&2
    exit 2
fi
BASE_IMG="$1"
OUT_IMG="$2"
BUILD_DIR="${3:-/root/oh/out/qemu-x86_64-linux}"
STAGE_DIR=""
TMP_OUT=""

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

arg_fail() {
    echo "FAIL: $*" >&2
    exit 2
}

cleanup() {
    if [[ -n "$STAGE_DIR" ]]; then rm -rf -- "$STAGE_DIR"; fi
    if [[ -n "$TMP_OUT" ]]; then rm -f -- "$TMP_OUT"; fi
}
trap cleanup EXIT

[[ -n "$BASE_IMG" ]] || arg_fail "base-system.img 不能为空"
[[ -n "$OUT_IMG" ]] || arg_fail "out-system.img 不能为空"
[[ -n "$BUILD_DIR" ]] || arg_fail "build-dir 不能为空"
if [[ -L "$BASE_IMG" ]]; then fail "输入镜像是符号链接，拒绝处理: $BASE_IMG"; fi
[[ -e "$BASE_IMG" ]] || fail "输入镜像不存在: $BASE_IMG"
[[ -f "$BASE_IMG" ]] || fail "输入镜像不是普通文件: $BASE_IMG"
[[ -s "$BASE_IMG" ]] || fail "输入镜像为空: $BASE_IMG"
BASE_DIR="$(cd "$(dirname -- "$BASE_IMG")" 2>/dev/null && pwd -P)" || fail "无法解析输入镜像目录: $BASE_IMG"
BASE_IMG_ABS="$BASE_DIR/$(basename -- "$BASE_IMG")"

OUT_DIR="$(cd "$(dirname -- "$OUT_IMG")" 2>/dev/null && pwd -P)" || arg_fail "输出目录不存在或不是目录: $(dirname -- "$OUT_IMG")"
OUT_BASE="$(basename -- "$OUT_IMG")"
case "$OUT_BASE" in
    ""|"."|"..") arg_fail "输出文件名非法: $OUT_IMG" ;;
    *$'\n'*|*$'\r'*) arg_fail "输出文件名不得包含换行: $OUT_IMG" ;;
esac
OUT_IMG="$OUT_DIR/$OUT_BASE"
if [[ -L "$OUT_IMG" ]]; then fail "输出路径是符号链接，拒绝写入: $OUT_IMG"; fi
if [[ -e "$OUT_IMG" && ! -f "$OUT_IMG" ]]; then fail "输出路径存在但不是普通文件: $OUT_IMG"; fi
if [[ "$OUT_IMG" == "$BASE_IMG_ABS" ]]; then fail "输出路径与输入镜像相同: $OUT_IMG"; fi
if [[ -e "$OUT_IMG" && "$OUT_IMG" -ef "$BASE_IMG_ABS" ]]; then fail "输出路径与输入镜像是同一文件: $OUT_IMG"; fi

command -v debugfs >/dev/null 2>&1 || fail "缺少 debugfs"
command -v e2fsck >/dev/null 2>&1 || fail "缺少 e2fsck"

# 源文件 -> 镜像内路径 -> 八进制权限
ARTIFACTS=(
    "${BUILD_DIR}/shuyuan/lingtai/liblingtai_service.z.so|/system/lib64/liblingtai_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/lingtai/liblingtai_interfaces.z.so|/system/lib64/liblingtai_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/heming/libheming_service.z.so|/system/lib64/libheming_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/heming/libheming_interfaces.z.so|/system/lib64/libheming_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_service.z.so|/system/lib64/libjingzhi_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_interfaces.z.so|/system/lib64/libjingzhi_interfaces.z.so|0100755"
    # CR-025：令终库此前不在注入清单里，设备一直跑基版里的旧服务；
    # 只改源码不换库，任何入参上界都不会生效。服务与接口库必须一起进镜像。
    "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_service.z.so|/system/lib64/liblingzhong_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_interfaces.z.so|/system/lib64/liblingzhong_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_status|/system/bin/shuyuan_status|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_baigong|/system/bin/shuyuan_baigong|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_typed_client|/system/bin/shuyuan_closure_typed_client|0100755"
    # 旧闭环客户端：设备内由 shuyuan_closure_delay.sh 以 exec /system/bin/shuyuan_closure_client 起。
    # 之前漏了这一项，镜像里跑的一直是基版 2026-12-10 的旧二进制，源码改了也看不到效果。
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_client|/system/bin/shuyuan_closure_client|0100755"
    # CR-023：demo 客户端也要进镜像。它是「受害者任务」的属主，guard 的等待与自报
    # 标记都来自它；此前只在基版里冻结了一份，源码改了设备看不到效果。
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_demo_client|/system/bin/shuyuan_demo_client|0100755"
    # CR-024：令终以 root 运行。uid 写在 init cfg 里，只换二进制不会改身份，
    # 必须把 cfg 一起注入；否则镜像里仍是 uid system，收口通知会被灵台新策略拒绝。
    "${BUILD_DIR}/obj/foundation/shuyuan/lingzhong/services/etc/init/lingzhong_service.cfg|/system/etc/init/lingzhong_service.cfg|0100644"
)

# 先完整预检所有产物，任何缺失/符号链接/空文件都在复制基础镜像前失败，
# 不破坏已有输出，也不留下半注入镜像。
for item in "${ARTIFACTS[@]}"; do
    src="${item%%|*}"
    if [[ -L "$src" ]]; then
        fail "artifact 是符号链接，拒绝注入: $src"
    fi
    if [[ ! -e "$src" ]]; then
        echo "FAIL: missing artifact ${src}" >&2
        exit 1
    fi
    if [[ ! -f "$src" ]]; then
        fail "artifact 不是普通文件: $src"
    fi
    if [[ ! -s "$src" ]]; then
        fail "artifact 为空，拒绝注入: $src"
    fi
done

base_default_mode() {
    local u bm
    u="$(umask)"
    bm="$(stat -c '%a' -- "$BASE_IMG_ABS")"
    printf '%o\n' $(( 8#$bm & ~(8#$u) ))
}

STAGE_DIR="$(mktemp -d /tmp/sy_inject.XXXXXX)" || fail "无法创建临时目录"
TMP_OUT="$(mktemp "$OUT_DIR/.${OUT_BASE}.tmp.XXXXXX")" || fail "无法在输出目录创建临时镜像: $OUT_DIR"
cp -- "$BASE_IMG_ABS" "$TMP_OUT" || fail "复制基础镜像失败: $BASE_IMG_ABS"
if [[ -f "$OUT_IMG" && ! -L "$OUT_IMG" ]]; then
    chmod --reference="$OUT_IMG" -- "$TMP_OUT" 2>/dev/null || chmod "$(stat -c '%a' -- "$OUT_IMG")" -- "$TMP_OUT"
else
    chmod "$(base_default_mode)" -- "$TMP_OUT"
fi

idx=0
for item in "${ARTIFACTS[@]}"; do
    src="${item%%|*}"
    rest="${item#*|}"
    dst="${rest%%|*}"
    mode="${rest##*|}"
    idx=$((idx + 1))

    staged="${STAGE_DIR}/a${idx}"
    cp -- "$src" "$staged" || fail "复制 artifact 失败: $src"
    want_size="$(stat -c %s "${staged}")"

    debugfs -w -R "rm ${dst}" "$TMP_OUT" >/dev/null 2>&1 || true
    if ! debugfs -w -R "write ${staged} ${dst}" "$TMP_OUT" >/dev/null 2>&1; then
        echo "FAIL: debugfs write ${dst}" >&2
        exit 1
    fi
    if ! debugfs -w -R "set_inode_field ${dst} mode ${mode}" "$TMP_OUT" >/dev/null 2>&1; then
        echo "FAIL: debugfs set_inode_field ${dst} mode ${mode}" >&2
        exit 1
    fi

    # 权限回读断言：不信 set_inode_field 返回 0，实际读取 inode mode 再比对。
    STAT_OUT="$(LC_ALL=C debugfs -R "stat ${dst}" "$TMP_OUT" 2>/dev/null)" || {
        echo "FAIL: debugfs stat ${dst}" >&2
        exit 1
    }
    if ! grep -Eq 'Type:[[:space:]]*regular' <<<"$STAT_OUT"; then
        echo "FAIL: injected object is not a regular file ${dst}" >&2
        exit 1
    fi
    ACTUAL_MODE="$(printf '%s\n' "$STAT_OUT" | sed -n 's/.*Mode:[[:space:]]*\([0-7][0-7]*\).*/\1/p' | head -n 1)"
    if [[ -z "$ACTUAL_MODE" ]]; then
        echo "FAIL: cannot read inode mode ${dst}" >&2
        exit 1
    fi
    EXPECTED_PERM="$(printf '%o' $(( 8#$mode & 07777 )))"
    ACTUAL_PERM="$(printf '%o' $(( 8#$ACTUAL_MODE & 07777 )))"
    if [[ "$ACTUAL_PERM" != "$EXPECTED_PERM" ]]; then
        echo "FAIL: mode mismatch ${dst}: want ${EXPECTED_PERM}, got ${ACTUAL_PERM}" >&2
        exit 1
    fi

    # 回读断言：把镜像里的文件 dump 出来逐字节比对，不信“命令返回 0 就算写进去了”。
    back="${STAGE_DIR}/back${idx}"
    if ! debugfs -R "dump ${dst} ${back}" "$TMP_OUT" >/dev/null 2>&1; then
        echo "FAIL: debugfs dump ${dst}" >&2
        exit 1
    fi
    if ! cmp -s "${staged}" "${back}"; then
        echo "FAIL: content mismatch ${dst} (want ${want_size} B)" >&2
        exit 1
    fi
    echo "inject OK ${dst} ${want_size} B mode=${mode}"
done

set +e
e2fsck -fy "$TMP_OUT" >/dev/null 2>&1
FSCK_RC=$?
set -e
case "$FSCK_RC" in
    0|1|2) ;;
    *) echo "FAIL: e2fsck -fy failed (rc=${FSCK_RC}) for ${OUT_IMG}" >&2; exit 1 ;;
esac

# 替换前再拒绝一次符号链接/非普通目标（避免检查后目标被换掉）。
[[ ! -L "$OUT_IMG" ]] || fail "输出路径在写入前变成符号链接，拒绝替换: $OUT_IMG"
[[ ! -e "$OUT_IMG" || -f "$OUT_IMG" ]] || fail "输出路径在写入前变成非普通文件，拒绝替换: $OUT_IMG"
sync -- "$TMP_OUT" || fail "刷写临时镜像失败: $TMP_OUT"
mv -f -T -- "$TMP_OUT" "$OUT_IMG" || fail "替换输出镜像失败: $OUT_IMG"
TMP_OUT=""

echo "injected system image: ${OUT_IMG}"
ls -l -- "${OUT_IMG}"
sha256sum -- "${OUT_IMG}"