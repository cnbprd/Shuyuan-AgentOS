#!/usr/bin/env bash
# 铸简台（macOS osascript 四幕向导）无头流程测试。
#
# 用 mock osascript（按队列应答）+ 设备函数桩驱动 zj_gui_main，验证：
#   - 四幕顺序与白话文案（选玉 → 验卷 → 铭刻 → 封验）；
#   - 选盘列表不出现 /dev/diskX；单盘默认预选、多盘不预选；
#   - 朱砂确认默认按钮是【止 · 取消】；点【止】回到验卷幕；
#   - 失败兜底页给白话 + 诊断码（E01–E09）与【重试】【换一个 U 盘】【保存诊断】【安全退出】，
#     默认选中【安全退出】；选【保存诊断】写本机诊断文件（600、只写本地）并弹窗显示路径，
#     同名不覆盖（加 -2 后缀）；目录不可写或为符号链接时 fail-closed、白话提示 + 诊断码；
#   - 无 U 盘时【刷新】；坏镜像 → 选其他镜像 → 好镜像；设备身份失败 → E04 → 重试；容量不足 → E03；
#   - 弹窗文案禁词扫描（不出现 /dev/diskX、DD、ISO、GPT、EF00、GRUB、INSTALL、CSM、UEFI…）；
#   - CLI 回归：--version / --check-image（好镜像 rc=0、坏备份头 rc=1，走真实 Perl 校验器）。
#
# 不触碰任何真实磁盘：list_external_disks / disk_info_field / disk_bytes / is_external_physical /
# check_target_not_root / check_image_not_on_target / device_identity / as_elevated 全部是桩；
# 只有 verify_image 用真实 fixture 走 Perl 校验器；不调用 diskutil / dd / 真实 osascript。
# 用法: bash scripts/installer/macos/test-zhuojian-flow.sh [good.img] [bad.img]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="${HERE}/ShuyuanUsbMaker.app/Contents/MacOS"
SCRIPT="${APP_DIR}/shuyuan-usb-maker"
RES_DIR="${HERE}/ShuyuanUsbMaker.app/Contents/Resources"
FIX_GOOD="${1:-/mnt/c/Users/yangmengke/AppData/Local/Temp/sy-usb-fixture/usb-fixture.img}"
FIX_BAD="${2:-/mnt/c/Users/yangmengke/AppData/Local/Temp/sy-usb-fixture/bad-backup.img}"
[[ -f "${FIX_GOOD}" ]] || { echo "找不到好镜像 fixture: ${FIX_GOOD}" >&2; exit 2; }
[[ -f "${FIX_BAD}" ]]  || { echo "找不到坏镜像 fixture: ${FIX_BAD}" >&2; exit 2; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$1"; }
has()   { if grep -qF -- "$2" "$3"; then ok "$1"; else bad "$1 [缺少: $2]"; fi; }
hasnt() { if grep -qF -- "$2" "$3"; then bad "$1 [不该出现: $2]"; else ok "$1"; fi; }
eq()    { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 [期望 $3 实际 $2]"; fi; }
file_mode() {  # 兼容 GNU stat（WSL/Linux）与 BSD stat（macOS 本机）
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}

py_call_arg() {  # logfile needle index(1-based)：取含 needle 的首个调用里第 index 个 ARG 值
  python3 - "$1" "$2" "$3" <<'PY'
import sys
log, needle, idx = sys.argv[1], sys.argv[2], int(sys.argv[3])
blocks = open(log, encoding="utf-8", errors="replace").read().split("===CALL===\n")
for b in blocks:
    if needle in b:
        args = [l[4:] for l in b.splitlines() if l.startswith("ARG:")]
        if len(args) >= idx:
            print(args[idx - 1]); sys.exit(0)
sys.exit(2)
PY
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sy-zj-mac-test.XXXXXX")" || { echo "mktemp 失败" >&2; exit 2; }
if [[ "${ZJ_TEST_KEEP:-0}" == "1" ]]; then echo "WORK(kept)=${WORK}"; else trap 'rm -rf -- "${WORK}"' EXIT; fi

mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/osascript" <<'EOF'
#!/usr/bin/env bash
# mock osascript：记录 argv 与 stdin（AppleScript 正文），按 OSASCRIPT_QUEUE 首行（kind<TAB>arg）应答。
log="${OSASCRIPT_LOG:?}"
q="${OSASCRIPT_QUEUE:?}"
src="$(cat)"
{
  printf '===CALL===\n'
  for a in "$@"; do printf 'ARG:%s\n' "$a"; done
  printf 'STDIN-BEGIN\n%s\nSTDIN-END\n' "$src"
} >> "$log"
mode=""
case "$src" in
  *"choose from list"*) mode="list" ;;
  *"choose file"*)      mode="file" ;;
  *"do shell script"*)  mode="elevated" ;;
  *"display alert"*)    mode="alert" ;;
  *) mode="unknown" ;;
esac
if [[ ! -s "$q" ]]; then printf 'QUEUE-EMPTY mode=%s\n' "$mode" >> "$log"; exit 97; fi
IFS=$'\t' read -r qkind qarg < "$q"
tail -n +2 "$q" > "$q.next" 2>/dev/null && mv -f "$q.next" "$q"
if [[ "$qkind" != "$mode" ]]; then
  printf 'KIND-MISMATCH want=%s got=%s arg=%s\n' "$qkind" "$mode" "$qarg" >> "$log"
  exit 98
