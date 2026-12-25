#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 枢元 OS「营室」（安装器环境，文本/串口界面，无图形栈）
# 放在 install-yingshi.img 中，由安装器专用 GRUB 引导。
# 流程：校验内核版本 -> 加载同源 USB/SCSI 模块 -> 挂载并校验 U 盘载荷
#       -> 探测目标盘（只选 NVMe 整盘，不选 U 盘自身）-> 人工确认 INSTALL
#       -> sy-gpt 建 GPT（p1 EF00 / p2-p6 8300 / p7 8305）
#       -> dd 写分区镜像 -> 读回 SHA-256 -> 格式化空 userdata -> 提示重启。

PATH=/bin:/sbin:/usr/bin:/usr/sbin
export PATH

PROMPT_TAG="[sy-install]"
PAYLOAD=/mnt/payload
ESP_MNT=/mnt/esp
PAYLOAD_RW_MNT=/mnt/syusb
LOG_ROOT_NAME=SY-LOGS
# 底座 ramdisk 没有 /tmp；先建运行目录，失败则退回根目录，最后退回 /dev/null，
# 保证“日志不可写”绝不能反过来把安装器打死（: 是特殊内建，重定向失败会退出 shell）。
RUNDIR=/tmp
mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR=/
LOG_BUF="$RUNDIR/sy-install.log"
touch "$LOG_BUF" 2>/dev/null || LOG_BUF=/dev/null
REPORT_ID=""
REPORT_DIR=""
RP_RESULT=""
RP_REASON=""
TARGET=""
PAYLOAD_OK=0
PAYLOAD_DEV=""
AUTO_CONFIRM=0
KVER_EXPECT=6.6.76

# ---- 图形营室（sy-yingshi-ui）状态协议 ----
# init.sh 只写 /run/sy-ui.state，由 UI 进程渲染；UI 只写 /run/sy-ui.event，
# init.sh 收到 event 后才执行清盘/写引导等高危动作。文本/串口模式保持原样。
GUI=0
UI_PID=""
STATE_FILE=/run/sy-ui.state
EVENT_FILE=/run/sy-ui.event
FAIL_FILE=/run/sy-install.fail
PROGRESS_FILE=/run/sy-install.progress
UI_SCENE=boot
UI_TITLE=""
UI_SUBTITLE=""
UI_LINGSHU=""
UI_DISK_LINES=""
UI_TARGET=-1
UI_PROGRESS=0
UI_PHASE=0
UI_TARGET_LABEL=""
UI_REASON=""
UI_CODE=""
UI_OPTIONS=""
IN_INSTALL=0
TARGET_SECTORS=0
TARGET_MIB=0
REQ_FIXED_MIB=0
MIN_TARGET_MIB=0
# 图形前端存活看门狗：UI 进程异常退出时自动重启并按 /run/sy-ui.state 重绘当前幕；
# 同一幕连续失败达上限才走 ui_dead_fatal 兜底（绝不假成功、绝不越过“准”的确认）。
# 重启预算按幕独立计算：前几幕各出过一次故障，不会把后面正常幕的重启机会提前用光；
# 某一幕已重启 UI_RESTART_MAX 次仍退出，才判定该幕救不回来（D1053）。
UI_RESTARTS=0          # 整轮已重启总次数（仅诊断/日志）
UI_RESTART_MAX=2       # 每一幕各自的重启上限
UI_SCENE_RESTARTS=""   # 按幕计数列表，如 "disks=1 confirm=1"；无记录视为 0
UI_OUT_DEV=/dev/null
UI_EV=""
UI_KILL_SCENES=""
# 仅测试钩子内部状态：杀过图形前端后先挂起，等 ui_revive_ui 恢复成功再放下一次杀，
# 避免“kill 信号尚未送达时又判定存活”导致同一进程被重复计数。
UI_KILL_HOLD=0

now() {
    date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo unknown-time
}

log() {
    echo "$PROMPT_TAG $*"
    echo "$(now) $PROMPT_TAG $*" >> "$LOG_BUF" 2>/dev/null
}

# 图形模式下 stdout 已转到串口（或无串口时 /dev/null），仅用于串口留痕/测试断言。
ui_sleep() {
    usleep 100000 2>/dev/null || sleep 1
}

ui_reset_event() {
    [ "$GUI" = "1" ] || return 0
    rm -f "$EVENT_FILE" 2>/dev/null
}

ui_write_state() {
    [ -d /run ] || return 0
    _us_tmp="$STATE_FILE.tmp"
    {
        printf 'scene=%s\n' "$UI_SCENE"
        printf 'title=%s\n' "$UI_TITLE"
        printf 'subtitle=%s\n' "$UI_SUBTITLE"
        printf 'lingshu=%s\n' "$UI_LINGSHU"
        printf 'disks=%s\n' "$UI_DISK_LINES"
        printf 'target=%s\n' "$UI_TARGET"
        printf 'progress=%s\n' "$UI_PROGRESS"
        printf 'phase=%s\n' "$UI_PHASE"
        printf 'target_label=%s\n' "$UI_TARGET_LABEL"
        printf 'reason=%s\n' "$UI_REASON"
        printf 'code=%s\n' "$UI_CODE"
        printf 'options=%s\n' "$UI_OPTIONS"
        printf 'log=%s\n' "$LOG_BUF"
    } > "$_us_tmp" 2>/dev/null && mv -f "$_us_tmp" "$STATE_FILE" 2>/dev/null
}

# install 阶段进度：同时保存到文件，供重试/手动再试时恢复（UI 侧另有单调兜底）。
ui_progress() {
    [ "$GUI" = "1" ] || return 0
    UI_SCENE=install
    UI_PROGRESS="$1"
    UI_PHASE="$2"
    printf '%s %s\n' "$1" "$2" > "$PROGRESS_FILE" 2>/dev/null
    ui_write_state
}

ui_read_progress() {
    _rpp="$UI_PROGRESS"
    _rph="$UI_PHASE"
    if [ -f "$PROGRESS_FILE" ]; then
        { read -r _rpp _rph < "$PROGRESS_FILE"; } 2>/dev/null || true
    fi
    case "$_rpp" in ''|*[!0-9]*) _rpp="$UI_PROGRESS" ;; esac
    case "$_rph" in ''|*[!0-9]*) _rph="$UI_PHASE" ;; esac
    UI_PROGRESS="$_rpp"
    UI_PHASE="$_rph"
}

# 图形前端是否仍在运行。僵尸进程也算死：/proc/PID 目录对僵尸仍存在，要看 stat 第 3 字段。
ui_alive() {
    [ -n "$UI_PID" ] || return 1
    [ -r "/proc/$UI_PID/stat" ] || return 1
    _ua_stat=""
    IFS= read -r _ua_stat < "/proc/$UI_PID/stat" 2>/dev/null || return 1
    _ua_state=${_ua_stat#*) }
    _ua_state=${_ua_state%% *}
    [ -n "$_ua_state" ] || return 1
    [ "$_ua_state" != "Z" ] && [ "$_ua_state" != "X" ]
}

# 按幕重启计数（POSIX sh 无关联数组，用 "scene=n" 列表保存）：读/写 $1 对应幕的已重启次数。
ui_scene_restarts_get() {
    _srg_n=0
    for _srg_it in $UI_SCENE_RESTARTS; do
        case "$_srg_it" in
            "$1"=*) _srg_n="${_srg_it#*=}" ;;
        esac
    done
    case "$_srg_n" in ''|*[!0-9]*) _srg_n=0 ;; esac
    printf '%s\n' "$_srg_n"
}

ui_scene_restarts_set() {
    _srs_new=""
    _srs_seen=0
    for _srs_it in $UI_SCENE_RESTARTS; do
        case "$_srs_it" in
            "$1"=*) _srs_new="$_srs_new $1=$2"; _srs_seen=1 ;;
            *) _srs_new="$_srs_new $_srs_it" ;;
        esac
    done
    if [ "$_srs_seen" = "0" ]; then
        _srs_new="$_srs_new $1=$2"
    fi
    UI_SCENE_RESTARTS="$_srs_new"
}

# 看门狗：图形前端意外退出后自动重启（每一幕各自最多 UI_RESTART_MAX 次）。
# 新进程读 /run/sy-ui.state 重绘当前幕；事件协议不变（UI 只写 /run/sy-ui.event）。
ui_revive_ui() {
    _ru_old="$UI_PID"
    _ru_sc="$UI_SCENE"
    wait "$_ru_old" 2>/dev/null   # 回收僵尸；非子进程或已被回收时返回非零，忽略
    UI_PID=""
    _ru_n=$(ui_scene_restarts_get "$_ru_sc")
    if [ "$_ru_n" -ge "$UI_RESTART_MAX" ]; then
        log "WARN graphical UI exited again (pid=$_ru_old scene=$_ru_sc restarts=$_ru_n max=$UI_RESTART_MAX); giving up"
        return 1
    fi
    if [ ! -x /bin/sy-yingshi-ui ]; then
        log "WARN graphical UI exited (pid=$_ru_old scene=$_ru_sc) and /bin/sy-yingshi-ui is gone; giving up"
        return 1
    fi
    _ru_n=$((_ru_n + 1))
    ui_scene_restarts_set "$_ru_sc" "$_ru_n"
    UI_RESTARTS=$((UI_RESTARTS + 1))
    log "WARN graphical UI exited unexpectedly (pid=$_ru_old scene=$_ru_sc); restarting attempt=$_ru_n/$UI_RESTART_MAX"
    log "SY_UI_RESTART scene=$_ru_sc attempt=$_ru_n"
    /bin/sy-yingshi-ui >> "$UI_OUT_DEV" 2>&1 &
    UI_PID=$!
    ui_sleep
    ui_sleep
    ui_sleep
    if ! ui_alive; then
        log "WARN graphical UI restart attempt=$_ru_n did not stay alive"
        return 1
    fi
    log "SY_UI_RESTARTED scene=$_ru_sc attempt=$_ru_n pid=$UI_PID"
    UI_KILL_HOLD=0
    return 0
}

