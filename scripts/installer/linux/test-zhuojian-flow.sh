#!/usr/bin/env bash
# 铸简台（Linux zenity 四幕向导）无头流程测试。
#
# 用 mock zenity（按队列应答）+ 设备函数桩驱动 zj_gui_main，验证：
#   - 四幕顺序与白话文案（选玉 → 验卷 → 铭刻 → 封验）；
#   - 朱砂确认默认焦点在【止 · 取消】；确认页点【止】回到验卷幕；
#   - 失败兜底页给白话 + 诊断码（E01–E09）与【重试】【换一个 U 盘】【保存诊断】【安全退出】；
#     选【换一个 U 盘】回到选盘幕；写失败选【重试】回到确认幕；
#     选【保存诊断】把诊断写进本机状态目录（600 权限、只写本地）并弹窗显示路径，
#     目录不可写时给白话提示；
#   - 无 U 盘时【刷新】；坏镜像→选其他镜像→好镜像；设备预检失败（已挂载 → E02）；
#   - 弹窗文案禁词扫描（不出现 /dev/sdX、DD、ISO、GPT、EF00、GRUB、INSTALL、CSM、UEFI…）；
#   - CLI 回归：--version / --check-image（好镜像 rc=0、坏备份头 rc=1）。
#
# 不触碰任何真实块设备：check_device / verify_device_identity /
# check_image_not_on_target 与写入子进程全部换成桩；只有 verify_image 用真实 fixture。
# 用法: bash scripts/installer/linux/test-zhuojian-flow.sh [good.img] [bad.img]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${HERE}/shuyuan-usb-maker.sh"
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

py_call_has() {  # logfile 文本片段 flag：含该片段的弹窗调用里是否带 flag
  python3 - "$1" "$2" "$3" <<'PY'
import sys
log, needle, flag = sys.argv[1], sys.argv[2], sys.argv[3]
blocks = open(log, encoding="utf-8", errors="replace").read().split("===CALL===\n")
for b in blocks:
    if needle in b:
        sys.exit(0 if flag in b.split("\n") else 1)
sys.exit(2)
PY
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sy-zj-test.XXXXXX")" || { echo "mktemp 失败" >&2; exit 2; }
if [[ "${ZJ_TEST_KEEP:-0}" == "1" ]]; then echo "WORK(kept)=${WORK}"; else trap 'rm -rf -- "${WORK}"' EXIT; fi

mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/zenity" <<'EOF'
#!/usr/bin/env bash
# mock zenity：记录全部参数；按 ZENITY_QUEUE 文件第一行（kind<TAB>arg）应答。
log="${ZENITY_LOG:?}"
q="${ZENITY_QUEUE:?}"
{
  printf '===CALL===\n'
  for a in "$@"; do printf '%s\n' "$a"; done
} >> "$log"
mode=""
for a in "$@"; do
  case "$a" in
    --radiolist)      mode=radiolist ;;
    --list)           mode=list ;;
    --question)       mode=question ;;
    --file-selection) mode=file ;;
    --progress)       mode=progress ;;
    --info)           mode=info ;;
    --error)          mode=error ;;
  esac
done
if [[ ! -s "$q" ]]; then
  printf 'QUEUE-EMPTY mode=%s\n' "$mode" >> "$log"
  exit 97
fi
IFS=$'\t' read -r qkind qarg < "$q"
tail -n +2 "$q" > "$q.next" 2>/dev/null && mv -f "$q.next" "$q"
if [[ "$qkind" != "$mode" ]]; then
  printf 'KIND-MISMATCH want=%s got=%s arg=%s\n' "$qkind" "$mode" "$qarg" >> "$log"
  exit 98
fi
case "$mode" in
  progress)   cat >/dev/null; exit 0 ;;
  question)   if [[ "$qarg" == ok ]]; then exit 0; else exit 1; fi ;;
  info|error) if [[ "$qarg" == close ]]; then exit 1; else exit 0; fi ;;
  radiolist|list|file)
    if [[ "$qarg" == __cancel__ ]]; then exit 1; fi
    printf '%s\n' "$qarg"; exit 0 ;;
  *) exit 96 ;;
esac
EOF
chmod 755 "${WORK}/bin/zenity"

cat > "${WORK}/stubs.sh" <<'EOF'
# 设备/写入桩：不碰真实块设备。函数名与真实函数一致，source 之后覆盖。
enum_usb_disks() {
  local r
  for r in "${TEST_USB_ROWS[@]}"; do printf '%s\n' "$r"; done
}
check_device() {
  [[ -n "${DEVICE}" ]] || die "必须指定 --device"
  if [[ -n "${TEST_CHECK_DEVICE_FAIL:-}" ]]; then die "${TEST_CHECK_DEVICE_FAIL}"; fi
  DEVICE_BYTES="${TEST_DEVICE_BYTES:-68719476736}"
  DEVICE_ID="path=${DEVICE}|size=${DEVICE_BYTES}|serial=SN-TEST"
}
verify_device_identity() { return 0; }
check_image_not_on_target() { return 0; }
zj_spawn_writer() {
  local logf="$1"
  if [[ -n "${TEST_WRITE_FAIL_LINE:-}" ]]; then
    printf '[2026-01-01 00:00:00] FAIL %s\n' "${TEST_WRITE_FAIL_LINE}" >> "${logf}"
  fi
  ( exit "${TEST_WRITE_RC:-0}" ) &
  ZJ_CHILD_PID=$!
  return 0
}
EOF

