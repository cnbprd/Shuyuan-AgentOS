#!/usr/bin/env bash
# 将枢元 OS 安装 U 盘制作工具（Linux 版）安装到当前用户目录（无需 root）。
# 安装到:
#   ~/.local/share/shuyuan-usb-maker/
#   ~/.local/bin/shuyuan-usb-maker
#   ~/.local/share/applications/shuyuan-usb-maker.desktop
#   ~/.local/share/icons/hicolor/256x256/apps/shuyuan-usb-maker.png
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_HOME="${XDG_BIN_HOME:-$HOME/.local/bin}"
APP_DIR="${DATA_HOME}/shuyuan-usb-maker"
BIN_LINK="${BIN_HOME}/shuyuan-usb-maker"
DESKTOP_DIR="${DATA_HOME}/applications"
ICON_DIR="${DATA_HOME}/icons/hicolor/256x256/apps"

# .desktop 的 Exec 参数引用（Desktop Entry Specification）：
# 先按 Exec 规则在双引号内转义 \ " ` $，再按 string 值规则把反斜杠翻倍
# （string 解析先于 Exec 引用解析），% 按字段码规则写成 %%。
desktop_exec_arg() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//\`/\\\`}
  s=${s//\$/\\\$}
  s=${s//\\/\\\\}
  s=${s//%/%%}
  printf '"%s"' "$s"
}

# Icon 是普通 string 值：只需按 string 规则转义反斜杠。
desktop_string_value() {
  local s=$1
  s=${s//\\/\\\\}
  printf '%s' "$s"
}

mkdir -p "${APP_DIR}" "${BIN_HOME}" "${DESKTOP_DIR}" "${ICON_DIR}"
install -m 755 "${SRC_DIR}/shuyuan-usb-maker.sh" "${APP_DIR}/shuyuan-usb-maker.sh"
install -m 755 "${SRC_DIR}/shuyuan-verify-image.py" "${APP_DIR}/shuyuan-verify-image.py"
install -m 644 "${SRC_DIR}/shuyuan-usb-maker.png" "${ICON_DIR}/shuyuan-usb-maker.png"

{
  printf '#!/usr/bin/env bash\n'
  printf 'exec %q "$@"\n' "${APP_DIR}/shuyuan-usb-maker.sh"
} > "${BIN_LINK}"
chmod 755 "${BIN_LINK}"

# .desktop 使用绝对路径，避免桌面环境的 PATH 不包含 ~/.local/bin。
# 逐行替换 Exec=/Icon=，不用 sed 替换串：APP_DIR 含空格/|/&/$ 时旧实现会生成
# 无效的 Exec 路径、把 & 展开成匹配文本，甚至因 | 破坏 s|...| 分隔符而安装失败。
DESKTOP_OUT="${DESKTOP_DIR}/shuyuan-usb-maker.desktop"
DESKTOP_EXEC="$(desktop_exec_arg "${APP_DIR}/shuyuan-usb-maker.sh") --gui"
DESKTOP_ICON="$(desktop_string_value "${ICON_DIR}/shuyuan-usb-maker.png")"
{
  while IFS= read -r line || [ -n "${line}" ]; do
    line=${line%$'\r'}
    case "${line}" in
      Exec=*) printf 'Exec=%s\n' "${DESKTOP_EXEC}" ;;
      Icon=*) printf 'Icon=%s\n' "${DESKTOP_ICON}" ;;
      *) printf '%s\n' "${line}" ;;
    esac
  done < "${SRC_DIR}/shuyuan-usb-maker.desktop.in"
} > "${DESKTOP_OUT}"
chmod 644 "${DESKTOP_OUT}"

command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "${DESKTOP_DIR}" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q "${DATA_HOME}/icons/hicolor" >/dev/null 2>&1 || true

printf '[ok] 已安装：\n  %s\n  %s\n  %s\n\n用法：\n  应用菜单搜索“枢元”并点击“枢元 OS 安装 U 盘制作工具”（需要 zenity）\n  或终端：%s --gui\n  或命令行：%s --list\n' \
  "${APP_DIR}" "${BIN_LINK}" "${DESKTOP_OUT}" "${BIN_LINK}" "${BIN_LINK}"