# 看门狗最终兜底：同一幕图形前端连续退出、重启也无法恢复。不假成功，不无限空等。
# - done 幕：安装已写后校验通过，只做安全关机（不自动重启，遵守“大政归位不自动重启”）。
# - 其它幕：写失败报告（ESP/载荷可写时）后安全关机，绝不越过“准”的物理点击去清盘。
ui_dead_fatal() {
    UI_PID=""
    GUI=0
    _udf_n=$(ui_scene_restarts_get "$UI_SCENE")
    log "SY_UI_DEAD_FATAL scene=$UI_SCENE restarts=$_udf_n"
    if [ "$UI_SCENE" = "done" ]; then
        log "SY_INSTALL_OK_UI_DEAD scene=done (install verified; safe poweroff, no auto-reboot)"
    else
        save_report fail "graphical UI exited repeatedly (scene=$UI_SCENE restarts=$_udf_n)" 2>/dev/null || true
    fi
    echo 1 > /proc/sys/kernel/printk 2>/dev/null || true
    ui_cleanup_mounts
    sync
    log "ui watchdog: safe poweroff after repeated graphical UI failure"
    poweroff -f
    sleep 5
    exit 1
}

# 仅测试用（内核命令行 sy.ui-kill-test=disks,done 或带次数 disks:3；与 sy.auto=1 同属 QEMU
# 冒烟钩子，正常启动不出现）：到达指定幕的等待点时杀一次图形前端，验证看门狗能自动拉起并按
# 状态文件重绘当前幕；scene:N 连杀 N 次，用来端到端触发重启用尽后的 ui_dead_fatal 兜底路径。
ui_selftest_maybe_kill() {
    [ -n "$UI_KILL_SCENES" ] || return 0
    [ "$UI_KILL_HOLD" = "0" ] || return 0
    _smk_fired=0
    _smk_new=""
    for _smk_t in $UI_KILL_SCENES; do
        _smk_sc="${_smk_t%%:*}"
        _smk_n="${_smk_t#*:}"
        case "$_smk_n" in ''|*[!0-9]*) _smk_n=1 ;; esac
        if [ "$_smk_fired" = "0" ] && [ "$_smk_sc" = "$UI_SCENE" ] && [ "$_smk_n" -gt 0 ]; then
            _smk_n=$((_smk_n - 1))
            _smk_fired=1
            UI_KILL_HOLD=1
            log "SY_UI_SELFTEST_KILL scene=$UI_SCENE pid=$UI_PID remaining=$_smk_n"
            kill -9 "$UI_PID" 2>/dev/null
            [ "$_smk_n" -gt 0 ] && _smk_new="$_smk_new ${_smk_sc}:${_smk_n}"
        else
            _smk_new="$_smk_new $_smk_t"
        fi
    done
    UI_KILL_SCENES="$_smk_new"
    return 0
}

# 等待 UI 事件：结果写入全局 UI_EV（返回 0=拿到事件，1=超时）。不用 $() 子 shell 调它——
# 否则看门狗重启后的新 UI_PID / UI_SCENE_RESTARTS 会丢在子 shell 里，父 shell 拿到的还是死 pid。
# 等待期间每次轮询都确认图形前端仍存活：异常退出→自动重启（ui_revive_ui），重启也失败→ui_dead_fatal。
ui_wait_event() {
    UI_EV=""
    _we_max="${1:-0}"
    _we_i=0
    while :; do
        if [ -f "$EVENT_FILE" ]; then
            _we_ev=""
            IFS= read -r _we_ev < "$EVENT_FILE" 2>/dev/null || true
            rm -f "$EVENT_FILE" 2>/dev/null
            [ -c /dev/ttyS0 ] && printf '[sy-install] ui_wait_event debug: got [%s]\n' "$_we_ev" > /dev/ttyS0 2>/dev/null
            if [ -n "$_we_ev" ]; then
                UI_EV="$_we_ev"
                return 0
            fi
        fi
        if [ "$GUI" = "1" ] && [ -n "$UI_PID" ]; then
            ui_selftest_maybe_kill
            if ! ui_alive; then
                if ui_revive_ui; then
                    continue
                fi
                ui_dead_fatal
            fi
        fi
        if [ "$_we_max" -gt 0 ] && [ "$_we_i" -ge "$_we_max" ]; then
            return 1
        fi
        _we_i=$((_we_i + 1))
        ui_sleep
    done
}

ui_stop_process() {
    [ -n "$UI_PID" ] || return 0
    kill "$UI_PID" 2>/dev/null
    ui_sleep
    kill -9 "$UI_PID" 2>/dev/null
    UI_PID=""
    GUI=0
}

ui_cleanup_mounts() {
    # PID 1 的 cwd 可能还停在载荷分区里（verify_payload_manifest 之后的 `cd "$PAYLOAD"`）：
    # cwd 持有挂载点引用，不先离开就 umount 必报 EBUSY（Resource busy，2>/dev/null 吞掉），
    # 重新检测 exec /init 后再次挂载 /dev/sda2 就变成 “Resource busy” 落进 E-MEDIA；
    # 成功安装后的 ui_cleanup_mounts 同样因此卸不掉只读载荷。先回根目录再卸载。
    cd / 2>/dev/null || true
    umount "$PAYLOAD" 2>/dev/null
    umount "$ESP_MNT" 2>/dev/null
    umount "$PAYLOAD_RW_MNT" 2>/dev/null
}

# 启卷阶段「重新检测」：清理挂载并原样重新执行 /init（PID 1 exec）。
ui_reexec() {
    log "redetect: restarting installer detection (exec /init)"
    ui_stop_process
    ui_cleanup_mounts
    rm -f "$STATE_FILE" "$STATE_FILE.tmp" "$EVENT_FILE" "$FAIL_FILE" "$PROGRESS_FILE" 2>/dev/null
    sync
    exec /init
    exit 1
}

ui_show_fail() {
    UI_SCENE=fail
    UI_TITLE=""
    UI_SUBTITLE=""
    UI_LINGSHU="主君，请按下方选项处理。"
    UI_REASON="$2"
    UI_CODE="$1"
    UI_OPTIONS="$3"
    ui_reset_event
    ui_write_state
}

# 把启卷阶段的技术失败原因翻译为小白白话与诊断码（工程细节留在串口/日志/报告）。
ui_boot_fail_code() {
    case "$1" in
        *"payload manifest"*|*"payload SHA256SUMS"*|*"payload file"*|*"payload sha256"*|*"payload images"*|*"required payload image"*|*"payload image"*)
            echo "E-IMG" ;;
        *"cannot find/ext4-mount payload"*)
            echo "E-MEDIA" ;;
        *"no target NVMe"*)
            echo "E-NO-DISK" ;;
        *"target too small"*)
            echo "E-DISK-SMALL" ;;
        *"too many target"*)
            echo "E-TOO-MANY" ;;
        *"logical_block_size"*)
            echo "E-DISK-4KN" ;;
        *)
            echo "E-BOOT" ;;
    esac
}

ui_boot_fail_reason() {
    case "$1" in
        E-IMG) echo "安装镜像不完整或损坏，请重新下载安装包并重做安装盘后重试。" ;;
        E-MEDIA) echo "未找到安装盘，请确认 U 盘已插好后重新检测。" ;;
        E-NO-DISK) echo "未发现可安装的内置硬盘，请确认硬盘已连接后重新检测。" ;;
        E-DISK-SMALL) echo "内置硬盘容量不足，请更换更大的硬盘后重新检测。" ;;
        E-TOO-MANY) echo "检测到过多硬盘，请先移除不必要的硬盘后重新检测。" ;;
        E-DISK-4KN) echo "所选硬盘为 4Kn（4096 字节逻辑扇区）格式，当前安装器仅支持 512 字节逻辑扇区的硬盘；请更换硬盘或在固件中把该盘切换为 512e 后再试。" ;;
        *) echo "安装环境启动异常，请重新检测或安全退出。" ;;
    esac
}

ui_install_fail_code() {
    case "$1" in
        *"sy-gpt"*) echo "E-PART-PREP" ;;
        *"partition nodes"*|*"partition device"*|*"partition size"*|*"cannot read partition"*) echo "E-PART-WAIT" ;;
        *"dd "*|*"readback sha256"*|*"larger than partition"*) echo "E-WRITE" ;;
        *"mke2fs"*|*"e2fsck"*|*"userdata"*) echo "E-DATA" ;;
        *"payload"*) echo "E-IMG" ;;
        *) echo "E-INSTALL" ;;
    esac
}

ui_install_fail_reason() {
    case "$1" in
        E-PART-PREP) echo "准备硬盘分区时出错，可能是硬盘写保护或连接不稳定。请再试一次。" ;;
        E-PART-WAIT) echo "硬盘分区未能就绪，请再试一次；如仍失败，请关机后重新插好硬盘。" ;;
        E-WRITE) echo "写入硬盘未完成，可能是 U 盘或硬盘不稳定。请再试一次；若仍失败，请更换 U 盘重做安装盘。" ;;
        E-DATA) echo "整理数据区时出错，请再试一次。" ;;
        E-IMG) echo "安装镜像校验失败，请更换 U 盘重做安装盘后重试。" ;;
        *) echo "安装未完成，请再试一次。" ;;
    esac
}

