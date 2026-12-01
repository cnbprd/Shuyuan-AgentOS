#!/bin/bash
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

set -e

OHOS_ROOT="${1:-/root/oh}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)/src/foundation/shuyuan"
DST_DIR="$OHOS_ROOT/foundation/shuyuan"

if [ ! -d "$DST_DIR" ]; then
    echo "目标目录不存在：$DST_DIR" >&2
    echo "先确认 OHOS_ROOT 指向已 repo sync 的源码树。" >&2
    exit 1
fi

if ! command -v rsync >/dev/null 2>&1; then
    echo "缺少 rsync，请先 apt install rsync。" >&2
    exit 1
fi

rsync -a "$SRC_DIR/" "$DST_DIR/"

# Windows 侧编辑会带 CRLF；.gn / .json / .cfg 对行尾敏感。
find "$DST_DIR" -type f \( -name '*.cpp' -o -name '*.h' -o -name '*.gn' -o -name '*.gni' \
    -o -name '*.json' -o -name '*.cfg' -o -name '*.rc' \) -exec sed -i 's/\r$//' {} +

# 强制重编：见文件头说明。
find "$DST_DIR" -type f -exec touch {} +

echo "已同步：$SRC_DIR -> $DST_DIR"
echo "已去 CRLF 并 touch，构建会重编受影响目标。"
