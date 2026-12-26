#!/usr/bin/env bash
# 枢元 OS 安装 U 盘制作工具 · 发布一致性校验器（只读，不改任何文件）
#
# 用法：
#   bash scripts/installer/check-usb-maker-release.sh             # 离线校验（文件 / SHA256SUMS / .sha256 / README 三方一致）
#   bash scripts/installer/check-usb-maker-release.sh --online    # 追加校验 GitHub Release 附件 digest 与 Latest 标记（需已登录 gh；可用 GH_BIN 指定 gh 路径）
#
# 退出码：0 = 全部通过；1 = 存在不一致；2 = 参数错误
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
D="$ROOT/downloads/usb-maker"
REPO_SLUG="cnbprd/Shuyuan-AgentOS"
REL_TAG="usb-maker-v2.3.1"
GH_BIN="${GH_BIN:-gh}"
ONLINE=0

for a in "$@"; do
  case "$a" in
    --online) ONLINE=1 ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '[ OK ] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1"; }

# 期望的下载物（顺序固定，输出可复现）
ARTIFACTS=(
  "shuyuan-usb-maker.exe"
  "shuyuan-usb-maker-windows-v2.3.1.exe"
  "run-unblocked.cmd"
  "shuyuan-usb-maker-macos-v2.3.1.zip"
  "shuyuan-usb-maker-linux-v2.3.1.tar.gz"
  "shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap"
)
WIN_STABLE="shuyuan-usb-maker.exe"
WIN_VERSIONED="shuyuan-usb-maker-windows-v2.3.1.exe"

sha_of() { sha256sum "$1" | awk '{print $1}'; }
comma() { printf '%s' "$1" | sed ':a;s/\B[0-9]\{3\}\>/,&/;ta'; }

# 1. 目录与清单存在
if [ -d "$D" ]; then ok "目录存在 downloads/usb-maker/"; else bad "目录缺失 downloads/usb-maker/"; fi
if [ -s "$D/SHA256SUMS" ]; then ok "SHA256SUMS 存在且非空"; else bad "SHA256SUMS 缺失或为空"; fi

# 2. 每个下载物存在且非空
for a in "${ARTIFACTS[@]}"; do
  if [ -s "$D/$a" ]; then ok "下载物存在 $a ($(wc -c < "$D/$a" | tr -d ' ') B)"; else bad "下载物缺失或为空 $a"; fi
done

# 3. SHA256SUMS 逐条校验通过
if (cd "$D" && sha256sum -c SHA256SUMS >/dev/null 2>&1); then
  ok "sha256sum -c SHA256SUMS 全部通过"
else
  bad "sha256sum -c SHA256SUMS 存在不一致"
fi

# 4. SHA256SUMS 名单 == 期望下载物集合（不多不少、无重复）
mapfile -t SUMS_NAMES < <(awk '{print $2}' "$D/SHA256SUMS" 2>/dev/null | sort)
mapfile -t WANT_NAMES < <(printf '%s\n' "${ARTIFACTS[@]}" | sort)
if [ "${#SUMS_NAMES[@]}" -eq "${#WANT_NAMES[@]}" ] && [ "${SUMS_NAMES[*]}" = "${WANT_NAMES[*]}" ]; then
  ok "SHA256SUMS 名单与期望下载物一致（${#WANT_NAMES[@]} 条）"
else
  bad "SHA256SUMS 名单与期望下载物不一致：清单=[${SUMS_NAMES[*]}] 期望=[${WANT_NAMES[*]}]"
fi
DUP=$(awk '{print $2}' "$D/SHA256SUMS" 2>/dev/null | sort | uniq -d | wc -l | tr -d ' ')
if [ "$DUP" = "0" ]; then ok "SHA256SUMS 无重复条目"; else bad "SHA256SUMS 有 $DUP 条重复条目"; fi

