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

set -euo pipefail

BASE_IMG="${1:?usage: qemu-clean-userdata.sh <base.img> <out.img>}"
OUT_IMG="${2:?usage: qemu-clean-userdata.sh <base.img> <out.img>}"

cp "$BASE_IMG" "$OUT_IMG"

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
    debugfs -w -R "rm $path" "$OUT_IMG" >/dev/null 2>&1 || true
done

e2fsck -fy "$OUT_IMG" >/dev/null 2>&1 || true

echo "clean userdata: $OUT_IMG"
sha256sum "$OUT_IMG"