# 在子 shell 里跑一次铸简台流程：$1=工作目录 $2=队列文件内容（printf 格式）；其余环境变量由调用方 export。
run_flow() {
  local t="$1" qspec="$2"
  mkdir -p "${t}"
  printf '%b' "${qspec}" > "${t}/queue"
  (
    cd "${HERE}" || exit 90
    export PATH="${WORK}/bin:${PATH}" DISPLAY=:0 \
           ZENITY_LOG="${t}/calls.log" ZENITY_QUEUE="${t}/queue" \
           XDG_STATE_HOME="${TEST_XDG_STATE_HOME:-${t}/state}" \
           SHUYUAN_USB_MAKER_LOG="${t}/usb.log"
    # shellcheck disable=SC1090
    source "${SCRIPT}"
    set +eu
    # shellcheck disable=SC1091
    source "${WORK}/stubs.sh"
    # source 脚本时顶层会把 IMAGE 重置为空（CLI 默认行为），所以镜像路径在 source 后再灌入。
    IMAGE="${TEST_IMAGE:-}"
    zj_gui_main
  ) >/dev/null 2>&1
}

# 文案禁词：弹窗里不出现工程术语；/dev/sdX 只允许作为隐藏列的取值（mock 会把它原样记进日志）。
BANNED='(^|[^A-Za-z])(DD|ISO|GPT|EF00|GRUB|INSTALL|CSM|UEFI|SELinux)([^A-Za-z]|$)|/dev/|Secure Boot'
banned_scan() {  # name calls.log
  local hit
  hit="$(grep -v '^/dev/' "$2" | grep -nE "${BANNED}" | head -n 3)"
  if [[ -z "${hit}" ]]; then ok "$1"; else bad "$1 [命中: ${hit}]"; fi
}

# ---------------------------------------------------------------------------
# T1 全流程成功（单可用盘自动预选 → 用默认镜像 → 确认 → 进度 → 完成）
# ---------------------------------------------------------------------------
T="${WORK}/t1"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tok\nprogress\t-\nquestion\tok\n'
)
RC=$?
eq   "T1 全流程退出码 0" "${RC}" "0"
has  "T1 幕一 选玉标题" "第一步 · 选择 U 盘（选玉）" "${T}/calls.log"
has  "T1 幕一 列出 U 盘型号" "Aigo U312 USB Device" "${T}/calls.log"
has  "T1 幕一 容量白话" "58.59 GiB" "${T}/calls.log"
eq   "T1 幕一 单盘默认预选一次" "$(grep -c '^TRUE$' "${T}/calls.log")" "1"
has  "T1 幕一 按钮文案" "下一步 · 选好了" "${T}/calls.log"
has  "T1 幕二 验卷标题" "第二步 · 选择安装镜像（验卷）" "${T}/calls.log"
has  "T1 幕二 镜像正常白话" "镜像检查通过" "${T}/calls.log"
has  "T1 幕三 铭刻标题" "第三步 · 开始制作（铭刻）" "${T}/calls.log"
has  "T1 幕三 朱砂警示" "将清空这只 U 盘的全部数据" "${T}/calls.log"
has  "T1 幕三 确认按钮" "准 · 开始制作" "${T}/calls.log"
has  "T1 幕三 取消按钮" "止 · 取消" "${T}/calls.log"
if py_call_has "${T}/calls.log" "将清空这只 U 盘" "--default-cancel"; then
  ok "T1 幕三 确认弹窗默认焦点在【止】"
else
  bad "T1 幕三 确认弹窗默认焦点在【止】"