fi
case "$mode" in
  list|file)
    if [[ "$qarg" == "__cancel__" ]]; then exit 1; fi
    printf '%s\n' "$qarg"; exit 0 ;;
  alert|elevated)
    printf '%s\n' "$qarg"; exit 0 ;;
  *) exit 96 ;;
esac
EOF
chmod 755 "${WORK}/bin/osascript"

cat > "${WORK}/stubs.sh" <<'EOF'
# 设备/写入桩：不碰真实磁盘。函数名与真实函数一致，source 之后覆盖。
list_external_disks() {
  local d
  for d in ${TEST_DISKS:-}; do printf '%s\n' "${d}"; done
}
disk_info_field() {
  case "$2" in
    "Device / Media Name") printf '%s\n' "${TEST_DISK_NAME:-Aigo U312 USB Device}" ;;
    "Disk Size")           printf '%s\n' "${TEST_DISK_SIZE:-62.9 GB}" ;;
    *) printf '\n' ;;
  esac
}
disk_bytes() { printf '%s\n' "${TEST_DISK_BYTES:-68719476736}"; }
is_external_physical() { return 0; }
check_target_not_root() {
  if [[ -n "${TEST_ROOT_FAIL:-}" ]]; then VERIFY_ERR="${TEST_ROOT_FAIL}"; return 1; fi
  return 0
}
check_image_not_on_target() {
  if [[ -n "${TEST_IMAGE_ON_TARGET:-}" ]]; then VERIFY_ERR="${TEST_IMAGE_ON_TARGET}"; return 1; fi
  return 0
}
device_identity() {
  if [[ -n "${TEST_IDENTITY_FAIL_ONCE:-}" && ! -e "${TEST_IDENTITY_COUNTER}" ]]; then
    : > "${TEST_IDENTITY_COUNTER}"
    return 1
  fi
  printf 'node=%s|name=%s|bytes=%s|protocol=USB|whole=Yes|internal=No|uuid=TEST-UUID' \
    "$1" "${TEST_DISK_NAME:-Aigo U312 USB Device}" "${TEST_DISK_BYTES:-68719476736}"
}
as_elevated() {
  # 记录提权命令，不执行
  printf '%s\n' "$1" >> "${ELEVATED_CMD_FILE:?}"
  printf '%s\n' "${TEST_ELEVATED_RES:-OK}"
}
EOF

# 在子 shell 里跑一次铸简台流程：$1=工作目录 $2=队列内容（printf 格式）；其余环境变量由调用方 export。
run_flow() {
  local t="$1" qspec="$2"
  mkdir -p "${t}/home"
  printf '%b' "${qspec}" > "${t}/queue"
  (
    cd "${APP_DIR}" || exit 90
    export PATH="${WORK}/bin:${PATH}" \
           OSASCRIPT_LOG="${t}/calls.log" OSASCRIPT_QUEUE="${t}/queue" \
           ELEVATED_CMD_FILE="${t}/elevated.cmd" \
           SHUYUAN_USB_MAKER_LOG="${t}/usb.log" \
           SHUYUAN_OSASCRIPT="${WORK}/bin/osascript" \
           SHUYUAN_DISKUTIL="/nonexistent/diskutil" \
           SHUYUAN_ZJ_DIAG_DIR="${TEST_ZJ_DIAG_DIR:-}" \
           HOME="${t}/home" \
           TEST_IDENTITY_COUNTER="${t}/identity.counter"
    # shellcheck disable=SC1090
    source "${SCRIPT}"
    set +eu
    # shellcheck disable=SC1091
    source "${WORK}/stubs.sh"
    VERIFY_PL="${APP_DIR}/../Resources/shuyuan-verify-image.pl"
    SELF="${SCRIPT}"
    LOG_FILE="${t}/usb.log"
    DEVICE=""
    IMAGE=""
    IMAGE_SIZE=0
    IMAGE_SHA=""
    DEVICE_ID=""
    zj_gui_main
  ) >/dev/null 2>&1
}

# 文案禁词：弹窗里不出现工程术语与设备路径（calls.log 记录了每次 osascript 的 argv 与正文）。
BANNED='(^|[^A-Za-z])(DD|ISO|GPT|EF00|GRUB|INSTALL|CSM|UEFI|SELinux)([^A-Za-z]|$)|/dev/|Secure Boot'
banned_scan() {  # name calls.log
  local hit
  hit="$(grep -v '^$' "$2" | grep -nE "${BANNED}" | head -n 3)"
  if [[ -z "${hit}" ]]; then ok "$1"; else bad "$1 [命中: ${hit}]"; fi
}

