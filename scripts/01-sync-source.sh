#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 阶段零 · 同步龙芯 LoongArch 版 OpenHarmony 源码
# 用法：./01-sync-source.sh [源码目录]
# 说明：manifest 与产品名来自公开移植组织 openharmony-loongarch（Gitee，ohos-main 分支）。
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKDIR="${1:-openharmony_loongarch}"
mkdir -p "$WORKDIR"
cd "$WORKDIR"

# repo 工具优先使用系统安装版；若无则从 Gitee 取。
if ! command -v repo >/dev/null 2>&1; then
    mkdir -p "$HOME/bin"
    curl -s https://gitee.com/oschina/repo/raw/main/repo -o "$HOME/bin/repo"
    chmod +x "$HOME/bin/repo"
    export PATH="$HOME/bin:$PATH"
fi

# repo 启动器默认会去 gerrit.googlesource.com 拉取自身源码，国内网络常见 504 Gateway Time-out；
# 显式指定 Gitee 镜像与分支可绕过（2026-11-27 已在云主机实测 init 成功）。
repo init -u https://gitee.com/openharmony-loongarch/manifest.git \
    -b ohos-main -m loongarch.xml --no-repo-verify -v \
    --repo-url=https://gitee.com/oschina/repo.git --repo-rev=main

repo sync -c -j4
repo forall -c 'git lfs pull'

# bootpic.zip 是 LFS 文件；repo forall 可能因网络/endpoint 漏拉，单独再拉一次并验真。
BOOTPIC_REPO="foundation/graphic/graphic_2d"
if [ -e "$BOOTPIC_REPO/.git" ]; then
    (cd "$BOOTPIC_REPO" && git lfs pull)
fi
if [ -f "$SCRIPT_DIR/loongarch/check-bootpic.sh" ]; then
    bash "$SCRIPT_DIR/loongarch/check-bootpic.sh" "$PWD"
else
    echo "[warn] 未找到 scripts/loongarch/check-bootpic.sh，跳过 bootpic LFS 校验"
fi

# 预编译二进制（SDK / 工具链）下载。
if [ -f "./build/prebuilts_download.sh" ]; then
    ./build/prebuilts_download.sh
else
    echo "[warn] 未找到 build/prebuilts_download.sh，请在源码树内确认预编译下载方式。"
fi

echo "[done] 源码同步完成，目录：$WORKDIR"