fi
has  "T1 进度 提示勿拔盘" "请勿拔出 U 盘" "${T}/calls.log"
has  "T1 幕四 封验标题" "第四步 · 制作完成（封验）" "${T}/calls.log"
has  "T1 幕四 就绪白话" "启动盘已就绪，请拔出 U 盘" "${T}/calls.log"
has  "T1 幕四 安全启动白话提示" "若主板设置里开着“安全启动”" "${T}/calls.log"
hasnt "T1 无失败兜底页" "怎么处理" "${T}/calls.log"
eq   "T1 进度弹窗不可取消" "$(grep -c '^--no-cancel$' "${T}/calls.log")" "1"
banned_scan "T1 弹窗文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T2 确认页点【止】→ 回验卷幕（不写入），再确认 → 完成
# ---------------------------------------------------------------------------
T="${WORK}/t2"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tcancel\nquestion\tok\nquestion\tok\nprogress\t-\nquestion\tok\n'
)
RC=$?
eq  "T2 退出码 0" "${RC}" "0"
eq  "T2 验卷幕出现两次（点【止】后回到验卷）" "$(grep -c '第二步 · 选择安装镜像（验卷）' "${T}/calls.log")" "2"
eq  "T2 确认幕出现两次" "$(grep -c '第三步 · 开始制作（铭刻）' "${T}/calls.log")" "2"
eq  "T2 只启动过一次写入进度" "$(grep -c '^--progress$' "${T}/calls.log")" "1"
has "T2 最终完成" "第四步 · 制作完成（封验）" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T3 写后读回校验失败 → 兜底页白话 + E05 → 选【换一个 U 盘】→ 回幕一 → 取消
# ---------------------------------------------------------------------------
T="${WORK}/t3"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_WRITE_RC=1 TEST_WRITE_FAIL_LINE='读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tok\nprogress\t-\nlist\tswap\nradiolist\t__cancel__\n'
)
RC=$?
eq   "T3 退出码 0（用户取消选盘）" "${RC}" "0"
has  "T3 兜底白话（读回校验）" "读回校验没有通过" "${T}/calls.log"
has  "T3 诊断码 E05" "E05" "${T}/calls.log"
has  "T3 兜底页选项 有【重试】" "重试" "${T}/calls.log"
has  "T3 兜底页选项 有【换一个 U 盘】" "换一个 U 盘" "${T}/calls.log"
has  "T3 兜底页选项 有【保存诊断】" "保存诊断" "${T}/calls.log"
has  "T3 兜底页选项 有【安全退出】" "安全退出" "${T}/calls.log"
eq   "T3 选【换一个 U 盘】后回到幕一" "$(grep -c '^--radiolist$' "${T}/calls.log")" "2"
hasnt "T3 未显示完成页" "第四步 · 制作完成" "${T}/calls.log"
banned_scan "T3 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T4 设备预检失败（已挂载）→ E02 → 选【重试】→ 仍失败 → 选【安全退出】
# ---------------------------------------------------------------------------
T="${WORK}/t4"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_CHECK_DEVICE_FAIL='/dev/sdz 或其分区当前已挂载，请先卸载（umount）后重试'
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nlist\tretry\nlist\texit\n'
)
RC=$?
eq   "T4 退出码 0" "${RC}" "0"
has  "T4 兜底白话（被占用）" "U 盘正被其他程序使用" "${T}/calls.log"
has  "T4 诊断码 E02" "E02" "${T}/calls.log"
eq   "T4 【重试】后再次出现兜底页" "$(grep -c '^--list$' "${T}/calls.log")" "2"
hasnt "T4 预检失败不进确认页" "将清空这只 U 盘" "${T}/calls.log"
hasnt "T4 预检失败不进进度页" "请勿拔出 U 盘" "${T}/calls.log"
hasnt "T4 未显示完成页" "第四步 · 制作完成" "${T}/calls.log"
banned_scan "T4 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T5 没插 U 盘 → 提示【刷新】/【安全退出】→ 点安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t5"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=()
  run_flow "${T}" 'question\tcancel\n'
)
RC=$?
eq   "T5 退出码 0" "${RC}" "0"
has  "T5 无 U 盘白话" "未发现可用的 U 盘" "${T}/calls.log"
has  "T5 有【刷新】按钮" "刷新" "${T}/calls.log"
eq   "T5 无 U 盘时不弹选盘列表" "$(grep -c '^--radiolist$' "${T}/calls.log")" "0"

