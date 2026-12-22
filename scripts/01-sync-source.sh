#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 阶段零 · 同步龙芯 LoongArch 版 OpenHarmony 源码
# 使用说明：./01-sync-source.sh [源码目录]
# 说明：manifest 与产品名来自公开移植组织 openharmony-loongarch（Gitee，ohos-main 分支）。
set -euo pipefail

if [[ $# -gt 1 ]]; then
    echo "usage: 01-sync-source.sh [源码目录]" >&2
    exit 2
fi
if [[ $# -eq 0 ]]; then
    RAW_WORKDIR="openharmony_loongarch"
else
    RAW_WORKDIR="$1"
fi
if [[ -z "$RAW_WORKDIR" ]]; then
    echo "ERROR: 源码目录不能为空" >&2
    exit 2
fi
case "$RAW_WORKDIR" in
    -*) echo "ERROR: 源码目录不能以 - 开头: $RAW_WORKDIR" >&2; exit 2 ;;
    *$'\n'*|*$'\r'*) echo "ERROR: 源码目录不得包含换行: $RAW_WORKDIR" >&2; exit 2 ;;
esac

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
LOONGARCH_DIR="$SCRIPT_DIR/loongarch"
if [[ -L "$LOONGARCH_DIR" ]]; then
    fail "scripts/loongarch 是符号链接，拒绝执行外部校验脚本: $LOONGARCH_DIR"
fi
CHECK_BOOTPIC="$LOONGARCH_DIR/check-bootpic.sh"
if [[ -L "$CHECK_BOOTPIC" ]]; then
    fail "check-bootpic.sh 是符号链接，拒绝执行: $CHECK_BOOTPIC"
fi
if [[ ! -f "$CHECK_BOOTPIC" ]]; then
    fail "未找到 scripts/loongarch/check-bootpic.sh，拒绝跳过 bootpic LFS 校验"
fi

path_within() {
    local child_resolved parent_resolved
    child_resolved="$(realpath -e -- "$1" 2>/dev/null)" || return 1
    parent_resolved="$(realpath -e -- "$2" 2>/dev/null)" || return 1
    [[ "$child_resolved" == "$parent_resolved" || "$child_resolved" == "$parent_resolved/"* ]]
}

if [[ -L "$RAW_WORKDIR" ]]; then
    fail "源码目录是符号链接，拒绝写入: $RAW_WORKDIR"
fi
command -v realpath >/dev/null 2>&1 || fail "缺少 realpath"
CLEAN_WORKDIR="$(realpath -m -s -- "$RAW_WORKDIR")" || fail "无法解析源码目录路径: $RAW_WORKDIR"
if [[ -L "$CLEAN_WORKDIR" ]]; then
    fail "源码目录是符号链接，拒绝写入: $RAW_WORKDIR"
fi
if [[ -e "$CLEAN_WORKDIR" && ! -d "$CLEAN_WORKDIR" ]]; then
    fail "源码路径存在但不是目录: $RAW_WORKDIR"
fi
mkdir -p -- "$CLEAN_WORKDIR"
WORKDIR="$(cd -- "$CLEAN_WORKDIR" && pwd -P)"
cd -- "$WORKDIR"

TMP_REPO=""
cleanup() {
    if [[ -n "$TMP_REPO" ]]; then rm -f -- "$TMP_REPO"; fi
}
trap cleanup EXIT

# repo 工具优先使用系统安装版；若无则从 Gitee 取（先写临时文件、校验非空且为脚本，
# 再原子替换，避免 HTTP 错误页/空文件被 chmod +x 后当 repo 假成功）。
if ! command -v repo >/dev/null 2>&1; then
    command -v curl >/dev/null 2>&1 || fail "缺少 curl，无法下载 repo 工具"
    [[ -n "${HOME:-}" ]] || fail "HOME 为空，无法安装 repo 工具"
    case "$HOME" in
        /*) ;;
        *) fail "HOME 必须是绝对路径: $HOME" ;;
    esac
    if [[ "$HOME" == "/" ]]; then
        fail "HOME 不能是根目录: /"
    fi
    case "$HOME" in
        *$'\n'*|*$'\r'*) fail "HOME 不得包含换行: $HOME" ;;
    esac
    if [[ -L "$HOME/bin" ]]; then
        fail "HOME/bin 是符号链接，拒绝写入: $HOME/bin"
    fi
    if [[ -e "$HOME/bin" && ! -d "$HOME/bin" ]]; then
        fail "HOME/bin 存在但不是目录: $HOME/bin"
    fi
    mkdir -p -- "$HOME/bin"
    TMP_REPO="$(mktemp "$HOME/bin/.repo.tmp.XXXXXX")" || fail "无法在 $HOME/bin 创建临时文件"
    if ! curl -fsSL -o "$TMP_REPO" "https://gitee.com/oschina/repo/raw/main/repo"; then
        fail "下载 repo 工具失败（curl 非零或 HTTP 错误）"
    fi
    [[ -s "$TMP_REPO" ]] || fail "下载的 repo 工具为空，拒绝安装"
    IFS= read -r REPO_FIRST_LINE < "$TMP_REPO" || true
    if [[ "$REPO_FIRST_LINE" != '#!'* ]]; then
        fail "下载的 repo 工具不是有效脚本（缺少 #! 解释器行），拒绝安装"
    fi
    chmod 0755 -- "$TMP_REPO" || fail "无法设置 repo 工具可执行权限"
    TARGET_REPO="$HOME/bin/repo"
    if [[ -L "$TARGET_REPO" ]]; then
        fail "目标 repo 是符号链接，拒绝覆盖: $TARGET_REPO"
    fi
    if [[ -e "$TARGET_REPO" && ! -f "$TARGET_REPO" ]]; then
        fail "目标 repo 存在但不是普通文件: $TARGET_REPO"
    fi
    sync -- "$TMP_REPO" || fail "刷写 repo 临时文件失败"
    mv -f -T -- "$TMP_REPO" "$TARGET_REPO" || fail "安装 repo 工具失败: $TARGET_REPO"
    TMP_REPO=""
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
if [[ -L "$BOOTPIC_REPO" ]]; then
    fail "bootpic 仓库目录是符号链接，拒绝写入: $BOOTPIC_REPO"
fi
if [[ -e "$BOOTPIC_REPO" && ! -d "$BOOTPIC_REPO" ]]; then
    fail "bootpic 仓库路径存在但不是目录: $BOOTPIC_REPO"
fi
if [[ -d "$BOOTPIC_REPO" ]] && ! path_within "$BOOTPIC_REPO" "$WORKDIR"; then
    fail "bootpic 仓库目录越出源码目录（祖先路径可能是符号链接）: $BOOTPIC_REPO"
fi
GIT_ENTRY="$BOOTPIC_REPO/.git"
if [[ -e "$GIT_ENTRY" ]]; then
    if [[ -L "$GIT_ENTRY" || -d "$GIT_ENTRY" ]]; then
        if ! path_within "$GIT_ENTRY" "$WORKDIR"; then
            fail "bootpic 仓库 .git 指向源码目录之外，拒绝执行 git lfs pull: $GIT_ENTRY"
        fi
    elif [[ -f "$GIT_ENTRY" ]]; then
        IFS= read -r GITDIR_LINE < "$GIT_ENTRY" || true
        case "$GITDIR_LINE" in
            "gitdir: "*) GITDIR_RAW="${GITDIR_LINE#gitdir: }" ;;
            *) fail "bootpic 仓库 .git 文件格式无法识别，拒绝执行 git lfs pull: $GIT_ENTRY" ;;
        esac
        case "$GITDIR_RAW" in
            /*) GITDIR_PATH="$GITDIR_RAW" ;;
            *) GITDIR_PATH="$BOOTPIC_REPO/$GITDIR_RAW" ;;
        esac
        if ! path_within "$GITDIR_PATH" "$WORKDIR"; then
            fail "bootpic 仓库 .git 文件指向源码目录之外，拒绝执行 git lfs pull: $GITDIR_PATH"
        fi
    else
        fail "bootpic 仓库 .git 不是普通文件或目录，拒绝执行 git lfs pull: $GIT_ENTRY"
    fi
    (cd -- "$BOOTPIC_REPO" && git lfs pull)
fi
bash "$CHECK_BOOTPIC" "$PWD"

# 预编译二进制（SDK / 工具链）下载。
if [[ -L "./build" ]]; then
    fail "build 是符号链接，拒绝执行: ./build"
fi
if [[ -e "./build" && ! -d "./build" ]]; then
    fail "build 存在但不是目录: ./build"
fi
if [[ -d "./build" ]] && ! path_within "./build" "$WORKDIR"; then
    fail "build 目录越出源码目录（祖先路径可能是符号链接）: ./build"
fi
if [[ -L "./build/prebuilts_download.sh" ]]; then
    fail "build/prebuilts_download.sh 是符号链接，拒绝执行"
fi
if [[ -e "./build/prebuilts_download.sh" ]]; then
    if [[ ! -f "./build/prebuilts_download.sh" ]]; then
        fail "build/prebuilts_download.sh 存在但不是普通文件"
    fi
    if ! path_within "./build/prebuilts_download.sh" "$WORKDIR"; then
        fail "build/prebuilts_download.sh 越出源码目录，拒绝执行"
    fi
    if [[ ! -x "./build/prebuilts_download.sh" ]]; then
        fail "build/prebuilts_download.sh 不可执行"
    fi
    ./build/prebuilts_download.sh
else
    echo "[warn] 未找到 build/prebuilts_download.sh，请在源码树内确认预编译下载方式。"
fi

echo "[done] 源码同步完成，目录：$WORKDIR"