# 有 EFI framebuffer 与 evdev 输入时启动图形前端；否则保持文本/串口模式。
# sy.auto=1（仅自动化冒烟）与 sy.nogui=1 强制文本模式，避免绕过“物理点击确认”。
ui_try_start() {
    case " $(cat /proc/cmdline 2>/dev/null) " in
        *" sy.nogui=1 "*|*" sy.auto=1 "*)
            return 1 ;;
    esac
    # 冒烟自测钩子：sy.ui-kill-test=disks,done（只认这五种幕名；其他值忽略并留日志）。
    # 正常启动的命令行没有这个参数，看门狗只做被动存活检测，不主动杀 UI。
    UI_KILL_SCENES=""
    case " $(cat /proc/cmdline 2>/dev/null) " in
        *" sy.ui-kill-test="*)
            _uts_kt=" $(cat /proc/cmdline 2>/dev/null) "
            _uts_kt="${_uts_kt#* sy.ui-kill-test=}"
            _uts_kt="${_uts_kt%% *}"
            while [ -n "$_uts_kt" ]; do
                case "$_uts_kt" in
                    *,*) _uts_tok="${_uts_kt%%,*}"; _uts_kt="${_uts_kt#*,}" ;;
                    *) _uts_tok="$_uts_kt"; _uts_kt="" ;;
                esac
                case "$_uts_tok" in
                    disks|confirm|done|fail)
                        UI_KILL_SCENES="$UI_KILL_SCENES $_uts_tok:1" ;;
                    disks:[0-9]|confirm:[0-9]|done:[0-9]|fail:[0-9])
                        # scene:N：同一幕连杀 N 次（N=1..9；N=0 忽略），用于触发 dead_fatal 兜底。
                        _uts_sc=${_uts_tok%%:*}
                        _uts_kn=${_uts_tok#*:}
                        case "$_uts_kn" in
                            0) log "gui: ignoring sy.ui-kill-test zero count: $_uts_tok" ;;
                            *) UI_KILL_SCENES="$UI_KILL_SCENES $_uts_sc:$_uts_kn" ;;
                        esac
                        ;;
                    *)
                        log "gui: ignoring unknown sy.ui-kill-test scene=$_uts_tok" ;;
                esac
            done
            [ -n "$UI_KILL_SCENES" ] && log "gui: SELFTEST ONLY sy.ui-kill-test armed for scene(s):$UI_KILL_SCENES"
            ;;
    esac
    if [ ! -c /dev/fb0 ]; then
        log "gui: /dev/fb0 not available; text mode"
        return 1
    fi
    if [ ! -x /bin/sy-yingshi-ui ]; then
        log "gui: /bin/sy-yingshi-ui missing; text mode"
        return 1
    fi
    mkdir -p /run 2>/dev/null || return 1
    [ -w /run ] || return 1
    _uts_i=0
    while [ "$_uts_i" -lt 50 ]; do
        set -- /dev/input/event*
        [ -e "$1" ] && break
        ui_sleep
        _uts_i=$((_uts_i + 1))
    done
    set -- /dev/input/event*
    if [ ! -e "$1" ]; then
        log "gui: no /dev/input/event* after wait; text mode"
        return 1
    fi
    log "gui: inputs present: $*"
    GUI=1
    UI_SCENE=boot
    UI_TITLE="营室启卷"
    UI_SUBTITLE="正在准备营室"
    UI_LINGSHU="主君，营室已备。"
    UI_DISK_LINES=""
    UI_TARGET=-1
    UI_PROGRESS=0
    UI_PHASE=0
    UI_TARGET_LABEL=""
    UI_REASON=""
    UI_CODE=""
    UI_OPTIONS=""
    ui_write_state
    UI_OUT_DEV="$RUNDIR/sy-ui.out"
    if [ -c /dev/ttyS0 ]; then UI_OUT_DEV=/dev/ttyS0; fi
    /bin/sy-yingshi-ui > "$UI_OUT_DEV" 2>&1 &
    UI_PID=$!
    ui_sleep
    ui_sleep
    ui_sleep
    if ! ui_alive; then
        wait "$UI_PID" 2>/dev/null
        log "WARN graphical UI failed to start; falling back to text/serial mode"
        cat "$RUNDIR/sy-ui.out" >> "$LOG_BUF" 2>/dev/null
        log "gui: sy-yingshi-ui output: $(sed -n '1,5p' "$RUNDIR/sy-ui.out" 2>/dev/null)"
        UI_PID=""
        GUI=0
        return 1
    fi
    # 图形界面接管屏幕：压低内核打印等级，脚本 stdout 改走串口（无串口则静默），
    # 仅保留日志文件与串口留痕，避免 fbcon 文本覆盖图形画面。
    echo 0 > /proc/sys/kernel/printk 2>/dev/null
    if [ -c /dev/ttyS0 ]; then
        exec 1>/dev/ttyS0 2>&1
    else
        exec 1>/dev/null 2>&1
    fi
    log "GUI mode enabled: efi-framebuffer + evdev (ui pid=$UI_PID)"
    return 0
}