# ---------------------------------------------------------------------------
# T1 全流程成功（单盘预选 → 用默认镜像 → 准 → 完成）
# ---------------------------------------------------------------------------
T="${WORK}/t1"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nalert\t完成\n'
)
RC=$?
eq   "T1 全流程退出码 0" "${RC}" "0"
has  "T1 幕一 选玉标题" "第一步 · 选择 U 盘（选玉）" "${T}/calls.log"
has  "T1 幕一 列出 U 盘型号" "Aigo U312 USB Device" "${T}/calls.log"
has  "T1 幕一 容量白话" "64.00 GiB" "${T}/calls.log"
eq   "T1 幕一 单盘默认预选" "$(py_call_arg "${T}/calls.log" "第一步 · 选择 U 盘（选玉）" 4)" "1. Aigo U312 USB Device — 64.00 GiB"
has  "T1 幕一 按钮文案" "下一步 · 选好了" "${T}/calls.log"
hasnt "T1 幕一 列表不含设备路径" "/dev/disk9" "${T}/calls.log"
has  "T1 幕二 验卷标题" "第二步 · 选择安装镜像（验卷）" "${T}/calls.log"
has  "T1 幕二 镜像正常白话" "镜像检查通过" "${T}/calls.log"
has  "T1 幕二 镜像大小白话" "约 6 MB" "${T}/calls.log"
eq   "T1 幕二 确认默认在【选择其他镜像…】" "$(py_call_arg "${T}/calls.log" "镜像检查通过" 5)" "选择其他镜像…"
has  "T1 幕三 铭刻标题" "第三步 · 开始制作（铭刻）" "${T}/calls.log"
has  "T1 幕三 朱砂警示" "将清空这只 U 盘的全部数据" "${T}/calls.log"
has  "T1 幕三 确认按钮" "准 · 开始制作" "${T}/calls.log"
has  "T1 幕三 取消按钮" "止 · 取消" "${T}/calls.log"
eq   "T1 幕三 确认弹窗默认按钮是【止 · 取消】" "$(py_call_arg "${T}/calls.log" "将清空这只 U 盘" 5)" "止 · 取消"
has  "T1 幕四 封验标题" "第四步 · 制作完成（封验）" "${T}/calls.log"
has  "T1 幕四 就绪白话" "启动盘已就绪，请拔出 U 盘" "${T}/calls.log"
has  "T1 幕四 安全启动白话提示" "若主板设置里开着“安全启动”" "${T}/calls.log"
has  "T1 幕四 有【再做一个】" "再做一个" "${T}/calls.log"
hasnt "T1 无失败兜底页" "写入没有完成" "${T}/calls.log"
has  "T1 提权命令含 --elevated-write" "--elevated-write" "${T}/elevated.cmd"
has  "T1 提权命令带目标盘快照" "--device '/dev/disk9'" "${T}/elevated.cmd"
has  "T1 提权命令带镜像 sha 与大小" "--sha 'd173a88bc733d89d277f3b06efde40dd60f3fb41fdb4dbadf6ec76c8e5cc6679' --size '6308352'" "${T}/elevated.cmd"
has  "T1 提权命令带设备身份快照" "--device-id 'node=/dev/disk9|" "${T}/elevated.cmd"
has  "T1 提权命令带调用者 uid（D1059 收紧提权日志路径）" "--caller-uid '$(id -u)'" "${T}/elevated.cmd"
has  "T1 提权命令走 /bin/bash -c 快照启动器（D1060 收口 D929-2）" "/bin/bash -c '" "${T}/elevated.cmd"
has  "T1 提权命令带脚本快照参数" " sy-elev '${SCRIPT}' '" "${T}/elevated.cmd"
hasnt "T1 提权命令不再把 .app 内脚本直接放在命令首位" "${SCRIPT}' --elevated-write" "${T}/elevated.cmd"
has  "T1 提权命令带校验器快照参数（摘要紧随其后）" "shuyuan-verify-image.pl' '" "${T}/elevated.cmd"
has  "T1 提权启动器对副本复核摘要" '[ "$h1" != "$2" ]' "${T}/elevated.cmd"
has  "T1 提权启动器注入 --verify-pl 与摘要后再转交原参数" '--verify-pl "$d/shuyuan-verify-image.pl" --verify-pl-sha "$P4" "$@"' "${T}/elevated.cmd"
eq   "T1 只调用一次提权写入" "$(wc -l < "${T}/elevated.cmd" | tr -d ' ')" "1"
banned_scan "T1 弹窗文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T2 确认页点【止】→ 回验卷幕（不写入），再确认 → 完成
# ---------------------------------------------------------------------------
T="${WORK}/t2"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t止 · 取消\nalert\t用这个镜像\nalert\t准 · 开始制作\nalert\t完成\n'
)
RC=$?
eq  "T2 退出码 0" "${RC}" "0"
eq  "T2 验卷幕出现两次（点【止】后回到验卷）" "$(grep -cF '第二步 · 选择安装镜像（验卷）' "${T}/calls.log")" "2"
eq  "T2 确认幕出现两次" "$(grep -cF '第三步 · 开始制作（铭刻）' "${T}/calls.log")" "2"
eq  "T2 只提权写入一次" "$(wc -l < "${T}/elevated.cmd" | tr -d ' ')" "1"
has "T2 最终完成" "第四步 · 制作完成（封验）" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T3 写后读回校验失败 → 兜底页白话 + E05 → 选【换一个 U 盘】→ 回幕一 → 取消
# ---------------------------------------------------------------------------
T="${WORK}/t3"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_ELEVATED_RES='ERR:读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nlist\t换一个 U 盘\nlist\t__cancel__\n'
)
RC=$?
eq   "T3 退出码 0（用户取消选盘）" "${RC}" "0"
has  "T3 兜底白话（读回校验）" "读回校验没有通过" "${T}/calls.log"
has  "T3 诊断码 E05" "E05" "${T}/calls.log"
has  "T3 兜底页选项 有【重试】" "重试" "${T}/calls.log"
has  "T3 兜底页选项 有【换一个 U 盘】" "换一个 U 盘" "${T}/calls.log"
has  "T3 兜底页选项 有【保存诊断】" "保存诊断" "${T}/calls.log"
has  "T3 兜底页选项 有【安全退出】" "安全退出" "${T}/calls.log"
eq   "T3 失败页默认选中【安全退出】" "$(py_call_arg "${T}/calls.log" "写入没有完成" 4)" "安全退出"
has  "T3 失败页确定按钮" "确定" "${T}/calls.log"
eq   "T3 选【换一个 U 盘】后回到幕一" "$(grep -cF '第一步 · 选择 U 盘（选玉）' "${T}/calls.log")" "2"
hasnt "T3 未显示完成页" "第四步 · 制作完成" "${T}/calls.log"
banned_scan "T3 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T4 设备身份读取失败一次 → E04 → 选【重试】→ 预检通过 → 确认 → 完成
# ---------------------------------------------------------------------------
T="${WORK}/t4"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_IDENTITY_FAIL_ONCE=1
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nlist\t重试\nalert\t准 · 开始制作\nalert\t完成\n'
)
RC=$?
eq   "T4 退出码 0" "${RC}" "0"
has  "T4 兜底白话（U 盘不可用）" "这只 U 盘现在不可用" "${T}/calls.log"
has  "T4 诊断码 E04" "E04" "${T}/calls.log"
eq   "T4 兜底页出现一次" "$(grep -cF '写入没有完成' "${T}/calls.log")" "1"
eq   "T4 【重试】后确认幕只出现一次" "$(grep -cF '第三步 · 开始制作（铭刻）' "${T}/calls.log")" "1"
has  "T4 重试后最终完成" "第四步 · 制作完成（封验）" "${T}/calls.log"
banned_scan "T4 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T5 没插 U 盘 → 提示【刷新】/【安全退出】→ 刷新仍无 → 安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t5"
(
  export TEST_DISKS=""
  run_flow "${T}" 'alert\t刷新\nalert\t安全退出\n'
)
RC=$?
eq  "T5 退出码 0" "${RC}" "0"
has "T5 无 U 盘白话" "未发现可用的 U 盘" "${T}/calls.log"
has "T5 有【刷新】按钮" "刷新" "${T}/calls.log"
eq  "T5 刷新后再次提示" "$(grep -cF '第一步 · 选择 U 盘（选玉）' "${T}/calls.log")" "2"
eq  "T5 无 U 盘时不弹选盘列表" "$(grep -cF 'choose from list' "${T}/calls.log")" "0"