# 5. 目录里每个可下载文件都进了 SHA256SUMS（README.md / SHA256SUMS / *.sha256 除外）
UNLISTED=0
for f in "$D"/*; do
  [ -f "$f" ] || continue
  b=$(basename "$f")
  case "$b" in README.md|SHA256SUMS|*.sha256) continue ;; esac
  if ! grep -Fq "  $b" "$D/SHA256SUMS" 2>/dev/null; then UNLISTED=$((UNLISTED + 1)); echo "      未列入 SHA256SUMS: $b"; fi
done
if [ "$UNLISTED" = "0" ]; then ok "目录内全部可下载文件均已列入 SHA256SUMS"; else bad "有 $UNLISTED 个文件未列入 SHA256SUMS"; fi

# 6. 版本化 Windows 文件与稳定别名逐字节一致
if cmp -s "$D/$WIN_STABLE" "$D/$WIN_VERSIONED"; then
  ok "版本化文件与稳定别名逐字节一致（$WIN_VERSIONED == $WIN_STABLE）"
else
  bad "版本化文件与稳定别名不一致（$WIN_VERSIONED != $WIN_STABLE）"
fi

# 7. 同名 .sha256 sidecar 与对应文件一致
for a in "$WIN_STABLE" "$WIN_VERSIONED" "shuyuan-usb-maker-macos-v2.3.1.zip" "shuyuan-usb-maker-linux-v2.3.1.tar.gz" "shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap"; do
  s="$D/$a.sha256"
  if [ ! -s "$s" ]; then bad "sidecar 缺失 $a.sha256"; continue; fi
  WANT=$(sha_of "$D/$a")
  GOT=$(awk 'NR==1{print $1}' "$s" | tr -d '\r')
  if [ "$WANT" = "$GOT" ]; then ok "sidecar 哈希一致 $a.sha256"; else bad "sidecar 哈希不一致 $a.sha256（期望 $WANT 实际 $GOT）"; fi
  if [ "$a" = "$WIN_STABLE" ]; then
    : # 稳定别名沿用历史上清单行只写哈希（66 B 单字段）的格式，不强制带文件名
  else
    if awk 'NR==1{print $2}' "$s" | grep -Fqx "$a"; then ok "sidecar 带文件名 $a.sha256"; else bad "sidecar 未带文件名 $a.sha256"; fi
  fi
done

# 8. README 的 SHA-256 表含每个下载物与 SHA256SUMS 本身的真实哈希
if [ -s "$D/README.md" ]; then
  for a in "${ARTIFACTS[@]}"; do
    if grep -Fq "$(sha_of "$D/$a")" "$D/README.md"; then ok "README 含真实哈希 $a"; else bad "README 未含 $a 的真实哈希"; fi
  done
  if grep -Fq "$(sha_of "$D/SHA256SUMS")" "$D/README.md"; then ok "README 含 SHA256SUMS 本身的真实哈希"; else bad "README 未含 SHA256SUMS 的真实哈希"; fi

  # 9. README 下载表的「版本 / 大小」列与磁盘实际大小一致
  for a in "${ARTIFACTS[@]}"; do
    LINE=$(grep -F "]($a)" "$D/README.md" | head -1)
    if [ -z "$LINE" ]; then bad "README 下载表未链接 $a"; continue; fi
    SZ=$(printf '%s\n' "$LINE" | grep -oE '· [0-9,]+ B' | head -1 | sed 's/^· //; s/ B$//')
    ACT=$(comma "$(wc -c < "$D/$a" | tr -d ' ')")
    if [ -z "$SZ" ]; then
      ok "README 下载表 $a 无大小声明（跳过）"
    elif [ "$SZ" = "$ACT" ]; then
      ok "README 下载表大小一致 $a（$ACT B）"
    else
      bad "README 下载表大小不一致 $a（README $SZ B / 实际 $ACT B）"
    fi
  done

  # 10. README 的 Release 行指向 v2.3.1 tag
  if grep -Fq "releases/tag/$REL_TAG" "$D/README.md"; then ok "README 含 Release 链接 releases/tag/$REL_TAG"; else bad "README 未含 Release 链接 releases/tag/$REL_TAG"; fi
else
  bad "README.md 缺失或为空"
fi

# 11. 在线校验（--online）：Release 存在、标记 Latest、附件 digest 与本地一致
if [ "$ONLINE" = "1" ]; then
  if ! command -v "$GH_BIN" >/dev/null 2>&1; then
    bad "online: gh 不可用（$GH_BIN），跳过线上校验并记失败"
  else
    ASSETS=$("$GH_BIN" release view "$REL_TAG" -R "$REPO_SLUG" --json assets --jq '.assets[] | "\(.name) \(.digest)"' 2>/dev/null)
    if [ -z "$ASSETS" ]; then
      bad "online: gh release view $REL_TAG 失败（Release 不存在或未登录）"
    else
      ok "online: Release $REL_TAG 存在，资产 $(printf '%s\n' "$ASSETS" | wc -l | tr -d ' ') 个"
      REL_ASSETS=("$WIN_VERSIONED" "$WIN_VERSIONED.sha256" "run-unblocked.cmd" "shuyuan-usb-maker-linux-v2.3.1.tar.gz" "shuyuan-usb-maker-linux-v2.3.1.tar.gz.sha256" "shuyuan-usb-maker-macos-v2.3.1.zip" "shuyuan-usb-maker-macos-v2.3.1.zip.sha256" "SHA256SUMS")
      for ra in "${REL_ASSETS[@]}"; do
        WANT=$(sha_of "$D/$ra")
        if printf '%s\n' "$ASSETS" | grep -Fxq "$ra sha256:$WANT"; then
          ok "online: 附件 digest 一致 $ra"
        else
          bad "online: 附件缺失或 digest 不一致 $ra"
        fi
      done
    fi
    LATEST=$("$GH_BIN" api "repos/$REPO_SLUG/releases/latest" --jq .tag_name 2>/dev/null)
    if [ "$LATEST" = "$REL_TAG" ]; then ok "online: $REL_TAG 为 Latest Release"; else bad "online: Latest Release 是 [$LATEST]，不是 $REL_TAG"; fi
    if git -C "$ROOT" ls-remote --tags origin "refs/tags/$REL_TAG" 2>/dev/null | grep -q "refs/tags/$REL_TAG$"; then
      ok "online: 远端存在 tag $REL_TAG"
    else
      bad "online: 远端不存在 tag $REL_TAG"
    fi
  fi
fi

printf '\n'
if [ "$FAIL" = "0" ]; then
  printf 'CHECK_USB_MAKER_RELEASE_OK pass=%d fail=%d online=%d\n' "$PASS" "$FAIL" "$ONLINE"
  exit 0
fi
printf 'CHECK_USB_MAKER_RELEASE_FAIL pass=%d fail=%d online=%d\n' "$PASS" "$FAIL" "$ONLINE"
exit 1