# ---------------------------------------------------------------------------
# T6 默认镜像是坏的 → 白话提示 → 选其他镜像 → 文件选择器选中好镜像 → 完成
# ---------------------------------------------------------------------------
T="${WORK}/t6"
(
  export TEST_IMAGE="${FIX_BAD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  run_flow "${T}" "radiolist\t/dev/sdz\nquestion\tok\nfile\t${FIX_GOOD}\nquestion\tok\nquestion\tok\nprogress\t-\nquestion\tok\n"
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
# T7 容量不足（U 盘 1 MB < 镜像 6.3 MB）→ E03 → 选【换一个 U 盘】→ 取消
# ---------------------------------------------------------------------------
T="${WORK}/t7"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_DEVICE_BYTES=1000000
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nlist\tswap\nradiolist\t__cancel__\n'
)
RC=$?
eq   "T7 退出码 0" "${RC}" "0"
has  "T7 容量不足白话" "U 盘容量小于安装镜像" "${T}/calls.log"
has  "T7 诊断码 E03" "E03" "${T}/calls.log"
hasnt "T7 容量不足不进确认页" "将清空这只 U 盘" "${T}/calls.log"
banned_scan "T7 失败页文案无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T9 写失败（E05）→ 失败页选【保存诊断】→ 弹窗显示路径 → 回到失败页 → 换盘 → 取消
# ---------------------------------------------------------------------------
T="${WORK}/t9"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_WRITE_RC=1 TEST_WRITE_FAIL_LINE='读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tok\nprogress\t-\nlist\tdiag\ninfo\tok\nlist\tswap\nradiolist\t__cancel__\n'
)
RC=$?
eq   "T9 退出码 0（保存诊断后换盘再取消）" "${RC}" "0"
has  "T9 失败页有【保存诊断】选项" "保存诊断" "${T}/calls.log"
has  "T9 保存后弹窗告知已保存" "诊断信息已保存：" "${T}/calls.log"
has  "T9 弹窗声明只存本地不上传" "不会自动上传" "${T}/calls.log"
eq   "T9 保存诊断后回到失败页（失败列表出现两次）" "$(grep -c '^--list$' "${T}/calls.log")" "2"
DIAG_DIR="${T}/state/shuyuan-usb-maker/diag"
eq   "T9 诊断文件只生成 1 份" "$(find "${DIAG_DIR}" -maxdepth 1 -name 'zhuojian-*.txt' -type f 2>/dev/null | wc -l)" "1"
DIAG_FILE="$(find "${DIAG_DIR}" -maxdepth 1 -name 'zhuojian-*.txt' -type f 2>/dev/null | head -n 1 || true)"
if [[ -n "${DIAG_FILE}" && -f "${DIAG_FILE}" ]]; then ok "T9 诊断文件已生成"; else bad "T9 诊断文件已生成"; DIAG_FILE=/dev/null; fi
has  "T9 弹窗显示诊断文件路径" "$(basename -- "${DIAG_FILE}")" "${T}/calls.log"
has  "T9 诊断含版本" "版本: 2.3.1" "${DIAG_FILE}"
has  "T9 诊断含诊断码" "诊断码: E05" "${DIAG_FILE}"
has  "T9 诊断含白话原因" "白话原因: 读回校验没有通过" "${DIAG_FILE}"
has  "T9 诊断含原始原因" "原始原因: 读回校验不一致: src=aaaa dst=bbbb" "${DIAG_FILE}"
has  "T9 诊断含所选 U 盘" "所选 U 盘: /dev/sdz" "${DIAG_FILE}"
has  "T9 诊断含 U 盘身份" "U 盘身份: path=/dev/sdz|size=68719476736|serial=SN-TEST" "${DIAG_FILE}"
has  "T9 诊断含镜像文件名" "usb-fixture.img" "${DIAG_FILE}"
if grep -Eq '^镜像 SHA-256: [0-9a-f]{64}$' "${DIAG_FILE}"; then ok "T9 诊断含镜像 SHA-256"; else bad "T9 诊断含镜像 SHA-256"; fi
has  "T9 诊断含最近日志段" "最近日志（末尾 60 行）" "${DIAG_FILE}"
has  "T9 诊断日志含失败行" "FAIL 读回校验不一致" "${DIAG_FILE}"
eq   "T9 诊断文件权限 600" "$(stat -c '%a' "${DIAG_FILE}" 2>/dev/null)" "600"
banned_scan "T9 失败页与保存诊断弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T10 诊断目录不可写（/proc 下建不了目录）→ 白话提示 + 诊断码 → 回失败页 → 安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t10"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_WRITE_RC=1 TEST_WRITE_FAIL_LINE='读回校验不一致: src=aaaa dst=bbbb'
  export TEST_XDG_STATE_HOME='/proc/sy-zj-no-such-state'
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tok\nprogress\t-\nlist\tdiag\ninfo\tok\nlist\texit\n'
)
RC=$?
eq   "T10 退出码 0" "${RC}" "0"
has  "T10 保存失败白话提示" "没能保存诊断文件" "${T}/calls.log"
has  "T10 保存失败提示诊断码" "诊断码：E05" "${T}/calls.log"
eq   "T10 保存失败后回到失败页并可选安全退出" "$(grep -c '^--list$' "${T}/calls.log")" "2"
hasnt "T10 未显示完成页" "第四步 · 制作完成" "${T}/calls.log"
banned_scan "T10 失败页与保存失败弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T11 诊断目录被换成符号链接 → fail-closed 不跟随写链外；白话提示 → 安全退出
# ---------------------------------------------------------------------------
T="${WORK}/t11"
mkdir -p "${T}/state/shuyuan-usb-maker" "${T}/evil"
ln -s "${T}/evil" "${T}/state/shuyuan-usb-maker/diag"
(
  export TEST_IMAGE="${FIX_GOOD}"
  export TEST_USB_ROWS=($'/dev/sdz\tAigo U312 USB Device\t62914560000\tSN0001\tusb')
  export TEST_WRITE_RC=1 TEST_WRITE_FAIL_LINE='读回校验不一致: src=aaaa dst=bbbb'
  run_flow "${T}" 'radiolist\t/dev/sdz\nquestion\tok\nquestion\tok\nprogress\t-\nlist\tdiag\ninfo\tok\nlist\texit\n'
)
RC=$?
eq   "T11 退出码 0" "${RC}" "0"
has  "T11 符号链接目录被拒并白话提示" "没能保存诊断文件" "${T}/calls.log"
eq   "T11 未向链接目标写任何文件" "$(find "${T}/evil" -mindepth 1 2>/dev/null | wc -l)" "0"
eq   "T11 状态目录下未生成诊断文件" "$(find "${T}/state" -name 'zhuojian-*.txt' 2>/dev/null | wc -l)" "0"
if [[ -L "${T}/state/shuyuan-usb-maker/diag" ]]; then ok "T11 原有符号链接未被替换"; else bad "T11 原有符号链接未被替换"; fi
banned_scan "T11 失败页与保存失败弹窗无工程术语" "${T}/calls.log"

