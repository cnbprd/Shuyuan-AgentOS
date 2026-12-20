#!/usr/bin/env bash
# 在 Linux（或 WSL）上构建 Linux 版下载包 tar.gz 到 downloads/usb-maker/。
# 也可在 macOS 上运行（tar 参数兼容）；Windows 上请通过 WSL 运行。
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SRC_DIR}/../../.." && pwd)"
VERSION="2.1.1"
NAME="shuyuan-usb-maker-linux-v${VERSION}"
OUT_DIR="${1:-${REPO_ROOT}/downloads/usb-maker}"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
PKG="${STAGE}/${NAME}"

mkdir -p "${PKG}/shuyuan-usb-maker"
cp "${SRC_DIR}/shuyuan-usb-maker.sh" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/../common/shuyuan-verify-image.py" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/../common/shuyuan-verify-image.pl" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/shuyuan-usb-maker.png" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/shuyuan-usb-maker.desktop.in" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/install-linux.sh" "${PKG}/shuyuan-usb-maker/"
cp "${SRC_DIR}/README.md" "${PKG}/README.md"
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

mkdir -p "${OUT_DIR}"
mkdir -p "${REPO_ROOT}/release/installer/linux"
TARBALL="${OUT_DIR}/${NAME}.tar.gz"
tar -C "${STAGE}" --owner=0 --group=0 -czf "${TARBALL}" "${NAME}"
if command -v sha256sum >/dev/null 2>&1; then
  HASH="$(sha256sum "${TARBALL}" | awk '{print $1}')"
else
  HASH="$(shasum -a 256 "${TARBALL}" | awk '{print $1}')"
fi
printf '%s  %s\n' "${HASH}" "${NAME}.tar.gz" > "${OUT_DIR}/${NAME}.tar.gz.sha256"
cp "${TARBALL}" "${REPO_ROOT}/release/installer/linux/$(basename "${TARBALL}")" 2>/dev/null || true
printf '[ok] %s\n[sha256] %s\n' "${TARBALL}" "${HASH}"