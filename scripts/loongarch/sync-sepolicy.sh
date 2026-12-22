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

# 先把所有输入校验完，再碰目标目录：旧版先 rm -rf 再 cp，缺 service_contexts
# 或没有 .te 文件时会把已有策略树删掉一半并报错，下一次构建直接缺策略。
shopt -s nullglob
TE_FILES=("$SRC"/te/*.te)
shopt -u nullglob
if [ "${#TE_FILES[@]}" -eq 0 ]; then
  echo "error: 仓库内没有 .te 策略文件：$SRC/te/*.te" >&2
  exit 1
fi
for f in "$SRC/service_contexts" "$SRC/file_contexts"; do
  if [ ! -f "$f" ]; then
    echo "error: 缺少策略文件 $f" >&2
    exit 1
  fi
  if [ ! -s "$f" ]; then
    echo "error: 策略文件为空：$f" >&2
    exit 1
  fi
done
for f in "${TE_FILES[@]}"; do
  if [ ! -f "$f" ]; then
    echo "error: 缺少 .te 策略文件：$f" >&2
    exit 1
  fi
  if [ ! -s "$f" ]; then
    echo "error: .te 策略文件为空：$f" >&2
    exit 1
  fi
done

PARENT="$(dirname "$DST")"
mkdir -p "$PARENT"
STAGE="$(mktemp -d "$PARENT/.shuyuan-sepolicy.stage.XXXXXX")"
OLD_DIR=""
cleanup() {
  if [ -n "${STAGE:-}" ] && [ -e "$STAGE" ]; then
    rm -rf "$STAGE"
  fi
  if [ -n "${OLD_DIR:-}" ] && [ -e "$OLD_DIR" ]; then
    rm -rf "$OLD_DIR"
  fi
}
trap cleanup EXIT

mkdir -p "$STAGE/system" "$STAGE/public"
for f in "${TE_FILES[@]}"; do
  cp -f "$f" "$STAGE/system/$(basename "$f")"
done
cp -f "$SRC/service_contexts" "$STAGE/public/service_contexts"
cp -f "$SRC/file_contexts" "$STAGE/public/file_contexts"

# 先在旁边 staging 完整生成，再替换目标；替换失败尽量回滚旧目录。
if [ -e "$DST" ] || [ -L "$DST" ]; then
  OLD_DIR="$(mktemp -d "$PARENT/.shuyuan-sepolicy.old.XXXXXX")"
  rmdir "$OLD_DIR"
  mv "$DST" "$OLD_DIR"
fi
if ! mv "$STAGE" "$DST"; then
  if [ -n "$OLD_DIR" ] && [ -e "$OLD_DIR" ]; then
    mv "$OLD_DIR" "$DST" || true
    OLD_DIR=""
  fi
  echo "error: 替换目标策略目录失败：$DST" >&2
  exit 1
fi
STAGE=""
if [ -n "$OLD_DIR" ]; then
  rm -rf "$OLD_DIR"
  OLD_DIR=""
fi

echo "synced to $DST"
find "$DST" -type f | sort