# 把一次安装的现场写成报告包：文本记录 + 内核日志 + 探针信息。
# 需求：安装时无论何种报错都必须留下可上传的日志；ESP(FAT32) 优先，Windows 可直接读；
# ESP 不可写时退回 U 盘载荷分区(ext4)。
report_probe() {
    PROBE_OUT="$1"
    {
        echo "# Shuyuan OS installer probe"
        echo "report_id=$REPORT_ID"
        echo "result=$RP_RESULT"
        echo "reason=$META_REASON"
        echo "time_local=$(date 2>/dev/null)"
        echo "time_utc=$(date -u 2>/dev/null)"
        echo "kernel=$(uname -r 2>/dev/null)"
        echo "target=${TARGET:-none}"
        echo "payload_dev=${PAYLOAD_DEV:-none}"
        echo "auto_confirm=$AUTO_CONFIRM"
        echo
        echo "## uname -a"
        uname -a 2>&1
        echo
        echo "## /proc/cmdline"
        cat /proc/cmdline 2>&1
        echo
        echo "## /proc/partitions"
        cat /proc/partitions 2>&1
        echo
        echo "## block devices (sysfs size in 512B sectors)"
        for b in /sys/class/block/*; do
            [ -e "$b" ] || continue
            printf '%s sectors=%s\n' "$(basename "$b")" "$(cat "$b/size" 2>/dev/null)"
        done
        echo
        echo "## /etc/sy-layout (name type size_MiB)"
        cat /etc/sy-layout 2>&1
        echo
        echo "## payload listing"
        # 载荷分区来自不可信 U 盘：列表输出设上限，避免海量目录项把探针写满 ESP。
        ls -l "$PAYLOAD" 2>&1 | head -n 200
        ls -l "$PAYLOAD/images" 2>&1 | head -n 200
        echo
        echo "## payload SHA256SUMS"
        # 不能直接 cat：若 SHA256SUMS 是指向 FIFO 或 /dev/zero 的符号链接，失败报告流程会卡死；
        # 普通大文件也只保留前 64 KiB，保证探针可写完。
        if [ -L "$PAYLOAD/SHA256SUMS" ]; then
            echo "(skipped: SHA256SUMS is a symlink)"
        elif [ -f "$PAYLOAD/SHA256SUMS" ]; then
            head -c 65536 "$PAYLOAD/SHA256SUMS" 2>&1
            echo
        else
            echo "(SHA256SUMS missing or not a regular file)"
        fi
    } > "$PROBE_OUT" 2>&1
}

write_report() {
    WR_ROOT="$1"
    [ -n "$REPORT_ID" ] || return 1
    WR_BASE="$WR_ROOT/$LOG_ROOT_NAME"
    # SY-LOGS 可能来自不可信载荷分区上预置的符号链接/普通文件，不能跟随它把报告写到根文件系统等其他位置。
    if [ -L "$WR_BASE" ] || { [ -e "$WR_BASE" ] && [ ! -d "$WR_BASE" ]; }; then
        return 1
    fi
    mkdir -p "$WR_BASE" 2>/dev/null || return 1
    [ ! -L "$WR_BASE" ] || return 1
    # init 进程 PID 恒为 1；无 RTC 或时钟不准时 date 可能跨启动重复，不能复用/覆盖旧报告目录。
    WR_DIR="$WR_BASE/$REPORT_ID"
    WR_N=2
    while [ -e "$WR_DIR" ] || [ -L "$WR_DIR" ]; do
        WR_DIR="$WR_BASE/${REPORT_ID}-${WR_N}"
        WR_N=$((WR_N + 1))
        [ "$WR_N" -le 1000 ] || return 1
    done
    mkdir "$WR_DIR" 2>/dev/null || return 1
    # 顺延后的目录名才是实际 report_id，meta/probe 与目录名保持一致。
    REPORT_ID="$(basename "$WR_DIR")"
    # meta/probe 是逐行 key=value 协议：dd/mke2fs 的 stderr 可能多行，原样写入会
    # 多出伪造的 result=/reason= 行，上传端与接收器按首条/末条解析会被污染。
    # 完整多行原因仍在 install.log 里；此处只保留首行。
    META_REASON=$(printf '%s' "$RP_REASON" | sed -n '1p')
    [ -n "$META_REASON" ] || META_REASON="unknown failure"
    if [ -s "$LOG_BUF" ]; then
        cp "$LOG_BUF" "$WR_DIR/install.log" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
        [ -s "$WR_DIR/install.log" ] || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    else
        # LOG_BUF 退回 /dev/null 时 cp 会“成功”得到空 install.log，接收器随后会因空文件拒收。
        # 写一条最小失败记录兜底，保证“任何报错都留下可上传报告”。
        {
            echo "$(now) $PROMPT_TAG install log buffer was not writable; failure happened before log could be recorded"
            echo "$(now) $PROMPT_TAG result=${RP_RESULT:-unknown} reason=$META_REASON"
        } > "$WR_DIR/install.log" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    # ESP 只剩十几 MiB：dmesg 只保留尾部 2000 行，避免写满引导分区。
    # 捕获 stderr 并兜底占位：内核收紧了 dmesg 权限时输出为空，若不兜底，
    # 日志接收器/上传脚本会以“dmesg.txt 为空”拒收整份失败报告，违背“任何报错都上传日志”。
    if ! dmesg 2>&1 | tail -n 2000 > "$WR_DIR/dmesg.txt" 2>/dev/null; then
        rm -rf "$WR_DIR" 2>/dev/null
        return 1
    fi
    if [ ! -s "$WR_DIR/dmesg.txt" ]; then
        echo "(dmesg produced no output; kernel ring buffer unavailable or empty; see probe.txt)" > "$WR_DIR/dmesg.txt" 2>/dev/null \
            || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    report_probe "$WR_DIR/probe.txt"
    if [ ! -s "$WR_DIR/probe.txt" ]; then
        {
            echo "# Shuyuan OS installer probe (minimal fallback)"
            echo "report_id=$REPORT_ID"
            echo "result=$RP_RESULT"
            echo "reason=$META_REASON"
            echo "probe_note=full probe output could not be written"
        } > "$WR_DIR/probe.txt" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    fi
    {
        echo "report_id=$REPORT_ID"
        echo "result=$RP_RESULT"
        echo "reason=$META_REASON"
        echo "time_local=$(date 2>/dev/null)"
        echo "time_utc=$(date -u 2>/dev/null)"
        echo "kernel=$(uname -r 2>/dev/null)"
        echo "target=${TARGET:-none}"
        echo "payload_dev=${PAYLOAD_DEV:-none}"
        echo "auto_confirm=$AUTO_CONFIRM"
        echo "log_version=1"
    } > "$WR_DIR/meta.txt" 2>/dev/null || { rm -rf "$WR_DIR" 2>/dev/null; return 1; }
    cat > "$WR_DIR/README.txt" 2>/dev/null <<'EOT'
Shuyuan OS installer error report
=================================
This folder is written by the Shuyuan OS installer ("Yingshi") when an
installation fails. Please upload it to the repository so the failure can
be diagnosed:

  1. Windows: run scripts/installer/windows/collect-install-log.ps1
     (or the same script with -Upload to commit+push into install-logs/).
  2. Linux/WSL: run scripts/installer/collect-install-log.sh --from-path <this folder>
     then scripts/installer/upload-install-log.sh install-logs/<report-id>.

Contents:
  install.log  installer transcript (steps, errors, reasons)
  dmesg.txt    kernel ring buffer (USB/NVMe/IO errors)
  probe.txt    cmdline, partitions, block devices, layout, payload listing
  meta.txt     report id, result, reason, kernel, target disk

Do not edit the files. If the report may contain sensitive data, say so in
the upload commit message; never publish this folder outside the repository.
EOT
    # 写盘失败时不能把半成品目录当成功路径返回给 save_report：上传/接收端会因
    # 缺文件或空文件拒收，调用方还误以为日志已保存。全部写完并复验协议字段后才报成功。
    for wr_file in install.log dmesg.txt probe.txt meta.txt README.txt; do
        if [ ! -f "$WR_DIR/$wr_file" ] || [ ! -s "$WR_DIR/$wr_file" ]; then
            rm -rf "$WR_DIR" 2>/dev/null
            return 1
        fi
    done
    WR_META_ID=$(sed -n '1p' "$WR_DIR/meta.txt" 2>/dev/null)
    WR_META_RESULT=$(sed -n '2p' "$WR_DIR/meta.txt" 2>/dev/null)
    if [ "$WR_META_ID" != "report_id=$REPORT_ID" ] || [ "$WR_META_RESULT" != "result=$RP_RESULT" ]; then
        rm -rf "$WR_DIR" 2>/dev/null
        return 1
    fi
    sync
    echo "$WR_DIR"
}

# 只读挂载候选 ESP 并校验 SY-INSTALL-TAG，确认目标后才 remount 为可写；
# 避免故障扫描时把任意非安装盘 vfat 分区短暂挂成可写。
try_mount_esp_rw() {
    _esp_try_dev="$1"
    ESP_DEV=""
    [ -b "$_esp_try_dev" ] || return 1
    # 本内核 FAT 默认 codepage 是 936 但只内建了 437；显式指定内建值，避免
    # "FAT-fs (sda1): codepage cp936 not found" 导致 ESP 挂不上。
    mount -t vfat -o ro,iocharset=utf8,codepage=437 "$_esp_try_dev" "$ESP_MNT" 2>"$RUNDIR/sy-esp-mount.err" || return 1
    if [ ! -f "$ESP_MNT/SY-INSTALL-TAG" ]; then
        umount "$ESP_MNT" 2>/dev/null
        return 1
    fi
    if mount -o remount,rw "$ESP_MNT" 2>>"$RUNDIR/sy-esp-mount.err"; then
        ESP_DEV="$_esp_try_dev"
        return 0
    fi
    umount "$ESP_MNT" 2>/dev/null || { ESP_DEV=""; return 1; }
    if mount -t vfat -o rw,iocharset=utf8,codepage=437 "$_esp_try_dev" "$ESP_MNT" 2>>"$RUNDIR/sy-esp-mount.err"; then
        ESP_DEV="$_esp_try_dev"
        return 0
    fi
    ESP_DEV=""
    return 1
}

mount_esp_rw() {
    ESP_DEV=""
    ESP_MODDIR="${MODDIR:-/lib/modules/$(uname -r)}"
    mkdir -p "$ESP_MNT" 2>/dev/null || return 1
    mountpoint -q "$ESP_MNT" && umount "$ESP_MNT" 2>/dev/null
    [ -f "$ESP_MODDIR/fat.ko" ] && insmod "$ESP_MODDIR/fat.ko" 2>/dev/null
    [ -f "$ESP_MODDIR/vfat.ko" ] && insmod "$ESP_MODDIR/vfat.ko" 2>/dev/null
    if [ -n "$PAYLOAD_DEV" ]; then
        # 多位数分区号必须整体剥离：旧写法 %[0-9] 只去一位，/dev/sda12 → /dev/sda11；
        # 先取出末尾连续数字串，再整段删除，兼容 sda12 / nvme0n1p12 / mmcblk0p10。
        PART_DIGITS="${PAYLOAD_DEV##*[!0-9]}"
        ESP_DEV="${PAYLOAD_DEV%"$PART_DIGITS"}1"
        try_mount_esp_rw "$ESP_DEV" || return 1
        return 0
    fi
    # 载荷分区还没找到就失败（内核版本/模块错误）时，按 SY-INSTALL-TAG 标记扫描 U 盘 ESP。
    # 不能只看 sd*：USB-NVMe 盒或未来 initramfs 把安装盘枚举成 nvme/mmcblk 时也必须
    # 能找到带标记的 ESP，否则“任何报错都留日志”会在早期失败路径失效。只有挂载后
    # 读到 SY-INSTALL-TAG 才接受，不会误把目标盘当 ESP 写入。
    for d in /sys/class/block/*; do
        [ -e "$d" ] || continue
        [ -e "$d/partition" ] || continue
        bd=$(basename "$d")
        case "$bd" in
            loop*|ram*|zram*|dm-*|md*|sr*) continue ;;
        esac
        if try_mount_esp_rw "/dev/$bd"; then
            return 0
        fi
    done
    return 1
}

mount_payload_rw() {
    mount -o remount,rw "$PAYLOAD" 2>/dev/null && {
        PAYLOAD_RW_ROOT="$PAYLOAD"
        return 0
    }
    mkdir -p "$PAYLOAD_RW_MNT"
    mount -t ext4 -o rw "$PAYLOAD_DEV" "$PAYLOAD_RW_MNT" 2>/dev/null && {
        PAYLOAD_RW_ROOT="$PAYLOAD_RW_MNT"
        return 0
    }
    return 1
}

save_report() {
    RP_RESULT="$1"
    RP_REASON="$2"
    REPORT_ID="$(date +%Y%m%dT%H%M%S 2>/dev/null || echo unknown)-$$"
    REPORT_DIR=""
    SAVED_WHERE=""
    if mount_esp_rw; then
        REPORT_DIR=$(write_report "$ESP_MNT") && SAVED_WHERE="esp:$ESP_DEV"
    else
        log "log: ESP not writable ($ESP_DEV), trying payload"
    fi
    if [ -z "$REPORT_DIR" ] && mount_payload_rw; then
        REPORT_DIR=$(write_report "$PAYLOAD_RW_ROOT") && SAVED_WHERE="payload:$PAYLOAD_DEV"
    fi
    if [ -n "$REPORT_DIR" ]; then
        log "SY_LOG_SAVED dir=$REPORT_DIR where=$SAVED_WHERE"
        log "SY_LOG_NEXT power off, unplug the USB disk, run scripts/installer/windows/collect-install-log.ps1 on Windows, upload to repo install-logs/"
    else
        log "SY_LOG_SAVED dir=none (no writable USB partition; capture the serial console instead)"
    fi
    sync
}

fail() {
    FAIL_REASON="$*"
    log "FAIL: $FAIL_REASON"
    log "SY_INSTALL_FAIL reason=$FAIL_REASON"
    if [ "$IN_INSTALL" = "1" ]; then
        # 铸基阶段在子 shell 内执行：记录失败原因后退出子 shell，由父流程决定自动重试或展示兜底页。
        printf '%s\n' "$FAIL_REASON" > "$FAIL_FILE" 2>/dev/null
        save_report fail "$FAIL_REASON"
        sync
        exit 1
    fi
    save_report fail "$FAIL_REASON"
    echo "SY_INSTALL_FAIL reason=$FAIL_REASON"
    if [ "$GUI" = "1" ]; then
        _ff_code=$(ui_boot_fail_code "$FAIL_REASON")
        _ff_reason=$(ui_boot_fail_reason "$_ff_code")
        log "SY_INSTALL_FAIL_UI code=$_ff_code"
        ui_show_fail "$_ff_code" "$_ff_reason" "redetect,exit"
        while :; do
            ui_wait_event 0
            _ff_ev="$UI_EV"
            case "$_ff_ev" in
                option=redetect)
                    ui_reexec
                    ;;
                option=exit)
                    log "user chose safe exit"
                    ui_stop_process
                    ui_cleanup_mounts
                    sync
                    poweroff -f
                    exit 1
                    ;;
            esac
        done
    fi
    umount "$PAYLOAD" 2>/dev/null
    umount "$ESP_MNT" 2>/dev/null
    umount "$PAYLOAD_RW_MNT" 2>/dev/null
    sync
    poweroff -f
    exit 1
}

log "=== Shuyuan OS installer (yingshi; GUI when framebuffer+evdev, else text/serial; unsigned P1) ==="

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
mkdir -p /run 2>/dev/null

if ui_try_start; then
    :
fi

KVER=$(uname -r)
log "kernel=$KVER"
[ "$KVER" = "$KVER_EXPECT" ] || fail "kernel version $KVER != $KVER_EXPECT; modules are built for $KVER_EXPECT"

MODDIR="/lib/modules/$KVER"
[ -d "$MODDIR" ] || fail "missing module directory $MODDIR"

# 失败页【重新检测】走 ui_reexec → exec /init 重新执行本脚本（不重启内核）：上一轮加载的
# sd_mod / usb-storage / uas / fat / vfat 仍在内核里，再次 insmod 会报 EEXIST（File exists）——
# 旧写法把它当致命错误，导致“重新检测”必落 E-BOOT 失败页。先看 /sys/module/<name> 判定已加载；
# 模块名里的 '-' 在 sysfs 里写作 '_'（usb-storage → usb_storage）。
module_loaded() {
    case "$1" in
        usb-storage) [ -d /sys/module/usb_storage ] ;;
        *) [ -d "/sys/module/$1" ] ;;
    esac
}

for mod in sd_mod usb-storage uas; do
    [ -f "$MODDIR/$mod.ko" ] || fail "missing module $MODDIR/$mod.ko"
    if module_loaded "$mod"; then
        log "module $mod already loaded; skip insmod"
        continue
    fi
    log "insmod $mod.ko"
    insmod "$MODDIR/$mod.ko" || fail "insmod $mod.ko failed"
done

# FAT/VFAT 仅用于把安装失败日志写进 U 盘 ESP（FAT32，Windows 可读）；
# 模块缺失不阻断安装，日志会退回载荷分区。
for mod in fat vfat; do
    if [ -f "$MODDIR/$mod.ko" ]; then
        if module_loaded "$mod"; then
            log "module $mod already loaded; skip insmod"
            continue
        fi
        log "insmod $mod.ko (for ESP log)"
        insmod "$MODDIR/$mod.ko" 2>/dev/null || log "WARN insmod $mod.ko failed; ESP logging unavailable"
    fi
done

# 内核在 kernel.config 中 USB_STORAGE=m / BLK_DEV_SD=m；模块加载后 USB 盘才出现。
log "probing USB payload (ext4, label SHUYUAN_PAYLOAD)"
mkdir -p "$PAYLOAD" "$ESP_MNT"
i=0
while [ "$i" -lt 25 ]; do
    for d in /sys/class/block/sd*; do
        [ -e "$d" ] || continue
        sd=$(basename "$d")
        # 只尝试分区节点（如 sda1/sda2）；跳过整盘 sda，避免对无分区表/整盘挂载做无效尝试。
        [ -e "$d/partition" ] || continue
        [ -b "/dev/$sd" ] || continue
        mount_err=$(mount -t ext4 -o ro "/dev/$sd" "$PAYLOAD" 2>&1)
        mount_rc=$?
        if [ "$mount_rc" -eq 0 ]; then
            if [ -f "$PAYLOAD/SHA256SUMS" ] && [ -f "$PAYLOAD/images/system.img" ]; then
                PAYLOAD_OK=1
                PAYLOAD_DEV="/dev/$sd"
                break
            fi
            umount "$PAYLOAD" 2>/dev/null
        else
            log "mount /dev/$sd ro ext4 failed rc=$mount_rc: $mount_err"
        fi
    done
    [ "$PAYLOAD_OK" = "1" ] && break
    sleep 1
    i=$((i + 1))
done
[ "$PAYLOAD_OK" = "1" ] || fail "cannot find/ext4-mount payload partition (USB_STORAGE/UAS/SD modules or payload label problem)"
log "payload mounted: $PAYLOAD_DEV -> $PAYLOAD"

# 写盘前先校验载荷清单，避免半截 U 盘或坏块被写进目标盘。
# 清单必须非空、格式严格，且后面 write_part() 只允许写已在此处校验过的 images/*。
payload_image_verified() {
    case "$VERIFIED_IMAGES" in
        *"|images/$1|"*) return 0 ;;
    esac
    return 1
}

# 返回清单校验阶段记录的哈希快照（不是写盘后重新读取源文件得到的哈希）。
# 修复：原实现用 while + ${v#|}/${v%%|*} 切片，在 toybox sh 下 ${v#|} 空模式
# 不能剥掉开头的 '|'，_sha_item 恒为空 → 死循环（QEMU 中表现为 write_part 卡死）。
# 改为 IFS='|' 的 for 遍历，不依赖前缀/后缀裁剪语义。
payload_image_sha() {
    _sha_hit=""
    _sha_saved_ifs="$IFS"
    IFS='|'
    for _sha_item in $VERIFIED_IMAGE_SHAS; do
        case "$_sha_item" in
            images/"$1":*)
                _sha_hit="${_sha_item#*:}"
                break ;;
        esac
    done
    IFS="$_sha_saved_ifs"
    [ -n "$_sha_hit" ] || return 1
    printf '%s\n' "$_sha_hit"
}

verify_payload_manifest() {
    MANIFEST="$PAYLOAD/SHA256SUMS"
    if [ -L "$MANIFEST" ] || [ ! -f "$MANIFEST" ]; then
        fail "payload manifest missing or symlink: SHA256SUMS"
    fi
    # 清单文件也来自不可信 U 盘：先限制体积，避免超大单行/海量行消耗内存与启动时间。
    MANIFEST_BYTES=$(wc -c < "$MANIFEST" 2>/dev/null || echo 0)
    case "$MANIFEST_BYTES" in
        ''|*[!0-9]*) fail "cannot read payload manifest size: SHA256SUMS" ;;
    esac
    if [ "$MANIFEST_BYTES" -gt 65536 ]; then
        fail "payload SHA256SUMS too large: $MANIFEST_BYTES bytes (limit 65536)"
    fi
    if [ -L "$PAYLOAD/images" ] || [ ! -d "$PAYLOAD/images" ]; then
        fail "payload images directory missing or symlink: $PAYLOAD/images"
    fi
    VERIFIED_IMAGES=""
    VERIFIED_IMAGE_SHAS=""
    MANIFEST_ENTRIES=0
    # 末行没有换行时 read 会返回非零但已经赋值，必须处理该行；否则清单最后一项被静默跳过，
    # verify 阶段放行，直到分区写完才在 write_part 因未验证失败。
    while read -r sum file extra || [ -n "${sum:-}" ]; do
        [ -n "$sum" ] || continue
        if [ -z "${file:-}" ]; then
            fail "payload SHA256SUMS line missing path"
        fi
        if [ -n "${extra:-}" ]; then
            fail "payload SHA256SUMS malformed line: $file"
        fi
        case "$sum" in
            *[!0-9a-f]*) fail "payload SHA256SUMS invalid checksum: $file" ;;
        esac
        [ "${#sum}" -eq 64 ] || fail "payload SHA256SUMS invalid checksum length: $file"
        case "$file" in
            images/*) ;;
            *) fail "payload SHA256SUMS path not under images/: $file" ;;
        esac
        case "/$file/" in
            *"/../"*|*"/./"*|*"//"*) fail "payload SHA256SUMS unsafe path: $file" ;;
        esac
        # 只允许 images/<单级文件名>：拒绝子目录路径，避免经由可替换的中间目录/符号链接逃出载荷分区。
        case "${file#images/}" in
            ''|*/*) fail "payload SHA256SUMS path must be a direct file under images/: $file" ;;
        esac
        # VERIFIED_IMAGES 用 "|" 分隔且 payload_image_verified 用子串匹配；改为与 syos-verify /
        # flash_shuyuan 同口径的安全字符集，避免分隔符/通配符等特殊文件名进入校验名单。
        case "${file#images/}" in
            *[!A-Za-z0-9._-]*) fail "payload SHA256SUMS unsafe image name: $file" ;;
        esac
        case "$VERIFIED_IMAGES" in
            *"|$file|"*) fail "payload SHA256SUMS duplicate entry: $file" ;;
        esac
        # 不可信 U 盘可能用符号链接把 images/system.img 指向 /dev/zero（读取挂死）
        # 或 initramfs 内其他文件；必须要求真实、非空的普通文件。
        if [ -L "$PAYLOAD/$file" ] || [ ! -f "$PAYLOAD/$file" ] || [ ! -s "$PAYLOAD/$file" ]; then
            fail "payload file missing, empty or symlink: $file"
        fi
        got=$(sha256sum "$PAYLOAD/$file" | cut -d' ' -f1)
        [ "$got" = "$sum" ] || fail "payload sha256 mismatch: $file"
        VERIFIED_IMAGES="${VERIFIED_IMAGES}|$file|"
        VERIFIED_IMAGE_SHAS="${VERIFIED_IMAGE_SHAS}|$file:$sum|"
        MANIFEST_ENTRIES=$((MANIFEST_ENTRIES + 1))
        log "payload file ok: $file"
    done < "$MANIFEST"
    [ "$MANIFEST_ENTRIES" -gt 0 ] || fail "payload SHA256SUMS has no image entries"
}