# ---------------------------------------------------------------------------
# T6 默认镜像是坏的 → 白话提示 → 选其他镜像 → 文件选择器选中好镜像 → 完成
# ---------------------------------------------------------------------------
T="${WORK}/t6"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_BAD}"
  run_flow "${T}" "list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t选择其他镜像…\nfile\t${FIX_GOOD}\nalert\t用这个镜像\nalert\t准 · 开始制作\nalert\t完成\n"
)
RC=$?
eq   "T6 退出码 0" "${RC}" "0"
has  "T6 坏镜像白话提示" "这个安装镜像不完整或已损坏" "${T}/calls.log"
has  "T6 坏镜像文件名" "bad-backup.img" "${T}/calls.log"
has  "T6 改选好镜像后校验通过" "镜像检查通过" "${T}/calls.log"
has  "T6 选中好镜像文件名" "usb-fixture.img" "${T}/calls.log"
has  "T6 最终完成" "第四步 · 制作完成（封验）" "${T}/calls.log"
banned_scan "T6 弹窗文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T7 容量不足（U 盘 1 MB < 4 GiB）→ E03 → 选【换一个 U 盘】→ 取消
# ---------------------------------------------------------------------------
T="${WORK}/t7"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_DISK_BYTES=1000000
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 0.00 GiB\nalert\t用这个镜像\nlist\t换一个 U 盘\nlist\t__cancel__\n'
)
RC=$?
eq   "T7 退出码 0" "${RC}" "0"
has  "T7 容量不足白话" "U 盘容量小于安装镜像" "${T}/calls.log"
has  "T7 诊断码 E03" "E03" "${T}/calls.log"
hasnt "T7 容量不足不进确认页" "将清空这只 U 盘" "${T}/calls.log"
banned_scan "T7 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T8 多盘不默认预选（default 为空）+ 选第 2 个盘 → 提权命令指向第 2 个盘
# ---------------------------------------------------------------------------
T="${WORK}/t8"
(
  export TEST_DISKS="/dev/disk9 /dev/disk10"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  run_flow "${T}" 'list\t2. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nalert\t完成\n'
)
RC=$?
eq  "T8 多盘 退出码 0" "${RC}" "0"
eq  "T8 多盘时列表默认项为空" "$(py_call_arg "${T}/calls.log" "第一步 · 选择 U 盘（选玉）" 4)" ""
has "T8 多盘选第 2 个盘后提权命令指向 /dev/disk10" "--device '/dev/disk10'" "${T}/elevated.cmd"
hasnt "T8 多盘选第 2 个盘后提权命令不指向 /dev/disk9" "--device '/dev/disk9'" "${T}/elevated.cmd"

