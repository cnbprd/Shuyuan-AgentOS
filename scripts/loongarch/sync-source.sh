#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 把仓库内 src/foundation/shuyuan 同步进 OpenHarmony 源码树。
#
# 为什么同步后要 touch：rsync -a 保留源文件时间戳，若源文件比 out/ 下的
# 目标文件旧，ninja 会认为无需重编，结果就是“新库配旧对象”的混合镜像——
# 现象是同一份代码时好时坏，极难定位。统一 touch 强制重编受影响目标。
#
# 用法：bash scripts/loongarch/sync-source.sh [OHOS_ROOT]   # 默认 /root/oh
#
# 同步语义是“镜像源目录”：先在目标同级 staging 全量复制、去 CRLF、touch，
# 再整目录原子换入。这样源目录已删除的文件不会在源码树里遗留旧副本，也不会
# 因 rsync 的 size+mtime 快速判断跳过同大小同时间戳但内容已变的文件。

set -euo pipefail

usage() {
    echo "用法：bash scripts/loongarch/sync-source.sh [OHOS_ROOT]" >&2
}

if [ "$#" -gt 1 ]; then
    usage
    echo "错误：参数过多（只接受一个 OHOS_ROOT）。" >&2
    exit 2
fi
if [ "$#" -eq 1 ] && [ -z "$1" ]; then
    usage
    echo "错误：OHOS_ROOT 不能为空；不要依赖空参数回退默认路径。" >&2
    exit 2
fi

OHOS_ROOT="${1:-/root/oh}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)/src/foundation/shuyuan"
DST_DIR="$OHOS_ROOT/foundation/shuyuan"

if [ -L "$DST_DIR" ]; then
    echo "错误：目标目录是符号链接，拒绝写穿：$DST_DIR" >&2
    exit 1
fi
if [ ! -d "$DST_DIR" ]; then
    echo "目标目录不存在：$DST_DIR" >&2
    echo "先确认 OHOS_ROOT 指向已 repo sync 的源码树。" >&2
    exit 1
fi

if ! command -v rsync >/dev/null 2>&1; then
    echo "缺少 rsync，请先 apt install rsync。" >&2
    exit 1
fi

if [ -L "$SRC_DIR" ]; then
    echo "错误：源目录是符号链接，拒绝同步：$SRC_DIR" >&2
    exit 1
fi
if [ ! -d "$SRC_DIR" ]; then
    echo "错误：源目录不存在：$SRC_DIR" >&2
    exit 1
fi
if [ -z "$(find "$SRC_DIR" -type f -print -quit)" ]; then
    echo "错误：源目录没有普通文件，拒绝用空树替换目标：$SRC_DIR" >&2
    exit 1
fi

PARENT="$(dirname "$DST_DIR")"
STAGE="$(mktemp -d "$PARENT/.shuyuan-source.stage.XXXXXX")"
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

# 复制进全新 staging：不存在“目标已有文件”可被 quick-check 跳过，因此能发现
# 同大小同 mtime 的源文件内容变更；源里已删除的文件也不会出现在新树中。
rsync -a --checksum "$SRC_DIR/" "$STAGE/"

# Windows 侧编辑会带 CRLF；.gn / .json / .cfg 对行尾敏感。
find "$STAGE" -type f \( -name '*.cpp' -o -name '*.h' -o -name '*.gn' -o -name '*.gni' \
    -o -name '*.json' -o -name '*.cfg' -o -name '*.rc' \) -exec sed -i 's/\r$//' {} +

# 强制重编：见文件头说明。
find "$STAGE" -type f -exec touch {} +
# mktemp -d 默认 0700；保留原目标目录权限，避免换入后目录权限突变。
chmod --reference="$DST_DIR" "$STAGE"

# 完整 staging 已就绪，再切换目录；切换失败尝试回滚旧目录。
OLD_DIR="$(mktemp -d "$PARENT/.shuyuan-source.old.XXXXXX")"
rmdir "$OLD_DIR"
mv "$DST_DIR" "$OLD_DIR"
if ! mv "$STAGE" "$DST_DIR"; then
    mv "$OLD_DIR" "$DST_DIR" || true
    OLD_DIR=""
    echo "错误：替换目标目录失败：$DST_DIR" >&2
    exit 1
fi
STAGE=""
rm -rf "$OLD_DIR"
OLD_DIR=""

echo "已同步：$SRC_DIR -> $DST_DIR"
echo "已去 CRLF 并 touch，构建会重编受影响目标。"