# ---------------------------------------------------------------------------
# T12 提权链（CR-034）：pkexec 不再直接执行用户可写脚本/校验器，改 /bin/bash -c 固定快照启动器
# ---------------------------------------------------------------------------
T="${WORK}/t12"
mkdir -p "${T}"
has   "T12 提权经 /bin/bash -c 启动器" '/bin/bash -c "$(zj_elev_launcher)" sy-elev' "${SCRIPT}"
hasnt "T12 pkexec 不再直接执行 SELF" '"${pkexec_bin}" "${SELF}" --device' "${SCRIPT}"
has   "T12 提权参数带脚本摘要与调用者 uid" '"${SELF}" "${self_sha}" "${verify_py}" "${py_sha}" "$(id -u)"' "${SCRIPT}"
has   "T12 启动器注入 --verify-py 与摘要后转交原参数" '--verify-py "$d/shuyuan-verify-image.py" --verify-py-sha "$P4" "$@"' "${SCRIPT}"
has   "T12 启动器校验脚本路径属主/权限" 'pathok "$P_SELF" "$caller"' "${SCRIPT}"
has   "T12 启动器对副本复核脚本摘要" '[ "$h1" != "$P_SHA" ]' "${SCRIPT}"
has   "T12 启动器对副本复核校验器摘要" '[ "$h2" != "$P_PYSHA" ]' "${SCRIPT}"
has   "T12 root 侧复核校验器摘要（verify_py_setup_elevated → die VERIFY_ERR）" 'die "${VERIFY_ERR}"' "${SCRIPT}"
has   "T12 main 解析 --verify-py-sha" '--verify-py-sha) [[ $# -ge 2 ]]' "${SCRIPT}"
has   "T12 提权失败翻译为诊断码 E10" '*elevated-refused*' "${SCRIPT}"
has   "T12 快照副本身份退出清快照目录" 'sy-elev.*) trap' "${SCRIPT}"
( source "${SCRIPT}" >/dev/null 2>&1; zj_elev_launcher ) > "${T}/launcher.sh" 2>/dev/null
bash -n "${T}/launcher.sh"
eq    "T12 提权启动器 bash -n 语法" "$?" "0"
has   "T12 启动器含 pathok 函数" 'pathok() {' "${T}/launcher.sh"
has   "T12 启动器含摘要不符 exit 98" 'exit 98' "${T}/launcher.sh"
has   "T12 启动器含路径/身份不过 exit 99" 'exit 99' "${T}/launcher.sh"
has   "T12 启动器快照目录 0700 且落 /run（回落 /tmp）" 'mktemp -d /run/sy-elev.XXXXXX' "${T}/launcher.sh"
has   "T12 启动器属主只认 root 或调用者" '[ "$owner" = 0 ] || [ "$owner" = "$caller" ]' "${T}/launcher.sh"
has   "T12 启动器拒 world-writable 与文件组/其它写" '[ $((m & 022)) -ne 0 ] && return 1' "${T}/launcher.sh"
has   "T12 启动器取 PKEXEC_UID 优先" 'caller="${PKEXEC_UID:-$5}"' "${T}/launcher.sh"

