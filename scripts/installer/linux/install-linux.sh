#!/usr/bin/env bash
# 将枢元 OS 安装 U 盘制作工具（Linux 版）安装到当前用户目录（无需 root）。
# 安装到:
#   ~/.local/share/shuyuan-usb-maker/
#   ~/.local/bin/shuyuan-usb-maker
#   ~/.local/share/applications/shuyuan-usb-maker.desktop
#   ~/.local/share/icons/hicolor/256x256/apps/shuyuan-usb-maker.png
set -euo pipefail

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

arg_fail() {
  printf 'usage: install-linux.sh\n' >&2
  printf 'ERROR: %s\n' "$*" >&2
  exit 2
}

if [ "$#" -ne 0 ]; then
  arg_fail "no arguments are accepted"
fi

for c in realpath mktemp cp mv stat sync chmod mkdir dirname; do
  command -v "$c" >/dev/null 2>&1 || fail "missing required command: $c"
done

SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || fail "cannot resolve script directory"
MAKER_SRC="${SRC_DIR}/shuyuan-usb-maker.sh"
PNG_SRC="${SRC_DIR}/shuyuan-usb-maker.png"
DESKTOP_SRC="${SRC_DIR}/shuyuan-usb-maker.desktop.in"
VERIFIER_SRC="${SRC_DIR}/shuyuan-verify-image.py"
# 源码仓库里公共校验器位于 ../common/，下载包中则与安装脚本同目录（优先同目录）。
if [ ! -e "${VERIFIER_SRC}" ] && [ ! -L "${VERIFIER_SRC}" ] && [ -e "${SRC_DIR}/../common/shuyuan-verify-image.py" ]; then
  VERIFIER_SRC="${SRC_DIR}/../common/shuyuan-verify-image.py"
fi