# ---------------------------------------------------------------------------
# T10 写失败 E05 → 失败页选【保存诊断】×2（同秒第二次加 -2 后缀，不覆盖）→ 换盘 → 取消
# ---------------------------------------------------------------------------
T="${WORK}/t10"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_ELEVATED_RES='ERR:读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nlist\t保存诊断\nalert\t知道了\nlist\t保存诊断\nalert\t知道了\nlist\t换一个 U 盘\nlist\t__cancel__\n'
)
RC=$?
DIAG_DIR="${T}/home/Library/Application Support/ShuyuanUsbMaker/diag"
eq   "T10 退出码 0" "${RC}" "0"
has  "T10 弹窗告知已保存" "诊断信息已保存" "${T}/calls.log"
has  "T10 弹窗声明不上传" "不会自动上传" "${T}/calls.log"
eq   "T10 保存诊断后回到失败页（两次保存后共三次失败页）" "$(grep -cF '写入没有完成' "${T}/calls.log")" "3"
eq   "T10 生成 2 份诊断文件（同名加后缀不覆盖）" "$(find "${DIAG_DIR}" -maxdepth 1 -name 'zhuojian-*.txt' -type f 2>/dev/null | wc -l | tr -d ' ')" "2"
DIAG_FILE="$(find "${DIAG_DIR}" -maxdepth 1 -name 'zhuojian-*.txt' -type f 2>/dev/null | head -n 1 || true)"
if [[ -n "${DIAG_FILE}" && -f "${DIAG_FILE}" ]]; then ok "T10 诊断文件已生成"; else bad "T10 诊断文件已生成"; DIAG_FILE=/dev/null; fi
has  "T10 弹窗显示诊断文件名" "$(basename "${DIAG_FILE}")" "${T}/calls.log"
has  "T10 诊断含版本" "版本: 2.3.1" "${DIAG_FILE}"
has  "T10 诊断含诊断码" "诊断码: E05" "${DIAG_FILE}"
has  "T10 诊断含白话原因" "白话原因: 读回校验没有通过" "${DIAG_FILE}"
has  "T10 诊断含原始原因" "原始原因: ERR:读回校验不一致: src=aaaa dst=bbbb" "${DIAG_FILE}"
has  "T10 诊断含所选 U 盘" "所选 U 盘: /dev/disk9" "${DIAG_FILE}"
has  "T10 诊断含 U 盘身份" "U 盘身份: node=/dev/disk9|" "${DIAG_FILE}"
has  "T10 诊断含镜像文件名" "usb-fixture.img" "${DIAG_FILE}"
if grep -Eq '^镜像 SHA-256: [0-9a-f]{64}$' "${DIAG_FILE}"; then ok "T10 诊断含镜像 SHA-256"; else bad "T10 诊断含镜像 SHA-256"; fi
has  "T10 诊断含最近日志段" "最近日志（末尾 60 行）" "${DIAG_FILE}"
has  "T10 诊断日志含失败行" "FAIL 幕三：写入失败: ERR:读回校验不一致" "${DIAG_FILE}"
eq   "T10 诊断文件权限 600" "$(file_mode "${DIAG_FILE}")" "600"
banned_scan "T10 失败页与保存诊断弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T11 诊断目录被换成符号链接 → fail-closed 不跟随写链外；白话提示 → 安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t11"
mkdir -p "${T}/home/Library/Application Support/ShuyuanUsbMaker" "${T}/evil"
ln -s "${T}/evil" "${T}/home/Library/Application Support/ShuyuanUsbMaker/diag"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_ELEVATED_RES='ERR:读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nlist\t保存诊断\nalert\t知道了\nlist\t安全退出\n'
)
RC=$?
eq   "T11 退出码 0" "${RC}" "0"
has  "T11 符号链接目录被拒并白话提示" "没能保存诊断文件" "${T}/calls.log"
eq   "T11 未向链接目标写任何文件" "$(find "${T}/evil" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')" "0"
eq   "T11 状态目录下未生成诊断文件" "$(find "${T}/home" -name 'zhuojian-*.txt' 2>/dev/null | wc -l | tr -d ' ')" "0"
if [[ -L "${T}/home/Library/Application Support/ShuyuanUsbMaker/diag" ]]; then ok "T11 原有符号链接未被替换"; else bad "T11 原有符号链接未被替换"; fi
banned_scan "T11 失败页与保存失败弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T12 诊断目录不可写（/proc 下建不了目录）→ 白话提示 + 诊断码 → 安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t12"
(
  export TEST_DISKS="/dev/disk9"
  export SHUYUAN_IMAGE="${FIX_GOOD}"
  export TEST_ELEVATED_RES='ERR:读回校验不一致: src=aaaa dst=bbbb'
  export TEST_ZJ_DIAG_DIR='/proc/sy-zj-no-such-state/diag'
  run_flow "${T}" 'list\t1. Aigo U312 USB Device — 64.00 GiB\nalert\t用这个镜像\nalert\t准 · 开始制作\nlist\t保存诊断\nalert\t知道了\nlist\t安全退出\n'
)
RC=$?
eq   "T12 退出码 0" "${RC}" "0"
has  "T12 保存失败白话提示" "没能保存诊断文件" "${T}/calls.log"
has  "T12 保存失败提示诊断码" "请记下诊断码：E05" "${T}/calls.log"
hasnt "T12 未显示完成页" "第四步 · 制作完成" "${T}/calls.log"
banned_scan "T12 失败页与保存失败弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T13 提权子进程日志改 perl 接收器（CR-042，D1069，收口 CR-036 残留）：
#   --log 预检通过后不再由 bash 按路径 O_CREAT 打开（旧 `{ exec 9>>"${f}"; }` 有「预检→open」窗口，
#   换成悬空符号链接会让 root 在攻击者指定路径新建 0 字节空文件；且旧 fd 9 无 O_CLOEXEC 会被子进程继承）。
#   现在：perl 接收器 sysopen(O_WRONLY|O_APPEND|O_NOFOLLOW，不 O_CREAT) 定音 + fstat 复核 + chmod 0600
#   + FD_CLOEXEC；bash 只拿进程替换管道写端 fd 9（日志管道，不是日志文件句柄），EXIT trap 里 log_sink_close。
# ---------------------------------------------------------------------------
T="${WORK}/t13"
mkdir -p "${T}"
hasnt "T13 旧按路径 exec 9>> 打开已移除" '{ exec 9>>"${f}"; } 2>/dev/null' "${SCRIPT}"
has  "T13 接收器 sysopen(O_WRONLY|O_APPEND|O_NOFOLLOW) 不 O_CREAT" 'if (!sysopen($h, $path, $o_wronly | $o_append | $o_nofollow)) {' "${SCRIPT}"
has  "T13 接收器 fstat 复核属主==调用者 uid 且为普通文件" 'if (!@st || ($st[2] & 0170000) != 0100000 || $st[4] != $uid) {' "${SCRIPT}"
has  "T13 接收器 chmod 0600 失败即拒" 'if (!chmod(0600, $h)) {' "${SCRIPT}"
has  "T13 接收器 fcntl(F_SETFD, FD_CLOEXEC) 失败即拒" 'if (!defined $setfd || !defined $cloexec || !fcntl($h, $setfd, $cloexec)) {' "${SCRIPT}"
has  "T13 bash 只拿进程替换管道写端 fd 9（perl 接收器）" 'if ! exec 9> >("${perl_bin}" -e "${LOG_SINK_PL}" "${f}" "${uid}"); then' "${SCRIPT}"
has  "T13 log_line 写 fd 9" "printf '[%s] %s\\n' \"\${ts}\" \"\${msg}\" >&9 2>/dev/null || true" "${SCRIPT}"
has  "T13 dd stderr 走 perl 喂给器 2>&9（dd 不再按路径 if= 直读）" 'feed_out="$("${perl_feed}" -e "${IMG_FEED_PL}" -- "${IMAGE}" "${raw}" "${EXPECTED_SHA}" "${EXPECTED_SIZE}" "${dd_bin}" 2>&9)" || dd_rc=$?' "${SCRIPT}"
has  "T13 EXIT trap 先 log_sink_close 再清理快照" "sy-elev.*) trap 'log_sink_close; rm -rf \"\$(dirname \"\${SELF}\")\" 2>/dev/null || true' EXIT ;;" "${SCRIPT}"
if [[ "$(id -u)" -eq 0 ]]; then
  ( source "${SCRIPT}" >/dev/null 2>&1
    LOG_FILE="${T}/ok.log"; : > "${LOG_FILE}"; chown 1000 "${LOG_FILE}"
    CALLER_UID=1000; MODE=elevated
    log_file_setup_elevated >/dev/null 2>&1
    log_line "probe-line"
    meta="${LOG_FILE}|${LOG_FD}|${LOG_ELEVATED_OK}"
    log_sink_close
    printf '%s\n' "${meta}"
  ) > "${T}/out_ok" 2>/dev/null
  eq  "T13 调用者属主日志被接受并拿管道写端 fd 9（行为级）" "$(cat "${T}/out_ok")" "${T}/ok.log|9|1"
  has "T13 日志经接收器落盘（行为级）" "probe-line" "${T}/ok.log"
  eq  "T13 接收器把日志收紧为 600（行为级）" "$(file_mode "${T}/ok.log")" "600"
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/bad.log"; : > "${LOG_FILE}"; CALLER_UID=99999; MODE=elevated; log_file_setup_elevated >/dev/null 2>&1; printf '%s|%s\n' "${LOG_FILE}" "${LOG_FD}" ) > "${T}/out_bad" 2>/dev/null
  eq  "T13 属主不是 CALLER_UID 的日志被丢弃（行为级）" "$(cat "${T}/out_bad")" "|"
  mkdir -p "${T}/victimdir"; printf 'ORIG\n' > "${T}/victimdir/victim.txt"; chmod 644 "${T}/victimdir/victim.txt"
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/dangling.log"; ln -s "${T}/victimdir/never.txt" "${LOG_FILE}"; CALLER_UID=1000; MODE=elevated; log_file_setup_elevated >/dev/null 2>&1; printf '%s|%s\n' "${LOG_FILE}" "${LOG_FD}" ) > "${T}/out_dang" 2>/dev/null
  eq  "T13 启动即悬空链接被第一道门拒（行为级）" "$(cat "${T}/out_dang")" "|"
  eq  "T13 悬空链接目标未被新建（行为级）" "$(if [[ -e "${T}/victimdir/never.txt" || -L "${T}/victimdir/never.txt" ]]; then echo created; else echo absent; fi)" "absent"
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/sw.log"; : > "${LOG_FILE}"; chown 1000 "${LOG_FILE}"; CALLER_UID=1000; MODE=elevated; log_file_setup_elevated >/dev/null 2>&1
    rm -f "${LOG_FILE}"; ln -s "${T}/victimdir/victim.txt" "${LOG_FILE}"; log_line "after-swap-line"; log_sink_close ) >/dev/null 2>&1
  eq  "T13 打开后换符号链接：victim 未被追加（行为级）" "$(cat "${T}/victimdir/victim.txt")" "ORIG"
  eq  "T13 打开后换符号链接：victim 权限未变（行为级）" "$(file_mode "${T}/victimdir/victim.txt")" "644"
  # 接收器层级的 TOCTOU 收口：预检通过后、open 前被换成悬空链接 → O_NOFOLLOW 得 ELOOP，不 O_CREAT、不新建文件
  ( source "${SCRIPT}" >/dev/null 2>&1; ln -s "${T}/victimdir/late_target.txt" "${T}/late.log"; printf 'late-line\n' | /usr/bin/perl -e "${LOG_SINK_PL}" "${T}/late.log" 1000 >/dev/null 2>"${T}/late.err"; echo "rc=$?" > "${T}/out_late" )
  eq  "T13 接收器对悬空链接 O_NOFOLLOW 拒绝后正常退出（行为级）" "$(cat "${T}/out_late")" "rc=0"
  eq  "T13 接收器未在悬空链接目标处新建文件（行为级）" "$(if [[ -e "${T}/victimdir/late_target.txt" || -L "${T}/victimdir/late_target.txt" ]]; then echo created; else echo absent; fi)" "absent"
  has "T13 接收器 stderr 报 O_NOFOLLOW/ELOOP（行为级）" "Too many levels of symbolic links" "${T}/late.err"
