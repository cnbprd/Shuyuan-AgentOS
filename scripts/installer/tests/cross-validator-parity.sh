#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# D1081：五端镜像校验一致性回归（WSL 运行；Windows exe 经 WSL interop 调用）。
#   端点：win(Windows exe --check-image --silent) / py(common/shuyuan-verify-image.py)
#         / pl(common/shuyuan-verify-image.pl) / linux(铸简台 --check-image --image)
#         / macos(铸简台 --check-image)
# 每个 fixture 按 manifest.tsv 的 accept|reject 期望判定：五端退出码必须全部等于期望（accept→0，reject→1）。
# 用法: cross-validator-parity.sh <fixture-dir> <win-exe> [--no-win]
# 退出码: 0 全部一致；1 有分歧；2 参数/环境错误。
set -u
REPO="${REPO:-/mnt/f/ShuyuanAgent OS}"
if [ $# -lt 2 ]; then
  echo "用法: cross-validator-parity.sh <fixture-dir> <win-exe> [--no-win]" >&2
  exit 2
fi
DIR="$1"
EXE="$2"
NO_WIN="${3:-}"
PY="$REPO/scripts/installer/common/shuyuan-verify-image.py"
PL="$REPO/scripts/installer/common/shuyuan-verify-image.pl"
LINUX="$REPO/scripts/installer/linux/shuyuan-usb-maker.sh"
MACOS="$REPO/scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker"
for p in "$DIR/manifest.tsv" "$PY" "$PL" "$LINUX" "$MACOS"; do
  [ -e "$p" ] || { echo "缺少输入: $p" >&2; exit 2; }
done
if [ "$NO_WIN" != "--no-win" ] && [ ! -x "$EXE" ]; then
  echo "Windows exe 不可执行: $EXE" >&2
  exit 2
fi
export LC_ALL=C
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sy_parity.XXXXXX")" || exit 2
trap 'rm -rf "$TMPD"' EXIT
# Windows exe 只认 Windows 路径；对目录做 wslpath -w（目录本身是符号链接时也不解析），
# 再拼文件名，避免 wslpath 解析 fixture 的 symlink 把 40-symlink-valid 变成指向目标。
WIN_DIR="$(wslpath -w "$DIR")" || exit 2

total=0
okc=0
div=0
printf '%-30s %-6s %-4s %-3s %-3s %-5s %-5s %s\n' "fixture" "expect" "win" "py" "pl" "linux" "macos" "status"
while IFS=$'\t' read -r name exp desc; do
  [ -n "$name" ] || continue
  f="$DIR/$name.img"
  if [ "$NO_WIN" = "--no-win" ]; then
    wrc="-"
  else
    fw="$WIN_DIR\\$name.img"
    timeout 120 "$EXE" --check-image "$fw" --silent </dev/null >"$TMPD/w.out" 2>"$TMPD/w.err"
    wrc=$?
  fi
  python3 "$PY" "$f" >"$TMPD/py.out" 2>&1 </dev/null
  prc=$?
  perl "$PL" "$f" >"$TMPD/pl.out" 2>&1 </dev/null
  lrc=$?
  bash "$LINUX" --check-image --image "$f" >"$TMPD/li.out" 2>&1 </dev/null
  nrc=$?
  bash "$MACOS" --check-image "$f" >"$TMPD/ma.out" 2>&1 </dev/null
  mrc=$?
  total=$((total + 1))
  if [ "$exp" = "accept" ]; then want=0; else want=1; fi
  st="OK"
  [ "$prc" = "$want" ] || st="DIVERGE"
  [ "$lrc" = "$want" ] || st="DIVERGE"
  [ "$nrc" = "$want" ] || st="DIVERGE"
  [ "$mrc" = "$want" ] || st="DIVERGE"
  if [ "$NO_WIN" != "--no-win" ] && [ "$wrc" != "$want" ]; then st="DIVERGE"; fi
  if [ "$st" = "OK" ]; then
    okc=$((okc + 1))
  else
    div=$((div + 1))
    printf '  !! %s expect=%s win=%s py=%s pl=%s linux=%s macos=%s\n' "$name" "$exp" "$wrc" "$prc" "$lrc" "$nrc" "$mrc"
  fi
  printf '%-30s %-6s %-4s %-3s %-3s %-5s %-5s %s\n' "$name" "$exp" "$wrc" "$prc" "$lrc" "$nrc" "$mrc" "$st"
done < "$DIR/manifest.tsv"
echo "SUMMARY total=$total ok=$okc diverge=$div"
[ "$div" = "0" ] || exit 1
exit 0