# 固定要写入目标盘的系统分区镜像（p4/p5/p7 可缺省：留空或现场格式化）。
# 必须在分区/写盘前确认这些镜像都已列入清单并校验通过，避免清单只列一个无关文件、
# write_part 逐个 "absent -> skip" 后仍打印 SY_INSTALL_OK 留下一块不可启动的盘。
verify_required_payload_images() {
    for req in efi.img system.img vendor.img eng_system.img; do
        payload_image_verified "$req" || fail "payload SHA256SUMS missing required image: images/$req"
        if [ -L "$PAYLOAD/images/$req" ] || [ ! -f "$PAYLOAD/images/$req" ]; then
            fail "required payload image missing or symlink: images/$req"
        fi
    done
}
cd "$PAYLOAD" || fail "cd payload"
verify_payload_manifest
verify_required_payload_images

# 目标盘探测：只接受 NVMe 整盘（nvmeXnY，排除 nvmeXnYpZ 分区），
# 不接受 sd*（那是安装 U 盘自身），也不写死 /dev/nvme0n1。
# 单盘自动选中；多盘必须由用户点选，避免猜盘误写。
PAYLOAD_WHOLE=""
if [ -n "$PAYLOAD_DEV" ]; then
    _pname=${PAYLOAD_DEV#/dev/}
    case "$_pname" in
        nvme*n*p*) PAYLOAD_WHOLE=${_pname%p*} ;;
        mmcblk*p*) PAYLOAD_WHOLE=${_pname%p*} ;;
        sd[a-z]*) PAYLOAD_WHOLE=${_pname%%[0-9]*} ;;
        vd[a-z]*) PAYLOAD_WHOLE=${_pname%%[0-9]*} ;;
        hd[a-z]*) PAYLOAD_WHOLE=${_pname%%[0-9]*} ;;
        *) PAYLOAD_WHOLE="$_pname" ;;
    esac