else
  echo "SKIP  T13 行为级（需 root；数字 uid 1000 代表调用者）"
fi
# ---------------------------------------------------------------------------
# T14 提权写盘镜像 fd 钉死（CR-050，D1084）：确认/复验通过后不再让 dd 按路径重开 ${IMAGE}。
# 旧写法 `dd if="${IMAGE}" of="${raw}" ...` 在 verify_image 之后重新按路径打开镜像：同 uid 把 ${IMAGE} 换成
# 符号链接（如指向 root-only 文件）或另一份同大小镜像时 root 的 dd 读走替换对象。现在 perl 喂给器（IMG_FEED_PL）
# 一次 O_RDONLY|O_NOFOLLOW|O_NONBLOCK 打开 + stat 普通文件 + 大小 == 快照 + 同一 fd 重算 SHA-256 == 快照，
# 全过才把同一 fd dup 到 stdin 再 exec dd。
# ---------------------------------------------------------------------------
T="${WORK}/t14"
mkdir -p "${T}"
eq  "T14 旧「dd if=\${IMAGE}」直读已移除（0 处）" "$(grep -cF 'dd if="${IMAGE}" of="${raw}"' "${SCRIPT}")" "0"
has "T14 写盘改走 perl 镜像喂给器" 'feed_out="$("${perl_feed}" -e "${IMG_FEED_PL}" -- "${IMAGE}" "${raw}" "${EXPECTED_SHA}" "${EXPECTED_SIZE}" "${dd_bin}" 2>&9)" || dd_rc=$?' "${SCRIPT}"
has "T14 无 perl 拒绝写入" 'die "缺少 perl，无法在写入前复核安装镜像（已拒绝写入）"' "${SCRIPT}"
has "T14 perl 打开带 O_NOFOLLOW|O_NONBLOCK" 'if (!sysopen($fh, $img, $o_rdonly | $o_nofollow | $o_nonblock)) {' "${SCRIPT}"
has "T14 perl stat 要求普通文件" 'if (!@st || ($st[2] & 0170000) != 0100000) { _feed_fail("安装镜像不是普通文件，拒绝写入"); }' "${SCRIPT}"
has "T14 perl 大小快照复核" 'if ($st[7] != $want_size) {' "${SCRIPT}"
has "T14 perl 同一 fd 重算 SHA-256 复核" 'if ($dig->hexdigest ne $want_sha) { _feed_fail("写入前镜像内容与已校验 SHA-256 不一致（可能被替换），拒绝写入"); }' "${SCRIPT}"
has "T14 perl 回卷后把同一 fd dup 到 stdin" 'if (!open(STDIN, "<&", $fh)) { _feed_fail("镜像 fd 重定向失败，拒绝写入"); }' "${SCRIPT}"
has "T14 perl exec dd（无 if=，读 stdin）" 'exec { $dd_bin } $dd_bin, ("of=" . $dev), "bs=1048576";' "${SCRIPT}"
has "T14 失败原因经 die 进日志/诊断" 'die "${feed_out:-dd 写入失败}"' "${SCRIPT}"
PERL_BIN="$(command -v perl 2>/dev/null || true)"
if [[ "$(id -u)" -eq 0 && -n "${PERL_BIN}" && -x "${PERL_BIN}" ]] && "${PERL_BIN}" -MDigest::SHA -e 1 >/dev/null 2>&1; then
  ( source "${SCRIPT}" >/dev/null 2>&1; printf '%s' "${IMG_FEED_PL}" ) > "${T}/feed.pl"
  IMG="${T}/img.bin"; dd if=/dev/urandom of="${IMG}" bs=1024 count=96 status=none
  SZ="$(stat -c %s "${IMG}")"; SHA="$(sha256sum < "${IMG}" | awk '{print $1}')"
  printf 'TOP-SECRET-ROOTONLY-D1084\n' > "${T}/secret.txt"
  "${PERL_BIN}" "${T}/feed.pl" "${IMG}" "${T}/dev_ok.bin" "${SHA}" "${SZ}" /bin/dd >"${T}/out_ok" 2>/dev/null
  eq "T14 perl 正向写入 rc=0" "$?" "0"
  if cmp -s "${IMG}" "${T}/dev_ok.bin"; then ok "T14 perl 正向写入内容 == 镜像"; else bad "T14 perl 正向写入内容 == 镜像"; fi
  ln -s "${T}/secret.txt" "${T}/link.img"
  "${PERL_BIN}" "${T}/feed.pl" "${T}/link.img" "${T}/dev_link.bin" "${SHA}" "${SZ}" /bin/dd >"${T}/out_link" 2>/dev/null; RC_L=$?
  eq "T14 perl 符号链接镜像 rc=2" "${RC_L}" "2"
  has "T14 perl 符号链接被拒原因" "无法安全打开安装镜像（不跟随符号链接）" "${T}/out_link"
  eq "T14 perl 符号链接被拒不碰设备" "$(if [[ -e "${T}/dev_link.bin" ]]; then echo exists; else echo absent; fi)" "absent"
  mkfifo "${T}/fifo.img"
  timeout 5 "${PERL_BIN}" "${T}/feed.pl" "${T}/fifo.img" "${T}/dev_fifo.bin" "${SHA}" "${SZ}" /bin/dd >"${T}/out_fifo" 2>/dev/null; RC_F=$?
  eq "T14 perl FIFO 镜像 rc=2（不阻塞、不被 timeout 杀）" "${RC_F}" "2"
  has "T14 perl FIFO 被拒原因" "安装镜像不是普通文件" "${T}/out_fifo"
  cp -f "${IMG}" "${T}/other.img"; printf 'X' | dd of="${T}/other.img" bs=1 seek=0 conv=notrunc status=none
  "${PERL_BIN}" "${T}/feed.pl" "${T}/other.img" "${T}/dev_other.bin" "${SHA}" "${SZ}" /bin/dd >"${T}/out_other" 2>/dev/null; RC_O=$?
  eq "T14 perl 同大小异内容 rc=2" "${RC_O}" "2"
  has "T14 perl 同大小异内容被拒原因" "写入前镜像内容与已校验 SHA-256 不一致（可能被替换），拒绝写入" "${T}/out_other"
  head -c 100 "${IMG}" > "${T}/short.img"
  "${PERL_BIN}" "${T}/feed.pl" "${T}/short.img" "${T}/dev_short.bin" "${SHA}" "${SZ}" /bin/dd >"${T}/out_short" 2>/dev/null; RC_S=$?
  eq "T14 perl 大小不符 rc=2" "${RC_S}" "2"
  has "T14 perl 大小不符被拒原因" "写入前镜像大小（100）与已校验快照（${SZ}）不一致" "${T}/out_short"
  "${PERL_BIN}" "${T}/feed.pl" "${IMG}" "${T}/dev_bad.bin" "not-a-sha" "${SZ}" /bin/dd >"${T}/out_badsha" 2>/dev/null; RC_B=$?
  eq "T14 perl SHA 快照格式非法 rc=2" "${RC_B}" "2"
  has "T14 perl SHA 快照格式非法被拒原因" "已校验镜像 SHA-256 快照无效" "${T}/out_badsha"
  # 钉死之后换路径无效：shim dd 在 exec 前把 ${IMAGE} 换成指向 secret 的符号链接，dd 仍从已钉死的 stdin fd 读原镜像
  mkdir -p "${T}/shim"
  cat > "${T}/shim/dd" <<EOF