RESOLVED_PATH=""
resolve_env_path() {
  local name="$1" is_set="$2" value="$3" suffix="$4"
  if [ "$is_set" -eq 1 ]; then
    [ -n "$value" ] || fail "$name is set but empty"
  else
    [ -n "${HOME:-}" ] || fail "$name is not set and HOME is not set"
    value="${HOME}${suffix}"
  fi
  case "$value" in
    *[$'\001'-$'\037'$'\177']*) fail "$name contains control characters" ;;
  esac
  if [[ "$value" != /* ]]; then
    fail "$name must be an absolute path: $value"
  fi
  value="$(realpath -m -s -- "$value")" || fail "cannot normalize $name: $value"
  if [ "$value" = "/" ]; then
    fail "$name must not be /"
  fi
  RESOLVED_PATH="$value"
}

DATA_SET=0
if [ "${XDG_DATA_HOME+x}" = x ]; then DATA_SET=1; fi
resolve_env_path "XDG_DATA_HOME" "$DATA_SET" "${XDG_DATA_HOME-}" "/.local/share"
DATA_HOME="$RESOLVED_PATH"
BIN_SET=0
if [ "${XDG_BIN_HOME+x}" = x ]; then BIN_SET=1; fi
resolve_env_path "XDG_BIN_HOME" "$BIN_SET" "${XDG_BIN_HOME-}" "/.local/bin"
BIN_HOME="$RESOLVED_PATH"

APP_DIR="${DATA_HOME}/shuyuan-usb-maker"
BIN_LINK="${BIN_HOME}/shuyuan-usb-maker"
DESKTOP_DIR="${DATA_HOME}/applications"
DESKTOP_OUT="${DESKTOP_DIR}/shuyuan-usb-maker.desktop"
ICON_DIR="${DATA_HOME}/icons/hicolor/256x256/apps"
ICON_OUT="${ICON_DIR}/shuyuan-usb-maker.png"

TARGETS=("${APP_DIR}/shuyuan-usb-maker.sh" "${APP_DIR}/shuyuan-verify-image.py" "${ICON_OUT}" "${BIN_LINK}" "${DESKTOP_OUT}")
TARGET_LABELS=("application script" "image verifier" "application icon" "launcher" "desktop entry")

validate_dir_chain() {
  local label="$1" path="$2" cur="" part
  local -a parts=()
  IFS='/' read -r -a parts <<< "$path"
  for part in "${parts[@]}"; do
    [ -n "$part" ] || continue
    cur="${cur}/${part}"
    if [ -L "$cur" ]; then
      fail "$label path contains a symbolic link: $cur"
    fi
    if [ -e "$cur" ] && [ ! -d "$cur" ]; then
      fail "$label path component is not a directory: $cur"
    fi
  done
}

for d in "$APP_DIR" "$BIN_HOME" "$DESKTOP_DIR" "$ICON_DIR"; do
  validate_dir_chain "install directory" "$d"
done

SOURCES=("$MAKER_SRC" "$VERIFIER_SRC" "$PNG_SRC" "$DESKTOP_SRC")
for i in "${!SOURCES[@]}"; do
  f="${SOURCES[$i]}"
  if [ -L "$f" ]; then
    fail "source file is a symbolic link: $f"
  fi
  if [ ! -e "$f" ]; then
    fail "missing source file: $f"
  fi
  if [ ! -f "$f" ]; then
    fail "source file is not a regular file: $f"
  fi
  if [ ! -s "$f" ]; then
    fail "source file is empty: $f"
  fi
  SOURCES[$i]="$(realpath -e -- "$f")" || fail "cannot resolve source file: $f"
done
MAKER_SRC="${SOURCES[0]}"
VERIFIER_SRC="${SOURCES[1]}"
PNG_SRC="${SOURCES[2]}"
DESKTOP_SRC="${SOURCES[3]}"

same_file() {
  [ -e "$1" ] && [ -e "$2" ] && [ "$1" -ef "$2" ]
}

check_targets() {
  local i j t other label
  for i in "${!TARGETS[@]}"; do
    t="${TARGETS[$i]}"
    label="${TARGET_LABELS[$i]}"
    if [ -L "$t" ]; then
      fail "$label destination is a symbolic link: $t"
    fi
    if [ -e "$t" ] && [ ! -f "$t" ]; then
      fail "$label destination exists but is not a regular file: $t"
    fi
    for other in "${SOURCES[@]}"; do
      if [ "$t" = "$other" ] || same_file "$t" "$other"; then
        fail "$label destination is the same file as a source file: $t"
      fi
    done
    for j in "${!TARGETS[@]}"; do
      if [ "$j" -le "$i" ]; then
        continue
      fi
      other="${TARGETS[$j]}"
      if [ "$t" = "$other" ] || same_file "$t" "$other"; then
        fail "install destinations conflict: $t and $other"
      fi
    done
  done
}

check_targets

# 先只读校验 .desktop 模板结构，避免无效模板在创建目录/暂存后才报错并留下空目录。
pre_exec_count=0
pre_icon_count=0
while IFS= read -r line || [ -n "${line}" ]; do
  line=${line%$'\r'}
  case "${line}" in
    Exec=*) pre_exec_count=$((pre_exec_count + 1)) ;;
    Icon=*) pre_icon_count=$((pre_icon_count + 1)) ;;
  esac
done < "$DESKTOP_SRC"
if [ "$pre_exec_count" -ne 1 ] || [ "$pre_icon_count" -ne 1 ]; then
  fail "desktop template must contain exactly one Exec= and one Icon= line"
fi

mkdir -p -- "$APP_DIR" "$BIN_HOME" "$DESKTOP_DIR" "$ICON_DIR" || fail "cannot create install directories"
for d in "$APP_DIR" "$BIN_HOME" "$DESKTOP_DIR" "$ICON_DIR"; do
  validate_dir_chain "install directory" "$d"
  if [ ! -d "$d" ] || [ -L "$d" ]; then
    fail "install directory is not a real directory: $d"
  fi
  resolved="$(realpath -e -- "$d")" || fail "cannot resolve install directory: $d"
  if [ "$resolved" != "$d" ]; then
    fail "install directory path changed: $d"
  fi
done

MODE_RESULT=""
target_mode() {
  local target="$1" default_mode="$2" raw
  if [ -e "$target" ]; then
    raw="$(stat -c '%a' -- "$target")" || fail "cannot read mode of $target"
    if [[ ! "$raw" =~ ^[0-7]{3,4}$ ]]; then
      fail "unexpected mode for $target: $raw"
    fi
    MODE_RESULT="$(printf '%03o' "$((8#$raw & 8#777))")"
  else
    MODE_RESULT="$default_mode"
  fi
}

TMP_FILES=()
cleanup() {
  local i
  for ((i = 0; i < ${#TMP_FILES[@]}; i++)); do
    if [ -n "${TMP_FILES[$i]:-}" ]; then
      rm -f -- "${TMP_FILES[$i]}" 2>/dev/null || true
    fi
  done
}
trap cleanup EXIT

TEMP_PATH=""
create_temp() {
  local dir="$1" label="$2" mode="$3" tmp
  tmp="$(mktemp "${dir}/.shuyuan-install-${label}.XXXXXX")" || fail "cannot create temporary file in $dir"
  TMP_FILES+=("$tmp")
  chmod "$mode" -- "$tmp" || fail "cannot set mode on temporary file: $tmp"
  TEMP_PATH="$tmp"
}

stage_copy() {
  local src="$1" tmp="$2" mode="$3"
  cp -- "$src" "$tmp" || fail "cannot copy $src"
  chmod "$mode" -- "$tmp" || fail "cannot set mode on $tmp"
  sync -- "$tmp" || fail "cannot flush $tmp"
}

target_mode "${TARGETS[0]}" 755; MAKER_MODE="$MODE_RESULT"
target_mode "${TARGETS[1]}" 755; VERIFIER_MODE="$MODE_RESULT"
target_mode "${TARGETS[2]}" 644; ICON_MODE="$MODE_RESULT"
target_mode "${TARGETS[3]}" 755; BIN_MODE="$MODE_RESULT"
target_mode "${TARGETS[4]}" 644; DESKTOP_MODE="$MODE_RESULT"

create_temp "$APP_DIR" "maker" "$MAKER_MODE"; TMP_MAKER="$TEMP_PATH"
stage_copy "$MAKER_SRC" "$TMP_MAKER" "$MAKER_MODE"

create_temp "$APP_DIR" "verifier" "$VERIFIER_MODE"; TMP_VERIFIER="$TEMP_PATH"
stage_copy "$VERIFIER_SRC" "$TMP_VERIFIER" "$VERIFIER_MODE"

create_temp "$ICON_DIR" "icon" "$ICON_MODE"; TMP_ICON="$TEMP_PATH"
stage_copy "$PNG_SRC" "$TMP_ICON" "$ICON_MODE"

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

DESKTOP_EXEC="$(desktop_exec_arg "${APP_DIR}/shuyuan-usb-maker.sh") --gui"
DESKTOP_ICON="$(desktop_string_value "${ICON_OUT}")"

create_temp "$BIN_HOME" "bin" "$BIN_MODE"; TMP_BIN="$TEMP_PATH"
{
  printf '#!/usr/bin/env bash\n'
  printf 'exec %q "$@"\n' "${APP_DIR}/shuyuan-usb-maker.sh"
} > "$TMP_BIN" || fail "cannot write launcher: $TMP_BIN"
chmod "$BIN_MODE" -- "$TMP_BIN" || fail "cannot set mode on $TMP_BIN"
sync -- "$TMP_BIN" || fail "cannot flush $TMP_BIN"

create_temp "$DESKTOP_DIR" "desktop" "$DESKTOP_MODE"; TMP_DESKTOP="$TEMP_PATH"
exec_count=0
icon_count=0
{
  while IFS= read -r line || [ -n "${line}" ]; do
    line=${line%$'\r'}
    case "${line}" in
      Exec=*) printf 'Exec=%s\n' "${DESKTOP_EXEC}"; exec_count=$((exec_count + 1)) ;;
      Icon=*) printf 'Icon=%s\n' "${DESKTOP_ICON}"; icon_count=$((icon_count + 1)) ;;
      *) printf '%s\n' "${line}" ;;
    esac
  done < "$DESKTOP_SRC"
} > "$TMP_DESKTOP" || fail "cannot write desktop entry: $TMP_DESKTOP"
if [ "$exec_count" -ne 1 ] || [ "$icon_count" -ne 1 ]; then
  fail "desktop template must contain exactly one Exec= and one Icon= line"
fi
chmod "$DESKTOP_MODE" -- "$TMP_DESKTOP" || fail "cannot set mode on $TMP_DESKTOP"
sync -- "$TMP_DESKTOP" || fail "cannot flush $TMP_DESKTOP"

check_targets

STAGE_TMPS=("$TMP_MAKER" "$TMP_VERIFIER" "$TMP_ICON" "$TMP_BIN" "$TMP_DESKTOP")
for i in "${!TARGETS[@]}"; do
  mv -f -T -- "${STAGE_TMPS[$i]}" "${TARGETS[$i]}" || fail "cannot install ${TARGETS[$i]}"
done

command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "${DESKTOP_DIR}" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q "${DATA_HOME}/icons/hicolor" >/dev/null 2>&1 || true

printf '[ok] 已安装：\n  %s\n  %s\n  %s\n\n用法：\n  应用菜单搜索“枢元”并点击“枢元 OS 安装 U 盘制作工具”（需要 zenity）\n  或终端：%s --gui\n  或命令行：%s --list\n' \
  "${APP_DIR}" "${BIN_LINK}" "${DESKTOP_OUT}" "${BIN_LINK}" "${BIN_LINK}"