# ---------------------------------------------------------------------------
# T13 提权子进程日志 fd 钉死（CR-035）→ O_NOFOLLOW 接收器（CR-041 收口残留）：
# --log 路径校验通过后，同 uid 换符号链接也不能让 root 按路径追加/改权限；打开对象改由
# python3 接收器 O_NOFOLLOW 一次定音（不 O_CREAT），bash 只拿管道写端，EXIT 时等接收器落盘。
# ---------------------------------------------------------------------------
T="${WORK}/t13"
mkdir -p "${T}"
has   "T13 root 侧日志改由 python3 接收器 O_NOFOLLOW 打开（不 O_CREAT）" 'flags = os.O_WRONLY | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)' "${SCRIPT}"
has   "T13 接收器 fstat 复核打开对象属主与普通文件" 'if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:' "${SCRIPT}"
has   "T13 接收器对日志 fd fchmod 0600" 'os.fchmod(fd, 0o600)' "${SCRIPT}"
has   "T13 接收器给日志 fd 设 FD_CLOEXEC" 'fcntl.fcntl(fd, fcntl.F_SETFD, fcntl.FD_CLOEXEC)' "${SCRIPT}"
eq    "T13 旧 bash 按路径 exec 9>> 打开已移除（0 处）" "$(grep -cF '{ exec 9>>"${LOG_FILE}"; }' "${SCRIPT}")" "0"
has   "T13 log() 写钉住的 fd" 'printf '\''%s\n'\'' "${line}" >&"${LOG_FD}"' "${SCRIPT}"
has   "T13 EXIT trap 先 log_sink_close 再清快照目录" 'log_sink_close; rm -rf -- "${SCRIPT_DIR}"' "${SCRIPT}"
if [[ "$(id -u)" -eq 0 ]]; then
  # 属主不是 PKEXEC_UID 的日志路径 → 丢弃（stderr-only）
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/bad.log"; : > "${LOG_FILE}"; PKEXEC_UID=99999; log_file_setup >/dev/null 2>&1; printf '%s|%s\n' "${LOG_FILE}" "${LOG_FD}" ) > "${T}/out_bad" 2>/dev/null
  eq  "T13 属主不是 PKEXEC_UID 的日志路径被丢弃（行为级）" "$(cat "${T}/out_bad")" "|"
  # 调用者自己的普通文件 → 接受、动态 LOG_FD（≥10，不再是固定 9）、接收器 chmod 600、日志经管道落盘
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/ok.log"; : > "${LOG_FILE}"; chown 1000 "${LOG_FILE}"; PKEXEC_UID=1000; log_file_setup >/dev/null 2>&1; FDV="${LOG_FD}"; log "probe-line" 2>/dev/null; log_sink_close; printf '%s|%s|%s\n' "${LOG_FILE}" "$([ -n "${FDV}" ] && [ "${FDV}" -ge 10 ] 2>/dev/null && echo dynamic || echo bad)" "$(stat -c %a "${LOG_FILE}")" ) > "${T}/out_ok" 2>/dev/null
  eq  "T13 调用者属主日志被接受并拿到动态管道 fd（≥10）/ 接收器 chmod 600（行为级）" "$(cat "${T}/out_ok")" "${T}/ok.log|dynamic|600"
  has "T13 日志经接收器落盘后文件可见（行为级）" "probe-line" "${T}/ok.log"
  # 校验后把路径换成指向 victim 的符号链接：管道/接收器不跟路径 → root 不再写 victim
  mkdir -p "${T}/victimdir"; printf 'ORIG\n' > "${T}/victimdir/victim.txt"; chmod 644 "${T}/victimdir/victim.txt"
  ( source "${SCRIPT}" >/dev/null 2>&1; LOG_FILE="${T}/sw.log"; : > "${LOG_FILE}"; chown 1000 "${LOG_FILE}"; PKEXEC_UID=1000; log_file_setup >/dev/null 2>&1
    rm -f "${LOG_FILE}"; ln -s "${T}/victimdir/victim.txt" "${LOG_FILE}"; log "after-swap-line" 2>/dev/null; log_sink_close ) >/dev/null 2>&1
  eq  "T13 校验后换符号链接：victim 未被追加（行为级）" "$(cat "${T}/victimdir/victim.txt")" "ORIG"
  eq  "T13 校验后换符号链接：victim 权限未变（行为级）" "$(stat -c %a "${T}/victimdir/victim.txt")" "644"
else
  echo "SKIP  T13 行为级（需 root；setpriv 测试用数字 uid 1000 代表调用者）"
fi