fi

COUNT=0
CAND_DEVS=""
CAND_MIBS=""
UI_DISK_LINES=""

cand_dev_at() {
    _cda_i=0
    for _cda_d in $CAND_DEVS; do
        if [ "$_cda_i" -eq "$1" ]; then
            printf '%s\n' "$_cda_d"
            return 0
        fi
        _cda_i=$((_cda_i + 1))
    done
    return 1
}

cand_mib_at() {
    _cma_i=0
    for _cma_m in $CAND_MIBS; do
        if [ "$_cma_i" -eq "$1" ]; then
            printf '%s\n' "$_cma_m"
            return 0
        fi
        _cma_i=$((_cma_i + 1))
    done
    return 1
}

ui_size_text() {
    _ust_m="$1"
    if [ "$_ust_m" -ge 1024 ]; then
        _ust_g=$((_ust_m / 1024))
        _ust_f=$(((_ust_m % 1024) * 10 / 1024))
        printf '约 %s.%s GiB' "$_ust_g" "$_ust_f"
    else
        printf '约 %s MiB' "$_ust_m"
    fi
}

build_ui_disk_lines() {
    _budl_i=0
    _budl_lines=""
    for _budl_dev in $CAND_DEVS; do
        _budl_mib=$(cand_mib_at "$_budl_i" 2>/dev/null || echo 0)
        _budl_size=$(ui_size_text "$_budl_mib")
        _budl_lines="${_budl_lines}内置硬盘 $((_budl_i + 1))|${_budl_size}|builtin;"
        _budl_i=$((_budl_i + 1))
    done
    if [ -n "$PAYLOAD_WHOLE" ] && [ -b "/dev/$PAYLOAD_WHOLE" ]; then
        _budl_lines="${_budl_lines}安装 U 盘|已锁定 · 不可选|locked;"
    fi
    UI_DISK_LINES="$_budl_lines"
}

probe_target_disks() {
    log "probing target NVMe disks (excluding installation media)"
    COUNT=0
    CAND_DEVS=""
    CAND_MIBS=""
    for d in /sys/class/block/nvme*n*; do
        [ -e "$d" ] || continue
        dev=$(basename "$d")
        [ -e "$d/partition" ] && continue
        case "$dev" in
            *p[0-9]*) continue ;;
        esac
        [ -b "/dev/$dev" ] || continue
        # 安装载荷所在整盘绝不能成为目标盘：外置 NVMe/USB-NVMe 盒启动时
        # PAYLOAD_DEV 可能是 /dev/nvme0n1p2，若只按 sd* 排除会把载荷盘自身选为目标并擦掉。
        if [ -n "$PAYLOAD_WHOLE" ] && [ "$dev" = "$PAYLOAD_WHOLE" ]; then
            log "skip installation payload disk: /dev/$dev (payload $PAYLOAD_DEV)"
            continue
        fi
        sz=$(cat "$d/size" 2>/dev/null)
        [ -n "$sz" ] || sz=0
        mib=$((sz / 2048))
        log "candidate target: /dev/$dev sectors=$sz (${mib}MiB)"
        if [ -z "$CAND_DEVS" ]; then CAND_DEVS="$dev"; else CAND_DEVS="$CAND_DEVS $dev"; fi
        if [ -z "$CAND_MIBS" ]; then CAND_MIBS="$mib"; else CAND_MIBS="$CAND_MIBS $mib"; fi
        COUNT=$((COUNT + 1))
    done
    build_ui_disk_lines
}

ui_target_label_for() {
    _utl_mib=$(cand_mib_at "$1" 2>/dev/null || echo 0)
    printf '内置硬盘 %s（%s）' "$(( $1 + 1 ))" "$(ui_size_text "$_utl_mib")"
}

# 预检目标盘容量（在请求确认之前失败，避免用户确认后才发现盘太小）。
check_target_capacity() {
    [ -f /etc/sy-layout ] || fail "missing /etc/sy-layout"
    # sy-gpt 按 512 字节逻辑扇区写 GPT（保护 MBR 在偏移 0、GPT 头在 512、分区表在 1024、
    # 总扇区 = 字节数 >> 9）。4Kn 盘（logical_block_size=4096）上这些偏移不是 LBA 边界：
    # 写下去会先写坏盘头，直到 BLKRRPART 后等不到分区节点才失败——那时盘已经被动过。
    # 必须在请求清盘确认之前按 512 拒绝（读不到也算不支持，fail-closed）。
    TARGET_LBS=$(cat "/sys/class/block/$TARGET/queue/logical_block_size" 2>/dev/null || echo 0)
    case "$TARGET_LBS" in ''|*[!0-9]*) TARGET_LBS=0 ;; esac
    if [ "$TARGET_LBS" != "512" ]; then
        fail "target /dev/$TARGET logical_block_size=$TARGET_LBS unsupported: installer GPT writer needs 512-byte LBA (4Kn disks are not supported)"
    fi
    REQ_FIXED_MIB=0
    while read -r _name _type mib; do
        case "${mib:-}" in
            ''|*[!0-9]*) continue ;;
        esac
        if [ "$mib" -gt 0 ]; then
            REQ_FIXED_MIB=$((REQ_FIXED_MIB + mib))
        fi
    done < /etc/sy-layout
    TARGET_SECTORS=$(cat "/sys/class/block/$TARGET/size" 2>/dev/null || echo 0)
    case "$TARGET_SECTORS" in
        ''|*[!0-9]*) TARGET_SECTORS=0 ;;
    esac
    TARGET_MIB=$((TARGET_SECTORS / 2048))
    # 固定分区之外至少预留 64 MiB 给 p7（userdata）与 GPT 对齐/备份头开销。
    MIN_TARGET_MIB=$((REQ_FIXED_MIB + 64))
    if [ "$TARGET_MIB" -lt "$MIN_TARGET_MIB" ]; then
        fail "target too small: /dev/$TARGET has ${TARGET_MIB} MiB, need at least ${MIN_TARGET_MIB} MiB"
    fi
    log "target capacity ok: ${TARGET_MIB} MiB >= required ${MIN_TARGET_MIB} MiB (fixed ${REQ_FIXED_MIB} MiB + 64 MiB for p7/userdata)"
}

ui_show_disks_state() {
    UI_SCENE=disks
    UI_TITLE="选择要安装的硬盘"
    UI_SUBTITLE="请选择要将枢元 OS 安装到的硬盘"
    UI_LINGSHU="主君，请选择安放营室的硬盘。"
    UI_REASON=""
    UI_CODE=""
    UI_OPTIONS=""
    ui_reset_event
    ui_write_state
}

ui_show_confirm_state() {
    UI_SCENE=confirm
    UI_TITLE="疆界勘定"
    UI_SUBTITLE="请确认是否清空所选硬盘"
    UI_LINGSHU="清空硬盘会失去原有数据，请主君三思。"
    UI_TARGET_LABEL=$(ui_target_label_for "$UI_TARGET")
    UI_REASON=""
    UI_CODE=""
    UI_OPTIONS=""
    ui_reset_event
    ui_write_state
}

# 图形四幕的 1-2 幕：疆界勘定（选盘/刷新）与清盘确认（默认焦点【止】，
# 【准】只接受鼠标物理点击，键盘 Enter 在 UI 侧被强制忽略）。
gui_select_and_confirm() {
    _gsc_stage=disks
    _gsc_need_probe=1
    while :; do
        if [ "$_gsc_stage" = "disks" ]; then
            if [ "$_gsc_need_probe" = "1" ]; then
                probe_target_disks
                [ "$COUNT" -gt 0 ] || fail "no target NVMe whole disk found"
                _gsc_locked=0
                if [ -n "$PAYLOAD_WHOLE" ] && [ -b "/dev/$PAYLOAD_WHOLE" ]; then
                    _gsc_locked=1
                fi
                if [ "$COUNT" -gt $((5 - _gsc_locked)) ]; then
                    fail "too many target NVMe disks for installer UI: $COUNT"
                fi
                TARGET=""
                UI_TARGET=-1
                UI_TARGET_LABEL=""
                if [ "$COUNT" = "1" ]; then
                    TARGET=$(cand_dev_at 0)
                    UI_TARGET=0
                    UI_TARGET_LABEL=$(ui_target_label_for 0)
                    log "single NVMe disk default-selected in UI: /dev/$TARGET"
                fi
                _gsc_need_probe=0
            fi
            ui_show_disks_state
            _gsc_wait_ev=1
            while [ "$_gsc_wait_ev" = "1" ]; do
                ui_wait_event 0
                _gsc_ev="$UI_EV"
                log "ui disks event: [$_gsc_ev]"
                case "$_gsc_ev" in
                    select=*)
                        _gsc_sel=${_gsc_ev#select=}
                        case "$_gsc_sel" in ''|*[!0-9]*) continue ;; esac
                        if [ "$_gsc_sel" -lt 0 ] || [ "$_gsc_sel" -ge "$COUNT" ]; then
                            continue
                        fi
                        UI_TARGET="$_gsc_sel"
                        TARGET=$(cand_dev_at "$_gsc_sel")
                        UI_TARGET_LABEL=$(ui_target_label_for "$_gsc_sel")
                        log "selected target (ui click): /dev/$TARGET"
                        ui_write_state
                        ;;
                    refresh)
                        log "refresh requested from ui"
                        _gsc_need_probe=1
                        _gsc_stage=disks
                        _gsc_wait_ev=0
                        ;;
                    install)
                        [ -n "$TARGET" ] || continue
                        # 小盘等容量问题在清盘确认之前拦下，避免用户确认后才发现。
                        check_target_capacity
                        log "confirm page shown for /dev/$TARGET (waiting for physical click on 准)"
                        _gsc_stage=confirm
                        _gsc_wait_ev=0
                        ;;
                esac
            done
            continue
        fi
        if [ "$_gsc_stage" = "confirm" ]; then
            ui_show_confirm_state
            ui_wait_event 0
            _gsc_ev2="$UI_EV"
            log "ui confirm event: [$_gsc_ev2]"
            case "$_gsc_ev2" in
                confirm)
                    log "confirm: received physical click event"
                    return 0
                    ;;
                stop)
                    log "confirm: user chose 止/返回, returning to disk selection"
                    _gsc_stage=disks
                    _gsc_need_probe=1
                    ;;
            esac
        fi
    done
}

