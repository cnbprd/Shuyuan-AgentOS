#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 把仓库内的五层 SELinux 策略同步进 OpenHarmony 源码树的策略扫描路径。
# 目标契约：base/security/selinux_adapter/sepolicy/ohos_product/shuyuan/
#   system/*.te         五层域与服务标签（含 shuyuan_client 验证客户端域）
#   public/service_contexts  SA ID -> 标签映射
#   public/file_contexts     客户端二进制 -> *_exec 标签
#
# 用法：bash sync-sepolicy.sh <OHOS_ROOT>
# 默认 OHOS_ROOT=/root/oh
set -euo pipefail

ROOT="${1:-/root/oh}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$REPO_DIR/src/foundation/shuyuan/sepolicy"
DST="$ROOT/base/security/selinux_adapter/sepolicy/ohos_product/shuyuan"

if [ ! -d "$ROOT/base/security/selinux_adapter/sepolicy" ]; then
  echo "error: $ROOT 不是 OpenHarmony 源码树（缺少 selinux_adapter）" >&2
  exit 1
fi
if [ ! -d "$SRC/te" ]; then
  echo "error: 仓库内策略目录不存在：$SRC/te" >&2
  exit 1
fi

rm -rf "$DST"
mkdir -p "$DST/system" "$DST/public"

for f in "$SRC"/te/*.te; do
  cp -f "$f" "$DST/system/$(basename "$f")"
done
cp -f "$SRC/service_contexts" "$DST/public/service_contexts"
if [ -f "$SRC/file_contexts" ]; then
  cp -f "$SRC/file_contexts" "$DST/public/file_contexts"
fi

echo "synced to $DST"
find "$DST" -type f | sort