# ---------------------------------------------------------------------------
# T14 提权写盘镜像 fd 钉死（CR-050，D1084）：确认/复验通过后不再按路径重开 ${IMAGE} 给 dd。
# 旧写法 `dd if="${IMAGE}" ...` 在 verify_confirmed_image 之后重新按路径打开镜像：同 uid 把 ${IMAGE} 换成
# 符号链接（如指向 root-only 文件）或另一份同大小镜像时 root 的 dd 读走替换对象。现在 python3 优先用
# IMG_FEED_PY 一次 O_NOFOLLOW|O_NONBLOCK 打开 + fstat 普通文件 + 大小 + 同 fd SHA-256 复核后 dup2 到 stdin
# 再 exec dd；没有 python3 时降级 bash `exec {fd}<` + /proc/self/fd 复核 + dd if=/proc/self/fd/<fd>。
# ---------------------------------------------------------------------------
T="${WORK}/t14"
mkdir -p "${T}"
eq  "T14 旧「dd if=\${IMAGE}」直读已移除（0 处）" "$(grep -cF 'dd if="${IMAGE}" of="${DEVICE}"' "${SCRIPT}")" "0"
has "T14 写盘改走 write_verified_image" 'write_verified_image || die "dd 写入失败"' "${SCRIPT}"
has "T14 python 打开带 O_NOFOLLOW|O_NONBLOCK" 'flags = os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)' "${SCRIPT}"
has "T14 python fstat 要求普通文件" 'if not stat.S_ISREG(st.st_mode):' "${SCRIPT}"
has "T14 python 大小快照复核" 'if st.st_size != want_size:' "${SCRIPT}"
has "T14 python 同一 fd 重算 SHA-256 复核" 'if h.hexdigest() != want_sha:' "${SCRIPT}"
has "T14 python 复核通过后 dup2 到 stdin" 'os.dup2(fd, 0)' "${SCRIPT}"
has "T14 python exec dd 写设备（无 if= 参数，读 stdin）" 'os.execvp("dd", ["dd", "of=" + dev, "bs=4M", "conv=fsync", "status=progress"])' "${SCRIPT}"
has "T14 降级路径 bash 打开 fd + /proc/self/fd 复核" 'pin_image_fd_and_check "${fd}"' "${SCRIPT}"
has "T14 降级路径 dd 读 /proc/self/fd/<fd>" 'dd if="/proc/self/fd/${fd}" of="${DEVICE}" bs=4M conv=fsync status=progress' "${SCRIPT}"
has "T14 降级路径 readlink 复核打开的路径" 'real="$(readlink /proc/self/fd/"${fd}" 2>/dev/null || true)"' "${SCRIPT}"
if [[ "$(id -u)" -eq 0 ]] && command -v python3 >/dev/null 2>&1; then
  ( source "${SCRIPT}" >/dev/null 2>&1; printf '%s' "${IMG_FEED_PY}" ) > "${T}/feed.py"
  IMG="${T}/img.bin"; dd if=/dev/urandom of="${IMG}" bs=1024 count=96 status=none
  SZ="$(stat -c %s "${IMG}")"; SHA="$(sha256sum < "${IMG}" | awk '{print $1}')"
  printf 'TOP-SECRET-ROOTONLY-D1084\n' > "${T}/secret.txt"
  # 正向：正常镜像被安全喂给 dd，写出的设备内容 == 镜像
  python3 "${T}/feed.py" "${IMG}" "${T}/dev_ok.bin" "${SHA}" "${SZ}" >"${T}/out_ok" 2>/dev/null
  eq "T14 python 正向写入 rc=0" "$?" "0"
  if cmp -s "${IMG}" "${T}/dev_ok.bin"; then ok "T14 python 正向写入内容 == 镜像"; else bad "T14 python 正向写入内容 == 镜像"; fi
  # 打开前被换成符号链接（指向 root-only 文件）→ O_NOFOLLOW/复核拒绝，不写设备
  ln -s "${T}/secret.txt" "${T}/link.img"
  python3 "${T}/feed.py" "${T}/link.img" "${T}/dev_link.bin" "${SHA}" "${SZ}" >"${T}/out_link" 2>/dev/null; RC_L=$?
  eq "T14 python 符号链接镜像 rc=2" "${RC_L}" "2"
  has "T14 python 符号链接被拒原因" "无法安全打开安装镜像（不跟随符号链接）" "${T}/out_link"
  eq "T14 python 符号链接被拒不碰设备" "$(if [[ -e "${T}/dev_link.bin" ]]; then echo exists; else echo absent; fi)" "absent"
  # 打开前被换成 FIFO → O_NONBLOCK 立即返回，不阻塞
  mkfifo "${T}/fifo.img"
  timeout 5 python3 "${T}/feed.py" "${T}/fifo.img" "${T}/dev_fifo.bin" "${SHA}" "${SZ}" >"${T}/out_fifo" 2>/dev/null; RC_F=$?
  eq "T14 python FIFO 镜像 rc=2（不阻塞、不被 timeout 杀）" "${RC_F}" "2"
  has "T14 python FIFO 被拒原因" "安装镜像不是普通文件" "${T}/out_fifo"
  # 同大小不同内容（打开前被换成另一份镜像）→ 同一 fd SHA-256 复核拒绝
  cp -f "${IMG}" "${T}/other.img"; printf 'X' | dd of="${T}/other.img" bs=1 seek=0 conv=notrunc status=none
  python3 "${T}/feed.py" "${T}/other.img" "${T}/dev_other.bin" "${SHA}" "${SZ}" >"${T}/out_other" 2>/dev/null; RC_O=$?
  eq "T14 python 同大小异内容 rc=2" "${RC_O}" "2"
  has "T14 python 同大小异内容被拒原因" "写入前镜像内容与已校验 SHA-256 不一致（可能被替换），拒绝写入" "${T}/out_other"
  # 大小不符 → 拒绝
  head -c 100 "${IMG}" > "${T}/short.img"
  python3 "${T}/feed.py" "${T}/short.img" "${T}/dev_short.bin" "${SHA}" "${SZ}" >"${T}/out_short" 2>/dev/null; RC_S=$?
  eq "T14 python 大小不符 rc=2" "${RC_S}" "2"
  has "T14 python 大小不符被拒原因" "写入前镜像大小（100）与已校验快照（${SZ}）不一致" "${T}/out_short"
  # 钉死之后换路径无效：shim dd 在 exec 前把 ${IMAGE} 换成指向 secret 的符号链接，dd 仍从已钉死的 stdio fd 读原镜像
  mkdir -p "${T}/shim"
  cat > "${T}/shim/dd" <<EOF
