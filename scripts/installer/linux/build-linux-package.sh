#!/usr/bin/env bash
# 在 Linux（或 WSL）上构建 Linux 版下载包 tar.gz 到 downloads/usb-maker/。
# 也可在 macOS 上运行（tar 参数兼容）；Windows 上请通过 WSL 运行。
set -euo pipefail

fail() {
  echo "error: $*" >&2
  exit 1
}

arg_fail() {
  echo "usage: build-linux-package.sh [输出目录]" >&2
  echo "error: $*" >&2
  exit 2
}

if [[ $# -gt 1 ]]; then
  arg_fail "最多接受 1 个参数：输出目录"
fi
RAW_OUT=""
if [[ $# -eq 1 ]]; then
  RAW_OUT="$1"
  if [[ -z "$RAW_OUT" ]]; then
    arg_fail "输出目录不能为空"
  fi
  case "$RAW_OUT" in
    -*) arg_fail "输出目录不能以 - 开头: $RAW_OUT" ;;
    *$'\n'*|*$'\r'*) arg_fail "输出目录不得包含换行" ;;
  esac
fi

SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SRC_DIR}/../../.." && pwd -P)"
VERSION="2.1.1"
NAME="shuyuan-usb-maker-linux-v${VERSION}"
command -v realpath >/dev/null 2>&1 || fail "缺少 realpath"
if [[ -n "$RAW_OUT" ]]; then
  RAW_OUT="$(realpath -m -s -- "$RAW_OUT")" || fail "无法解析输出目录路径"
fi
OUT_DIR="${RAW_OUT:-${REPO_ROOT}/downloads/usb-maker}"

SRC_FILES=(
  "${SRC_DIR}/shuyuan-usb-maker.sh"
  "${SRC_DIR}/../common/shuyuan-verify-image.py"
  "${SRC_DIR}/../common/shuyuan-verify-image.pl"
  "${SRC_DIR}/shuyuan-usb-maker.png"
  "${SRC_DIR}/shuyuan-usb-maker.desktop.in"
  "${SRC_DIR}/install-linux.sh"
  "${SRC_DIR}/README.md"
)

for f in "${SRC_FILES[@]}"; do
  if [[ -L "$f" ]]; then
    fail "输入文件是符号链接，拒绝打包: $f"
  fi
  if [[ ! -e "$f" ]]; then
    fail "缺少输入文件: $f"
  fi
  if [[ ! -f "$f" ]]; then
    fail "输入文件不是普通文件: $f"
  fi
  if [[ ! -s "$f" ]]; then
    fail "输入文件为空: $f"
  fi
done

command -v tar >/dev/null 2>&1 || fail "缺少 tar"
HASH_CMD=""
if command -v sha256sum >/dev/null 2>&1; then
  HASH_CMD="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
  HASH_CMD="shasum"
else
  fail "缺少 sha256sum 或 shasum"
fi

MIRROR_DIR="${REPO_ROOT}/release/installer/linux"
MIRROR_DST="${MIRROR_DIR}/${NAME}.tar.gz"
for d in "${REPO_ROOT}/release" "${REPO_ROOT}/release/installer" "${MIRROR_DIR}"; do
  if [[ -L "$d" ]]; then
    fail "release 镜像目录路径包含符号链接，拒绝写入: $d"
  fi
  if [[ -e "$d" && ! -d "$d" ]]; then
    fail "release 镜像目录路径存在但不是目录: $d"
  fi
done
if [[ -L "$MIRROR_DST" ]]; then
  fail "release 镜像目标是符号链接，拒绝覆盖: $MIRROR_DST"
fi
if [[ -e "$MIRROR_DST" && ! -f "$MIRROR_DST" ]]; then
  fail "release 镜像目标存在但不是普通文件: $MIRROR_DST"
fi
for f in "${SRC_FILES[@]}"; do
  if [[ -e "$MIRROR_DST" && "$MIRROR_DST" -ef "$f" ]]; then
    fail "release 镜像目标与输入文件是同一文件，拒绝覆盖: $MIRROR_DST"
  fi
done

if [[ -L "$OUT_DIR" ]]; then
  arg_fail "输出目录是符号链接，拒绝写入: $OUT_DIR"
fi
if [[ -e "$OUT_DIR" && ! -d "$OUT_DIR" ]]; then
  arg_fail "输出路径存在但不是目录: $OUT_DIR"
fi
mkdir -p -- "$OUT_DIR" || fail "无法创建输出目录: $OUT_DIR"
OUT_DIR="$(cd -- "$OUT_DIR" && pwd -P)"

TARBALL="${OUT_DIR}/${NAME}.tar.gz"
SIDECAR="${TARBALL}.sha256"
for p in "$TARBALL" "$SIDECAR"; do
  if [[ -L "$p" ]]; then
    fail "输出目标是符号链接，拒绝覆盖: $p"
  fi
  if [[ -e "$p" && ! -f "$p" ]]; then
    fail "输出目标存在但不是普通文件: $p"
  fi
done
for p in "$TARBALL" "$SIDECAR"; do
  for f in "${SRC_FILES[@]}"; do
    if [[ -e "$p" && "$p" -ef "$f" ]]; then
      fail "输出目标与输入文件是同一文件，拒绝覆盖: $p"
    fi
  done
done

STAGE=""
OUT_TMP=""
SHA_TMP=""
MIRROR_TMP=""
cleanup() {
  if [[ -n "$STAGE" ]]; then rm -rf -- "$STAGE"; fi
  if [[ -n "$OUT_TMP" ]]; then rm -f -- "$OUT_TMP"; fi
  if [[ -n "$SHA_TMP" ]]; then rm -f -- "$SHA_TMP"; fi
  if [[ -n "$MIRROR_TMP" ]]; then rm -f -- "$MIRROR_TMP"; fi
}
trap cleanup EXIT

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/shuyuan-linux-pkg.XXXXXX")" || fail "无法创建临时构建目录"
PKG="${STAGE}/${NAME}"

mkdir -p "${PKG}/shuyuan-usb-maker"
cp -- "${SRC_DIR}/shuyuan-usb-maker.sh" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/../common/shuyuan-verify-image.py" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/../common/shuyuan-verify-image.pl" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/shuyuan-usb-maker.png" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/shuyuan-usb-maker.desktop.in" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/install-linux.sh" "${PKG}/shuyuan-usb-maker/"
cp -- "${SRC_DIR}/README.md" "${PKG}/README.md"
chmod 755 "${PKG}/shuyuan-usb-maker/shuyuan-usb-maker.sh" \
          "${PKG}/shuyuan-usb-maker/install-linux.sh" \
          "${PKG}/shuyuan-usb-maker/shuyuan-verify-image.py" \
          "${PKG}/shuyuan-usb-maker/shuyuan-verify-image.pl"
chmod 644 "${PKG}/shuyuan-usb-maker/shuyuan-usb-maker.png" \
          "${PKG}/shuyuan-usb-maker/shuyuan-usb-maker.desktop.in" \
          "${PKG}/README.md"
# install-linux.sh 期望同目录存在 shuyuan-usb-maker.sh / shuyuan-verify-image.py / png / desktop.in。
# 解压后可直接运行 shuyuan-usb-maker/install-linux.sh；同时把安装脚本放到包根目录方便使用。
cat > "${PKG}/install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "${HERE}/shuyuan-usb-maker/install-linux.sh" "$@"
EOF
chmod 755 "${PKG}/install.sh"

UMASK_NUM="$(umask)"
NEW_MODE="$(printf '%04o' "$((0666 & ~8#${UMASK_NUM}))")"
if [[ -e "$TARBALL" ]]; then
  TAR_MODE="$(stat -c '%a' -- "$TARBALL")"
else
  TAR_MODE="$NEW_MODE"
fi
if [[ -e "$SIDECAR" ]]; then
  SHA_MODE="$(stat -c '%a' -- "$SIDECAR")"
else
  SHA_MODE="$NEW_MODE"
fi

OUT_TMP="$(mktemp "${OUT_DIR}/.${NAME}.tar.gz.tmp.XXXXXX")" || fail "无法在输出目录创建临时包"
SHA_TMP="$(mktemp "${OUT_DIR}/.${NAME}.tar.gz.sha256.tmp.XXXXXX")" || fail "无法在输出目录创建临时校验文件"
chmod "$TAR_MODE" -- "$OUT_TMP" || fail "无法设置临时包权限"
chmod "$SHA_MODE" -- "$SHA_TMP" || fail "无法设置临时校验文件权限"

if ! tar -C "${STAGE}" --owner=0 --group=0 -czf "$OUT_TMP" "${NAME}"; then
  fail "打包失败，保留原有输出"
fi
if [[ ! -s "$OUT_TMP" ]]; then
  fail "打包结果为空，保留原有输出"
fi

if [[ "$HASH_CMD" == "sha256sum" ]]; then
  HASH_LINE="$(sha256sum -- "$OUT_TMP")" || fail "计算 SHA-256 失败，保留原有输出"
else
  HASH_LINE="$(shasum -a 256 -- "$OUT_TMP")" || fail "计算 SHA-256 失败，保留原有输出"
fi
HASH="$(printf '%s\n' "$HASH_LINE" | awk '{print $1}')"
if [[ ! "$HASH" =~ ^[0-9a-f]{64}$ ]]; then
  fail "计算得到的 SHA-256 无效，保留原有输出"
fi
printf '%s  %s\n' "$HASH" "${NAME}.tar.gz" > "$SHA_TMP" || fail "写入临时校验文件失败"
sync -- "$OUT_TMP" "$SHA_TMP" || fail "刷写临时输出失败"

MIRROR_SKIP=0
if [[ "$TARBALL" == "$MIRROR_DST" ]]; then
  MIRROR_SKIP=1
else
  mkdir -p -- "$MIRROR_DIR" || fail "无法创建 release 镜像目录: $MIRROR_DIR"
  for d in "${REPO_ROOT}/release" "${REPO_ROOT}/release/installer" "${MIRROR_DIR}"; do
    if [[ -L "$d" ]]; then
      fail "release 镜像目录路径包含符号链接，拒绝写入: $d"
    fi
    if [[ ! -d "$d" ]]; then
      fail "release 镜像目录路径不是目录: $d"
    fi
  done
  if [[ "$(realpath -e -- "$MIRROR_DIR" 2>/dev/null || true)" != "$MIRROR_DIR" ]]; then
    fail "release 镜像目录真实路径异常，拒绝写入: $MIRROR_DIR"
  fi
  if [[ -L "$MIRROR_DST" ]]; then
    fail "release 镜像目标是符号链接，拒绝覆盖: $MIRROR_DST"
  fi
  if [[ -e "$MIRROR_DST" && ! -f "$MIRROR_DST" ]]; then
    fail "release 镜像目标存在但不是普通文件: $MIRROR_DST"
  fi
  MIRROR_TMP="$(mktemp "${MIRROR_DIR}/.${NAME}.tar.gz.tmp.XXXXXX")" || fail "无法在 release 镜像目录创建临时包"
  cp -- "$OUT_TMP" "$MIRROR_TMP" || fail "复制 release 镜像失败"
  if [[ -e "$MIRROR_DST" ]]; then
    chmod "$(stat -c '%a' -- "$MIRROR_DST")" -- "$MIRROR_TMP" || fail "设置 release 镜像权限失败"
  else
    chmod "$TAR_MODE" -- "$MIRROR_TMP" || fail "设置 release 镜像权限失败"
  fi
  sync -- "$MIRROR_TMP" || fail "刷写 release 镜像失败"
fi

if ! mv -f -T -- "$OUT_TMP" "$TARBALL"; then
  fail "安装部署包失败，保留原有输出"
fi
OUT_TMP=""
if ! mv -f -T -- "$SHA_TMP" "$SIDECAR"; then
  fail "安装校验文件失败（新部署包已就位，校验文件可能为旧值）"
fi
SHA_TMP=""

if [[ "$MIRROR_SKIP" -eq 0 ]]; then
  if ! mv -f -T -- "$MIRROR_TMP" "$MIRROR_DST"; then
    fail "安装 release 镜像失败（主输出已更新）"
  fi
  MIRROR_TMP=""
fi

printf '[ok] %s\n[sha256] %s\n' "${TARBALL}" "${HASH}"