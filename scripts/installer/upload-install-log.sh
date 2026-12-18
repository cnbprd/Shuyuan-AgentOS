#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 把一份安装失败报告包（install-logs/<report-id>/）提交并推送到仓库。
# 这是“安装报错必须上传日志”流程的最后一步；只允许提交 install-logs/ 下的目录。
# 日落条款：本流程只适用于第一版正式版发布前。仓库出现正式版 tag（v[0-9]* 且不带
#   -rc/-dev 等后缀）后默认拒绝提交（exit 3），改为上传到新的日志归集位置（待定）；
#   过渡期确需提交设 SY_LOG_ALLOW_AFTER_RELEASE=1。
# 用法: bash scripts/installer/upload-install-log.sh install-logs/<report-id>
#   环境变量 SY_LOG_NO_PUSH=1 只提交不推送（自测用）。
set -euo pipefail

REPORT_ARG=${1:-}
if [ -z "$REPORT_ARG" ]; then
    echo "usage: upload-install-log.sh <report-dir>" >&2
    exit 2
fi

REPO_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$REPO_ROOT"

# 日落条款：第一版正式版发布后，install-logs/ 入库要求取消。
if [ "${SY_LOG_ALLOW_AFTER_RELEASE:-0}" != "1" ]; then
    RELEASE_TAG=$(git tag -l 'v[0-9]*' | grep -Ev -- '-' | sort -V | tail -n 1 || true)
    if [ -n "$RELEASE_TAG" ]; then
        echo "ERROR: formal release tag '$RELEASE_TAG' exists; uploading to install-logs/ is retired after the first formal release. Use the new log destination (override for transition only: SY_LOG_ALLOW_AFTER_RELEASE=1)." >&2
        exit 3
    fi
fi
echo "NOTE: install-logs/ 是第一版正式版发布前的临时日志库；正式版发布后此入库要求取消，改为新位置上传。"

case "$REPORT_ARG" in
    /*) ABS="$REPORT_ARG" ;;
    *) ABS="$REPO_ROOT/$REPORT_ARG" ;;
esac
[ -d "$ABS" ] || { echo "ERROR: report dir not found: $REPORT_ARG" >&2; exit 2; }
ABS=$(cd "$ABS" && pwd)
case "$ABS" in
    "$REPO_ROOT/install-logs/"*) ;;
    *) echo "ERROR: report must be inside $REPO_ROOT/install-logs" >&2; exit 2 ;;
esac
REL=${ABS#"$REPO_ROOT"/}
NAME=$(basename "$ABS")
[ "$NAME" != "install-logs" ] || { echo "ERROR: refusing to commit install-logs/ root" >&2; exit 2; }

for f in meta.txt install.log dmesg.txt probe.txt; do
    [ -s "$ABS/$f" ] || { echo "ERROR: missing or empty $f in $REL" >&2; exit 1; }
done

SIZE_KB=$(du -sk "$ABS" | cut -f1)
if [ "$SIZE_KB" -gt 20480 ]; then
    echo "ERROR: report is ${SIZE_KB} KiB, limit is 20480 KiB (20 MiB)" >&2
    exit 1
fi

RESULT=$(sed -n 's/^result=//p' "$ABS/meta.txt" | head -1)
REASON=$(sed -n 's/^reason=//p' "$ABS/meta.txt" | head -1 | cut -c1-120)

git add -- "$REL"
if git diff --cached --quiet -- "$REL"; then
    echo "NOTE: $REL already committed; nothing to do"
else
    git commit -m "install-logs: add $NAME (result=${RESULT:-unknown})" \
               -m "reason: ${REASON:-n/a}"
fi

if [ "${SY_LOG_NO_PUSH:-0}" = "1" ]; then
    echo "SY_LOG_COMMIT=$(git rev-parse --short HEAD) (push skipped: SY_LOG_NO_PUSH=1)"
    exit 0
fi

BRANCH=$(git rev-parse --abbrev-ref HEAD)
git push origin "$BRANCH"
echo "SY_LOG_UPLOADED dir=$REL commit=$(git rev-parse --short HEAD) branch=$BRANCH"