#!/usr/bin/env bash
mv -f "${IMG}" "${IMG}.moved" && ln -s "${T}/secret.txt" "${IMG}"
exec /bin/dd "\$@"
EOF
  chmod 755 "${T}/shim/dd"
  PATH="${T}/shim:${PATH}" python3 "${T}/feed.py" "${IMG}" "${T}/dev_shim.bin" "${SHA}" "${SZ}" >"${T}/out_shim" 2>/dev/null; RC_H=$?
  eq "T14 python 钉死后换路径仍可写完 rc=0" "${RC_H}" "0"
  if cmp -s "${IMG}.moved" "${T}/dev_shim.bin"; then ok "T14 python 钉死后设备内容 == 原镜像（非替换对象）"; else bad "T14 python 钉死后设备内容 == 原镜像（非替换对象）"; fi
  if ! grep -q "TOP-SECRET" "${T}/dev_shim.bin" 2>/dev/null; then ok "T14 python 钉死后设备未写入替换对象（secret）"; else bad "T14 python 钉死后设备未写入替换对象（secret）"; fi
  # 降级路径（无 python3）单元：bash fd 复核正向/符号链接/同大小异内容（shim 已把 img.bin 换成链接，正向用副本）
  cp -f "${IMG}.moved" "${T}/pin_good.img"
  ( source "${SCRIPT}" >/dev/null 2>&1; set +e; IMAGE="${T}/pin_good.img"; IMAGE_SIZE="${SZ}"; IMAGE_SHA="${SHA}"; exec {fd}<"${IMAGE}"; pin_image_fd_and_check "${fd}" >/dev/null 2>&1; printf 'good=%s\n' "$?" ) > "${T}/pin1"
  has "T14 降级路径 pin 正向通过" "good=0" "${T}/pin1"
  ( source "${SCRIPT}" >/dev/null 2>&1; set +e; IMAGE="${T}/link.img"; IMAGE_SIZE="${SZ}"; IMAGE_SHA="${SHA}"; exec {fd}<"${T}/link.img"; pin_image_fd_and_check "${fd}" >/dev/null 2>&1; printf 'link=%s\n' "$?" ) > "${T}/pin2"
  has "T14 降级路径 pin 拒符号链接" "link=1" "${T}/pin2"
  ( source "${SCRIPT}" >/dev/null 2>&1; set +e; IMAGE="${T}/other.img"; IMAGE_SIZE="${SZ}"; IMAGE_SHA="${SHA}"; exec {fd}<"${T}/other.img"; pin_image_fd_and_check "${fd}" >/dev/null 2>&1; printf 'other=%s\n' "$?" ) > "${T}/pin3"
  has "T14 降级路径 pin 拒同大小异内容" "other=1" "${T}/pin3"
else
  echo "SKIP  T14 行为级（需 root 与 python3）"
fi

# ---------------------------------------------------------------------------
# T8 CLI 回归（不依赖 mock zenity）
# ---------------------------------------------------------------------------
eq "T8 --version" "$(bash "${SCRIPT}" --version 2>/dev/null)" "shuyuan-usb-maker (Linux) 2.3.1"
bash "${SCRIPT}" --check-image --image "${FIX_GOOD}" >/dev/null 2>&1
eq "T8 好镜像 --check-image rc=0" "$?" "0"
bash "${SCRIPT}" --check-image --image "${FIX_BAD}" >/dev/null 2>&1
eq "T8 坏备份头 --check-image rc=1" "$?" "1"
# D1081：镜像路径本身是符号链接时必须拒绝（与 common/shuyuan-verify-image.py、macOS、Windows 同口径）
T8D="${WORK}/t8"; mkdir -p "${T8D}"
SYMLINK_IMG="${T8D}/link-good.img"
rm -f "${SYMLINK_IMG}" && ln -s "${FIX_GOOD}" "${SYMLINK_IMG}"
bash "${SCRIPT}" --check-image --image "${SYMLINK_IMG}" >"${T8D}/link.out" 2>&1
eq "T8 符号链接镜像 --check-image rc=1" "$?" "1"
grep -q "镜像文件不能是符号链接" "${T8D}/link.out"
eq "T8 符号链接镜像 提示原因" "$?" "0"
# 父目录是符号链接、最终组件是普通文件 → 不在此列（readlink -f 规范化父目录后照常通过，不误伤）
mkdir -p "${T8D}/real" && cp -f "${FIX_GOOD}" "${T8D}/real/good.img"
ln -sfn "${T8D}/real" "${T8D}/linkdir"
bash "${SCRIPT}" --check-image --image "${T8D}/linkdir/good.img" >/dev/null 2>&1
eq "T8 父目录是符号链接（最终组件普通文件）--check-image rc=0" "$?" "0"
bash -n "${SCRIPT}"
eq "T8 bash -n 语法" "$?" "0"

printf '\n== 铸简台流程测试：%d PASS, %d FAIL ==\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]