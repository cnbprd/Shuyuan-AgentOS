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
# 本脚本只删除测试残留，不触碰 service/access_token 等产品数据。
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
    /shuyuan/resource.wal
do
    debugfs -w -R "rm $path" "$OUT_IMG" >/dev/null 2>&1 || true
done

e2fsck -fy "$OUT_IMG" >/dev/null 2>&1 || true

echo "clean userdata: $OUT_IMG"
sha256sum "$OUT_IMG"