if [ "$GUI" = "1" ]; then
    gui_select_and_confirm
    log "selected target: /dev/$TARGET"
else
    probe_target_disks
    [ "$COUNT" -gt 0 ] || fail "no target NVMe whole disk found"
    if [ "$COUNT" = "1" ]; then
        TARGET="$CAND_DEVS"
    else
        log "multiple NVMe disks found; refusing to guess target"
        i=0
        for dev in $CAND_DEVS; do
            i=$((i + 1))
            log "  [$i] /dev/$dev"
        done
        printf "Select target NVMe disk [1-%d]: " "$COUNT"
        IFS= read -r sel || [ -n "${sel:-}" ] || fail "no target disk selection"
        SEL_RAW=$sel
        case "$sel" in
            ''|*[!0-9]*) fail "invalid target disk selection: $SEL_RAW" ;;
        esac
        # 允许前导零（"01"）：先按十进制规范化，再做范围与索引比较，避免 [ "$i" = "$sel" ] 匹配失败。
        while [ "${sel#0}" != "$sel" ]; do sel=${sel#0}; done
        if [ -z "$sel" ] || [ "${#sel}" -gt 6 ] || [ "$sel" -lt 1 ] || [ "$sel" -gt "$COUNT" ]; then
            fail "target disk selection out of range: $SEL_RAW"
        fi
        i=0
        for dev in $CAND_DEVS; do
            i=$((i + 1))
            [ "$i" -eq "$sel" ] && TARGET="$dev"
        done
        [ -n "$TARGET" ] || fail "target disk selection failed"
    fi
    log "selected target: /dev/$TARGET"
    check_target_capacity
fi

# 可选无人值守参数（仅 QEMU 文本模式冒烟/批量测试使用；最终 U 盘 grub.cfg 默认不带）。
AUTO_CONFIRM=0
case " $(cat /proc/cmdline) " in
    *" sy.auto=1 "*) AUTO_CONFIRM=1; log "sy.auto=1: skip interactive INSTALL prompt" ;;
esac

if [ "$GUI" != "1" ]; then
    if [ "$AUTO_CONFIRM" != "1" ]; then
        printf "Type INSTALL to erase /dev/%s and write Shuyuan OS: " "$TARGET"
        read answer
        [ "$answer" = "INSTALL" ] || fail "user did not type INSTALL (cancelled)"
    fi
else
    if [ "$AUTO_CONFIRM" = "1" ]; then
        fail "sy.auto=1 must not bypass graphical confirmation"
    fi
    log "confirm: physical click verified; starting graphical install"
fi

write_part() {
    W_PN=$1
    W_IMG=$2
    W_REQUIRED=${3:-optional}
    W_DEV="/dev/${TARGET}p${W_PN}"
    log "p$W_PN: preparing $W_IMG -> $W_DEV"
    if [ -L "$PAYLOAD/images/$W_IMG" ] || [ ! -f "$PAYLOAD/images/$W_IMG" ]; then
        if [ "$W_REQUIRED" = "required" ]; then
            fail "required payload image missing or symlink: images/$W_IMG"
        fi
        log "p$W_PN: images/$W_IMG absent -> skip (partition stays empty)"
        return 0
    fi
    payload_image_verified "$W_IMG" || fail "payload image not listed in verified SHA256SUMS: images/$W_IMG"
    log "p$W_PN: image listed in verified manifest"
    # 读回必须对照清单校验阶段保存的哈希快照；若写盘后重新 sha256 源文件，恶意/不稳定 U 盘
    # 在确认后换内容时，写入与“源文件”会一起变成新内容，从而掩盖清单不符。
    W_EXPECT=""
    if command -v payload_image_sha >/dev/null 2>&1; then
        W_EXPECT=$(payload_image_sha "$W_IMG" 2>/dev/null || true)
    fi
    if [ -n "$W_EXPECT" ]; then
        case "$W_EXPECT" in
            *[!0-9a-f]*) fail "invalid verified sha256 snapshot for images/$W_IMG" ;;
        esac
        [ "${#W_EXPECT}" -eq 64 ] || fail "invalid verified sha256 snapshot length for images/$W_IMG"
    fi
    [ -n "$W_EXPECT" ] && log "p$W_PN: manifest sha snapshot present"
    log "p$W_PN: snapshot check done"
    [ -b "$W_DEV" ] || fail "missing partition device $W_DEV"
    set -- $(wc -c < "$PAYLOAD/images/$W_IMG")
    W_SIZE=$1
    [ -n "$W_SIZE" ] || fail "cannot get size of $W_IMG"
    log "p$W_PN: image size $W_SIZE bytes"
    # 写前必须确认镜像不超过目标分区大小：旧实现直接 dd，镜像过大时会先覆盖后续分区，
    # 直到读回校验失败才中止，目标盘已被写坏。分区大小取自同一内核导出的 sysfs。
    W_PART_SECTORS=$(cat "/sys/class/block/${TARGET}p${W_PN}/size" 2>/dev/null || echo 0)
    case "$W_PART_SECTORS" in
        ''|*[!0-9]*) W_PART_SECTORS=0 ;;
    esac
    if [ "$W_PART_SECTORS" -le 0 ]; then
        fail "cannot read partition size for /dev/${TARGET}p${W_PN}"
    fi
    # 32 位 shell 算术会把 “扇区数*512” 截断：5120MiB 分区的 10485760*512=5368709120 被截成
    # 1073741824（1GiB），真实载荷 system.img（1536MiB）因此被误判为装不下而中止安装。
    # 改为“把镜像字节数除以 512 向上取整成扇区，再直接与分区扇区数比较”，不做 *512 乘法；
    # 日志只打印扇区数与 MiB（除法结果必然落在 32 位内）。
    W_NEED_SECTORS=$(( (W_SIZE + 511) / 512 ))
    W_PART_MIB=$((W_PART_SECTORS / 2048))
    W_NEED_MIB=$((W_NEED_SECTORS / 2048))
    log "p$W_PN: size check sysfs_sectors=$W_PART_SECTORS (${W_PART_MIB} MiB) need_sectors=$W_NEED_SECTORS (${W_NEED_MIB} MiB)"
    if [ "$W_NEED_SECTORS" -gt "$W_PART_SECTORS" ]; then
        fail "image $W_IMG is larger than partition p$W_PN: $W_SIZE bytes needs $W_NEED_SECTORS sectors > $W_PART_SECTORS sectors ($W_PART_MIB MiB)"
    fi
    log "p$W_PN: writing $W_IMG ($W_SIZE bytes) -> $W_DEV (partition $W_PART_SECTORS sectors = $W_PART_MIB MiB)"
    if ! dd if="$PAYLOAD/images/$W_IMG" of="$W_DEV" bs=4194304 2>"$RUNDIR/sy-dd.err"; then
        cat "$RUNDIR/sy-dd.err" >> "$LOG_BUF" 2>/dev/null
        fail "dd $W_IMG failed: $(cat "$RUNDIR/sy-dd.err" 2>/dev/null)"
    fi
    sync
    W_SRC=$(sha256sum "$PAYLOAD/images/$W_IMG" | cut -d' ' -f1)
    W_GOT=$(head -c "$W_SIZE" "$W_DEV" | sha256sum | cut -d' ' -f1)
    [ "$W_SRC" = "$W_GOT" ] || fail "readback sha256 mismatch p$W_PN ($W_IMG)"
    if [ -n "$W_EXPECT" ] && [ "$W_GOT" != "$W_EXPECT" ]; then
        fail "readback sha256 mismatch verified manifest hash p$W_PN ($W_IMG)"
    fi
    log "p$W_PN: readback sha256 ok $W_GOT"
    # 目标盘专用 GRUB：efi.img 的 grub.cfg 固定写死 nvme0n1p2/3/7；多盘机器上用户
    # 选了第二块 NVMe 时必须等长改写为所选盘名并复扫确认，否则安装后系统会去挂
    # 错盘（轻则无法启动，重则挂到另一块盘的数据分区）。只读回校验通过后才改。
    if [ "$W_PN" = "1" ] && [ "$W_IMG" = "efi.img" ]; then
        W_DISK=${TARGET##*/}
        case "$W_DISK" in
            nvme*n[0-9]*) ;;
            *) fail "unexpected NVMe target name for grub retarget: $W_DISK" ;;
        esac
        if [ "$W_DISK" = "nvme0n1" ]; then
            log "p1: grub.cfg already targets $W_DISK"
        else
            log "p1: retarget grub.cfg nvme0n1 -> $W_DISK"
            if ! sy-efi-grub "$W_DEV" nvme0n1 "$W_DISK" "$W_SIZE" > "$RUNDIR/sy-efi-grub.out" 2>&1; then
                cat "$RUNDIR/sy-efi-grub.out" >> "$LOG_BUF" 2>/dev/null
                fail "grub retarget failed: $(cat "$RUNDIR/sy-efi-grub.out" 2>/dev/null)"
            fi
            cat "$RUNDIR/sy-efi-grub.out" >> "$LOG_BUF" 2>/dev/null
            log "p1: $(cat "$RUNDIR/sy-efi-grub.out" 2>/dev/null)"
            sync
        fi
    fi
}

