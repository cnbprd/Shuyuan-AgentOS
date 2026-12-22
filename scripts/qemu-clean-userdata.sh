#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 生成一份“无测试残留”的 QEMU userdata 副本。
#
# 背景：`userdata_CR15_clean0.img` 仍含旧探针写的
#   /qemu_wal_probe.marker
#   /qemu_resource_wal_probe.marker
#   /shuyuan/closure.wal
#   /shuyuan/resource.wal
# 直接复用会让 `shuyuan_closure_typed_test` 进入“第二次启动”分支，报 exit 32。
#
# 2026-12-14 补：探针日志是**追加写**（`fopen(..., "a")`），基版里残留的
# `shuyuan_cross_owner_probe.log` / `shuyuan_v2_probe.log` 等会把上一轮（甚至
# 上一台机器）的记录和本轮混在同一份文件里，读日志时无法判断哪条属于本次运行，
# 还可能出现上一轮的 `FAIL` 被当成本轮结果。所以一并清掉探针日志与握手标记。
# 只删测试产物，不动 service / access_token / samgr 等产品数据。
#
# 用法：scripts/qemu-clean-userdata.sh <base.img> <out.img>
# 输出先写同目录临时镜像：确认是 debugfs 可读的 ext2/3/4 镜像、逐项回读确认清理
# 路径已消失、e2fsck -fy 通过后才原子替换目标；失败保留旧输出并清理临时文件。

set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "usage: qemu-clean-userdata.sh <base.img> <out.img>" >&2
    exit 2
fi
BASE_IMG="$1"
OUT_IMG="$2"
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
    if [[ -n "$TMP_OUT" ]]; then rm -f -- "$TMP_OUT"; fi
}
trap cleanup EXIT

[[ -n "$BASE_IMG" ]] || arg_fail "base.img 不能为空"
[[ -n "$OUT_IMG" ]] || arg_fail "out.img 不能为空"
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

base_default_mode() {
    local u bm
    u="$(umask)"
    bm="$(stat -c '%a' -- "$BASE_IMG_ABS")"
    printf '%o\n' $(( 8#$bm & ~(8#$u) ))
}

TMP_OUT="$(mktemp "$OUT_DIR/.${OUT_BASE}.tmp.XXXXXX")" || fail "无法在输出目录创建临时镜像: $OUT_DIR"
cp -- "$BASE_IMG_ABS" "$TMP_OUT" || fail "复制基础镜像失败: $BASE_IMG_ABS"
if [[ -f "$OUT_IMG" && ! -L "$OUT_IMG" ]]; then
    chmod --reference="$OUT_IMG" -- "$TMP_OUT" 2>/dev/null || chmod "$(stat -c '%a' -- "$OUT_IMG")" -- "$TMP_OUT"
else
    chmod "$(base_default_mode)" -- "$TMP_OUT"
fi

# 先确认镜像能被 debugfs 识别为 ext2/3/4；F2FS 等文件系统会被 debugfs 直接拒绝，
# 旧版把 rm/e2fsck 失败全部 || true 吞掉后仍 rc0 报 clean，属于典型假成功。
ROOT_STAT="$(LC_ALL=C debugfs -R "stat /" "$TMP_OUT" 2>/dev/null || true)"
if ! grep -q '^Inode:' <<<"$ROOT_STAT"; then
    fail "输入镜像不是 debugfs 可读取的 ext2/3/4 文件系统（可能是 f2fs 或损坏镜像）: $BASE_IMG_ABS"
fi

for path in \
    /qemu_wal_probe.marker \
    /qemu_resource_wal_probe.marker \
    /shuyuan/closure.wal \
    /shuyuan/resource.wal \
    /shuyuan/baigong/baigong.log \
    /shuyuan_cross_diag.log \
    /shuyuan_cross_owner_probe.log \
    /shuyuan_v2_probe.log \
    /shuyuan_v2_approver.log \
    /shuyuan_approval_ids.txt \
    /shuyuan_approval_ok.txt \
    /shuyuan_structured_request.log \
    /shuyuan_structured_approve.log \
    /shuyuan_structured_consume.log \
    /shuyuan_structured_approval.txt \
    /shuyuan_structured_approval_ok.txt \
    /shuyuan_owner_root.log \
    /shuyuan_owner_system.log \
    /shuyuan_demo.log \
    /shuyuan_demo_task.txt \
    /shuyuan_demo_done.txt \
    /shuyuan_demo_close_probe.txt \
    /shuyuan_wg3d_smoke.log \
    /local/tmp/shuyuan_guard_task.txt \
    /local/tmp/shuyuan_root_task.txt \
    /local/tmp/shuyuan_root_task_stdout.log \
    /local/tmp/shuyuan_cross_owner.log \
    /local/tmp/shuyuan_guard.log \
    /local/tmp/shuyuan_approver.log \
    /local/tmp/shuyuan_approver_stdout.log \
    /local/tmp/shuyuan_v2_approver_stdout.log
do
    before="$(LC_ALL=C debugfs -R "stat ${path}" "$TMP_OUT" 2>/dev/null || true)"
    if grep -q '^Inode:' <<<"$before"; then
        if ! debugfs -w -R "rm ${path}" "$TMP_OUT" >/dev/null 2>&1; then
            fail "debugfs rm 失败，清理未完成: ${path}"
        fi
        after="$(LC_ALL=C debugfs -R "stat ${path}" "$TMP_OUT" 2>/dev/null || true)"
        if grep -q '^Inode:' <<<"$after"; then
            fail "清理路径在 rm 后仍存在: ${path}"
        fi
    fi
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

echo "clean userdata: $OUT_IMG"
sha256sum -- "$OUT_IMG"