#!/usr/bin/env bash
mv -f "${IMG}" "${IMG}.moved" && ln -s "${T}/secret.txt" "${IMG}"
exec /bin/dd "\$@"
EOF
  chmod 755 "${T}/shim/dd"
  "${PERL_BIN}" "${T}/feed.pl" "${IMG}" "${T}/dev_shim.bin" "${SHA}" "${SZ}" "${T}/shim/dd" >"${T}/out_shim" 2>/dev/null; RC_H=$?
  eq "T14 perl 钉死后换路径仍可写完 rc=0" "${RC_H}" "0"
  if cmp -s "${IMG}.moved" "${T}/dev_shim.bin"; then ok "T14 perl 钉死后设备内容 == 原镜像（非替换对象）"; else bad "T14 perl 钉死后设备内容 == 原镜像（非替换对象）"; fi
  if ! grep -q "TOP-SECRET" "${T}/dev_shim.bin" 2>/dev/null; then ok "T14 perl 钉死后设备未写入替换对象（secret）"; else bad "T14 perl 钉死后设备未写入替换对象（secret）"; fi
else
  echo "SKIP  T14 行为级（需 root 与带 Digest::SHA 的 perl）"
fi

# ---------------------------------------------------------------------------
# T9 CLI 回归（不依赖 mock osascript；走真实 Perl 校验器）
# ---------------------------------------------------------------------------
eq "T9 --version" "$(bash "${SCRIPT}" --version 2>/dev/null)" "shuyuan-usb-maker (macOS) 2.3.1"
bash "${SCRIPT}" --check-image "${FIX_GOOD}" >/dev/null 2>&1
eq "T9 好镜像 --check-image rc=0" "$?" "0"
bash "${SCRIPT}" --check-image "${FIX_BAD}" >/dev/null 2>&1
eq "T9 坏备份头 --check-image rc=1" "$?" "1"
bash -n "${SCRIPT}"
eq "T9 bash -n 语法" "$?" "0"

printf '\n== macOS 铸简台流程测试：%d PASS, %d FAIL ==\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]