# p7 的 userdata 是否需要现场 mkfs.ext4：只有 images/userdata.img 是「普通文件且不是符号链接」
# 时才不格式化（write_part 7 会把它写进去）。判定必须与 write_part() 的可选镜像跳过口径
# （-L 或 ! -f → 跳过写入）互为反面，统一走本函数。
# 旧写法 `[ ! -f ... ]` 会跟随符号链接：U 盘放一个 images/userdata.img -> 任意普通文件 的链接时，
# write_part 以“符号链接”跳过写入，这里 -f 又判成“存在”跳过 mkfs，p7 原样未格式化，
# 安装器却照常打印 SY_INSTALL_OK（假成功，目标系统 /data 挂不上）。
userdata_image_is_regular() {
    [ ! -L "$PAYLOAD/images/userdata.img" ] && [ -f "$PAYLOAD/images/userdata.img" ]
}

# 铸基（自动安装）单次尝试：由父流程放在子 shell 中执行；
# 任一失败调用 fail() 记录原因并退出子 shell，父流程据 GUI/文本模式决定重试或展示兜底。
install_attempt() {
    IN_INSTALL=1
    log "partitioning /dev/$TARGET from /etc/sy-layout"
    ui_progress 8 0
    sy-gpt "/dev/$TARGET" /etc/sy-layout > "$RUNDIR/sy-gpt.out" 2>&1
    GPT_RC=$?
    cat "$RUNDIR/sy-gpt.out"
    cat "$RUNDIR/sy-gpt.out" >> "$LOG_BUF" 2>/dev/null
    [ "$GPT_RC" -eq 0 ] || fail "sy-gpt failed rc=$GPT_RC"

    # 等内核/设备节点出现（sy-gpt 已发 BLKRRPART）；等待全部 7 个分区节点，避免只等部分节点导致写盘竞争。
    i=0
    MISSING=""
    while [ "$i" -lt 20 ]; do
        MISSING=""
        for pn in 1 2 3 4 5 6 7; do
            [ -b "/dev/${TARGET}p${pn}" ] || MISSING="$MISSING p${pn}"
        done
        [ -z "$MISSING" ] && break
        sleep 1
        i=$((i + 1))
    done
    [ -z "$MISSING" ] || fail "partition nodes did not appear after sy-gpt:$MISSING"
    ui_progress 18 0

    # 分区与镜像对应关系来自 policy/partition.json（构建 build-install-usb-image.sh 时写入）。
    # p1=efi.img p2=system.img p3=vendor.img p4=sys_prod(img 缺) p5=chip_prod(img 缺) p6=eng_system.img p7=userdata(img 缺)
    write_part 1 efi.img required
    ui_progress 36 1
    write_part 2 system.img required
    ui_progress 55 1
    write_part 3 vendor.img required
    ui_progress 66 1
    write_part 4 sys_prod.img
    ui_progress 72 2
    write_part 5 chip_prod.img
    ui_progress 77 2
    write_part 6 eng_system.img required
    ui_progress 84 2
    write_part 7 userdata.img

    # 目标盘 p1 已写入的是目标系统专用 efi.img（内含 grub.cfg 指向所选盘的 p2/p3/p7 与
    # vmlinux.efi/ramdisk.img；多盘时盘名已在 write_part 内 sy-efi-grub 等长改写并复扫），
    # 不是安装 U 盘的安装器 GRUB；所以重启不会再次进入安装器。
    log "target GRUB: p1 contains target efi.img (grub.cfg -> ${TARGET}p2/p3/p7, vmlinux.efi + ramdisk.img)"

    # 首版载荷没有 userdata.img（与 flash.sh 不加 -u 一致）；空盘首次安装时格式化一个干净 ext4，
    # 保证目标系统启动时 /data 可挂载。若将来提供 userdata.img，上面的 write_part 会覆盖写入。
    # 判定走 userdata_image_is_regular（与 write_part 跳过口径互为反面）：符号链接/非普通文件一律按“没有”处理并现场格式化。
    if ! userdata_image_is_regular; then
        if [ -L "$PAYLOAD/images/userdata.img" ]; then
            log "p7: images/userdata.img is a symlink (ignored) -> mkfs.ext4 fresh userdata on /dev/${TARGET}p7"
        else
            log "p7: no userdata.img -> mkfs.ext4 fresh userdata on /dev/${TARGET}p7"
        fi
        if ! mke2fs -t ext4 -F -L userdata "/dev/${TARGET}p7" > "$RUNDIR/sy-mkfs.out" 2>&1; then
            cat "$RUNDIR/sy-mkfs.out" >> "$LOG_BUF" 2>/dev/null
            fail "mke2fs userdata failed: $(cat "$RUNDIR/sy-mkfs.out" 2>/dev/null)"
        fi
        if ! e2fsck -fn "/dev/${TARGET}p7" > "$RUNDIR/sy-fsck.out" 2>&1; then
            cat "$RUNDIR/sy-fsck.out" >> "$LOG_BUF" 2>/dev/null
            fail "e2fsck userdata failed: $(cat "$RUNDIR/sy-fsck.out" 2>/dev/null)"
        fi
        log "p7: userdata ext4 formatted and fsck clean"
    fi

    sync
    ui_progress 96 3
    log "SY_INSTALL_OK device=/dev/$TARGET verified=sha256 partitions=7"
    log "SY_LOG_NOTE result=ok report=none (reports are written on failure only)"
    ui_progress 99 3
    return 0
}

if [ "$GUI" = "1" ]; then
    UI_SCENE=install
    UI_TITLE="铸基"
    UI_SUBTITLE=""
    UI_LINGSHU=""
    UI_REASON=""
    UI_CODE=""
    UI_OPTIONS=""
    UI_PROGRESS=5
    UI_PHASE=0
    printf '%s\n' "5 0" > "$PROGRESS_FILE" 2>/dev/null
    ui_reset_event
    ui_write_state
    AUTO_RETRY_DONE=0
    while :; do
        rm -f "$FAIL_FILE" 2>/dev/null
        if ( install_attempt ); then
            break
        fi
        _if_reason=$(sed -n '1p' "$FAIL_FILE" 2>/dev/null)
        [ -n "$_if_reason" ] || _if_reason="install attempt failed"
        log "install attempt failed: $_if_reason"
        if [ "$AUTO_RETRY_DONE" = "0" ]; then
            AUTO_RETRY_DONE=1
            log "auto retry once (graphical progress remains monotonic)"
            continue
        fi
        _if_code=$(ui_install_fail_code "$_if_reason")
        _if_zh=$(ui_install_fail_reason "$_if_code")
        log "SY_INSTALL_FAIL_UI code=$_if_code"
        ui_show_fail "$_if_code" "$_if_zh" "retry,replace_usb,exit"
        _if_wait=1
        while [ "$_if_wait" = "1" ]; do
            ui_wait_event 0
            _if_ev="$UI_EV"
            case "$_if_ev" in
                option=retry)
                    log "user chose retry from failure page"
                    ui_read_progress
                    UI_SCENE=install
                    UI_REASON=""
                    UI_CODE=""
                    UI_OPTIONS=""
                    ui_reset_event
                    ui_write_state
                    _if_wait=0
                    ;;
                option=replace_usb)
                    log "user chose replace_usb; sync + safe shutdown"
                    ui_stop_process
                    ui_cleanup_mounts
                    sync
                    poweroff -f
                    exit 1
                    ;;
                option=exit)
                    log "user chose safe exit"
                    ui_stop_process
                    ui_cleanup_mounts
                    sync
                    poweroff -f
                    exit 1
                    ;;
            esac
        done
    done

    # 大政归位：完成后不自动重启、不倒计时，等待用户点击【立即重启】或【暂不重启】。
    UI_SCENE=done
    UI_TITLE="安装完成"
    UI_SUBTITLE=""
    UI_LINGSHU="主君，营室已功成，可重启入新境。"
    UI_PROGRESS=100
    UI_PHASE=3
    UI_REASON=""
    UI_CODE=""
    UI_OPTIONS=""
    ui_reset_event
    ui_write_state
    log "install complete: waiting for user reboot/stay choice"
    while :; do
        ui_wait_event 0
        _dn_ev="$UI_EV"
        case "$_dn_ev" in
            reboot)
                log "user chose reboot"
                break
                ;;
            stay)
                log "user chose stay / safe power off"
                UI_SCENE=stay
                ui_write_state
                sleep 2
                ui_stop_process
                ui_cleanup_mounts
                sync
                poweroff -f
                exit 0
                ;;
        esac
    done
    sync
    ui_stop_process
    ui_cleanup_mounts
    sync
    log "SY_REBOOT_REQUESTED device=/dev/$TARGET"
    sync
    if [ -x /bin/sy-reboot ]; then
        /bin/sy-reboot
    fi
    if command -v reboot >/dev/null 2>&1; then
        reboot -f 2>/dev/null || true
    fi
    # sy-reboot 不可用或重启调用失败时退回安全关机，绝不假称已重启。
    log "reboot unavailable or failed; falling back to poweroff -f"
    poweroff -f
    exit 1
fi

# 文本/串口模式：保持原交互，一次失败即关机。
rm -f "$FAIL_FILE" 2>/dev/null
if ! ( install_attempt ); then
    _tx_reason=$(sed -n '1p' "$FAIL_FILE" 2>/dev/null)
    [ -n "$_tx_reason" ] || _tx_reason="install attempt failed"
    log "install failed: $_tx_reason"
    umount "$PAYLOAD" 2>/dev/null
    umount "$ESP_MNT" 2>/dev/null
    umount "$PAYLOAD_RW_MNT" 2>/dev/null
    sync
    poweroff -f
    exit 1
fi
log "remove installation USB disk, then power off/reboot"
umount "$PAYLOAD" 2>/dev/null
sync
sleep 3
# 底座 toybox 只提供了 poweroff 符号链接；文本模式用 poweroff -f 结束安装器，
# 用户拔掉 U 盘后按电源键重新上电即从目标盘启动。
poweroff -f
sleep 5
exit 0
