#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 从安装 U 盘（或已挂载目录）收集营室失败报告包到仓库 install-logs/。
# 用法:
#   bash scripts/installer/collect-install-log.sh --from-path /media/user/USB/SY-LOGS
#   bash scripts/installer/collect-install-log.sh --device /dev/sdb1   # FAT32 ESP，只读挂载
#   ... --note "3A6000 首次安装，NVMe 写盘后报错"
# 收集完成后用 upload-install-log.sh 提交。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
DEST_ROOT="$REPO_ROOT/install-logs"
FROM_PATH=""
DEVICE=""
NOTE=""

json_escape() {
    # 逐字节按 JSON 规则转义：反斜杠/引号/换行/回车/制表/退格/换页显式转义，
    # 其余 U+0000..U+001F 控制字符转 \u00XX（NUL 无法存在 bash 变量中）。
    # 旧实现只处理 \、"、\t、\r、\n，--note 带 \x01/\x1b/\b/\f 时会写出非法 JSON。
    local s=$1 out="" c code esc i
    local LC_ALL=C
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        case "$c" in
            '\') out+='\\' ;;
            '"') out+='\"' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            $'\b') out+='\b' ;;
            $'\f') out+='\f' ;;
            *)
                printf -v code '%d' "'$c"
                if [ "$code" -lt 32 ]; then
                    printf -v esc '\\u%04x' "$code"
                    out+=$esc
                else
                    out+=$c
                fi
                ;;
        esac
    done
    printf '%s' "$out"
}

# 冲突时生成合法且不超过 128 字符的报告目录名（对齐 REPORT_ID_RE）。
# 旧写法直接拼 "$BASE-$n"：BASE 长 127/128 时得到 129/130 字符，收集能落盘，
# 但 upload-install-log.sh / log-receiver.py 会以 invalid report directory name 拒收。
report_dest_name() {
    local base="$1" n="$2" suffix keep
    suffix="-$n"
    keep=$((128 - ${#suffix}))
    printf '%s%s\n' "${base:0:keep}" "${suffix}"
}

# 四件套必须存在、非空、是普通文件，且目录项大小写精确为小写：
# FAT32 挂载大小写不敏感，仅用 [ -f "$dir/META.TXT" ] 可能误接受大写文件名，
# 上传后解包到 ext4 接收端会因缺小写文件被拒收。
required_files_ok() {
    local dir="$1" name entry
    for name in meta.txt install.log dmesg.txt probe.txt; do
        local found=0
        for entry in "$dir"/*; do
            [ -f "$entry" ] || continue
            [ "$(basename -- "$entry")" = "$name" ] || continue
            if [ -s "$entry" ]; then
                found=1
                break
            fi
        done
        [ "$found" -eq 1 ] || return 1
    done
    return 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --from-path)
            [ $# -ge 2 ] || { echo "ERROR: --from-path requires a value" >&2; exit 2; }
            FROM_PATH=$2; shift 2 ;;
        --device)
            [ $# -ge 2 ] || { echo "ERROR: --device requires a value" >&2; exit 2; }
            DEVICE=$2; shift 2 ;;
        --note)
            [ $# -ge 2 ] || { echo "ERROR: --note requires a value" >&2; exit 2; }
            NOTE=$2; shift 2 ;;
        -h|--help) sed -n '4,10p' "$0"; exit 0 ;;
        *) echo "ERROR: unknown argument $1" >&2; exit 2 ;;
    esac
done

[ -n "$FROM_PATH" ] || [ -n "$DEVICE" ] || { echo "ERROR: need --from-path or --device" >&2; exit 2; }
if [ -n "$FROM_PATH" ] && [ -n "$DEVICE" ]; then
    echo "ERROR: --from-path and --device are mutually exclusive" >&2
    exit 2
fi
# --from-path 的任意一级路径都不能是符号链接：只在最后检查 `-L "$FROM_PATH"`
# 会漏掉父目录是符号链接（如 linkroot -> realroot，而 realroot/SY-LOGS 是真实目录）
# 或带尾斜杠的情况，旧版会跟随链接把链接目标里的报告收进 install-logs 并上传。
# 用 cd -L 与 cd -P 的落点对比判断整条路径是否经过符号链接。
if [ -n "$FROM_PATH" ] && [ -d "$FROM_PATH" ]; then
    FROM_PATH_PHYS="$(CDPATH= cd -P -- "$FROM_PATH" 2>/dev/null && pwd -P)" || {
        echo "ERROR: cannot resolve --from-path: $FROM_PATH" >&2
        exit 2
    }
    FROM_PATH_LOGICAL="$(CDPATH= cd -L -- "$FROM_PATH" 2>/dev/null && pwd -L)" || {
        echo "ERROR: cannot resolve --from-path: $FROM_PATH" >&2
        exit 2
    }
    if [ "$FROM_PATH_PHYS" != "$FROM_PATH_LOGICAL" ]; then
        echo "ERROR: $FROM_PATH contains a symbolic link component, refusing to collect" >&2
        exit 2
    fi
fi
mkdir -p "$DEST_ROOT"

TMP_MNT=""
STAGING=""
cleanup() {
    if [ -n "$STAGING" ]; then rm -rf "$STAGING" 2>/dev/null || true; fi
    if [ -n "$TMP_MNT" ] && mountpoint -q "$TMP_MNT"; then
        umount "$TMP_MNT" || true
    fi
    if [ -n "$TMP_MNT" ]; then rmdir "$TMP_MNT" 2>/dev/null || true; fi
}
trap cleanup EXIT

if [ -n "$DEVICE" ]; then
    TMP_MNT=$(mktemp -d /tmp/sy-log-mnt.XXXXXX)
    # 该内核只内建 cp437、默认 cp936；脚本可能运行在同样精简的宿主/PE 环境，
    # 显式指定 iocharset/codepage，避免 mount 因 “codepage cp936 not found” 失败。
    mount -t vfat -o ro,iocharset=utf8,codepage=437 "$DEVICE" "$TMP_MNT"
    FROM_PATH="$TMP_MNT"
fi

if [ -L "$FROM_PATH/SY-LOGS" ]; then
    echo "ERROR: $FROM_PATH/SY-LOGS is a symlink, refusing to collect" >&2
    exit 2
elif [ -d "$FROM_PATH/SY-LOGS" ]; then
    SRC="$FROM_PATH/SY-LOGS"
elif [ -L "$FROM_PATH" ]; then
    echo "ERROR: $FROM_PATH is a symlink, refusing to collect" >&2
    exit 2
elif [ "$(basename "$FROM_PATH")" = "SY-LOGS" ]; then
    SRC="$FROM_PATH"
else
    echo "ERROR: $FROM_PATH does not look like SY-LOGS (missing marker dir/file)" >&2
    exit 2
fi

# collected.json 的 source 记录真实来源：--device 记录设备路径；--from-path 记录解析后的
# SY-LOGS 目录路径（与 Windows 收集器 source=解析后的 SY-LOGS 路径口径一致），
# 旧实现一律写 "$DEVICE"，--from-path 模式下 source 恒为空串。
if [ -n "$DEVICE" ]; then
    SOURCE_VALUE="$DEVICE"
else
    SOURCE_VALUE="$(CDPATH= cd -P -- "$SRC" 2>/dev/null && pwd -P)" || SOURCE_VALUE="$SRC"
fi

COUNT=0
SKIPPED=0
for d in "$SRC"/*; do
    [ -d "$d" ] || continue
    # 报告包来自不可信的 U 盘/外部目录：目录或内部任意条目是符号链接、硬链接，
    # 或者含设备/FIFO/套接字等特殊文件，都可能把宿主机文件拷进 install-logs 并随后被上传。
    # 硬链接在 cp -a 后会保留，上传 tar 时变 LNKTYPE 成员，log-receiver.py 会以 400 拒收。
    if [ -L "$d" ]; then
        echo "ERROR: refusing symlink report entry: $d (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    BASE=$(basename "$d")
    # 与 upload-install-log.sh / log-receiver.py 的 REPORT_ID_RE 保持同一口径。
    if ! [[ "$BASE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
        echo "ERROR: invalid report directory name: $BASE (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    UNSAFE=$(find "$d" -mindepth 1 \( -type l -o \( -type f -links +1 \) -o \( ! -type f ! -type d \) \) -print -quit)
    if [ -n "$UNSAFE" ]; then
        echo "ERROR: refusing report $BASE: contains symlink, hardlink or special file: $UNSAFE (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 与 upload-install-log.sh / log-receiver.py 同口径：四件套缺一、为空或大小写不符都拒收；
    # 单个坏报告跳过，不阻断同一 U 盘里排在其后的合法报告（与 Windows 收集器一致）。
    if ! required_files_ok "$d"; then
        echo "ERROR: refusing report $BASE: missing/empty required files meta.txt/install.log/dmesg.txt/probe.txt (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if [ -e "$d/collected.json" ] && [ ! -f "$d/collected.json" ]; then
        echo "ERROR: refusing report $BASE: collected.json is not a regular file (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # log-receiver.py MAX_MEMBERS=200：顶层报告目录 + collected.json 占 2，来源子项最多 198。
    MEMBER_COUNT=$(find "$d" -mindepth 1 -printf '.' | wc -c | tr -d '[:space:]')
    if [ "${MEMBER_COUNT:-0}" -gt 198 ]; then
        echo "ERROR: refusing report $BASE: ${MEMBER_COUNT} entries exceed 198 member limit (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 来源是不可信 U 盘：先量体积再拷，避免超大报告把宿主机磁盘写满。
    # 与 upload-install-log.sh 的 20 MiB（20971520 字节）入库上限同口径；
    # 不用 `du -sk`：它按文件系统块取整计费，ext4 上会把 19.53 MiB 的
    # 198×101 KiB 报告算成 20592 KiB 误拒，NTFS 上又会把常驻小文件算 0 漏拒。
    REPORT_BYTES=$(find "$d" -type f -printf '%s\n' | awk '{s+=$1} END{printf "%d\n", s+0}')
    if [ "${REPORT_BYTES:-0}" -gt $((20 * 1024 * 1024)) ]; then
        echo "ERROR: refusing report $BASE: ${REPORT_BYTES} bytes exceeds 20 MiB upload limit (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    DEST="$DEST_ROOT/$BASE"
    n=1
    # 悬空符号链接对 [ -e ] 为假；只用 -e 会把已有悬空链接当作空位，
    # 随后 mv -T 拒绝覆盖非目录并中断整次收集。必须同时用 -L 检查目录项是否存在。
    while [ -e "$DEST" ] || [ -L "$DEST" ]; do
        n=$((n + 1))
        DEST="$DEST_ROOT/$(report_dest_name "$BASE" "$n")"
    done
    # 先复制到同目录 staging，复验并补写 collected.json 后再原子改名：
    # 拷贝/写元数据失败或加入 collected.json 后超限，都不会留下半成品 DEST。
    STAGING=$(mktemp -d "$DEST_ROOT/.staging.XXXXXX") || { echo "ERROR: cannot create staging dir" >&2; exit 2; }
    if ! cp -a "$d"/. "$STAGING"/; then
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: failed to copy report $BASE (staging removed)" >&2
        exit 2
    fi
    # cp -a 会把源目录权限一并套到 staging 上；只读来源（如 0555 挂载/目录）会让
    # 后续写 collected.json 以 Permission denied 失败（非 root 收集时实测复现）。
    # staging 归当前收集用户所有，复制后强制恢复属主可写可进入。
    if ! chmod u+rwx -- "$STAGING"; then
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: cannot make staging writable for $BASE (staging removed)" >&2
        exit 2
    fi
    if ! required_files_ok "$STAGING"; then
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: report $BASE incomplete after copy (staging removed, skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    # 源包里已有 collected.json 就用本次收集元数据覆盖；来源已确认无符号链接和特殊文件。
    rm -f -- "$STAGING/collected.json" || {
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: failed to replace collected.json for $BASE (staging removed)" >&2
        exit 2
    }
    # 注意不能用 `if ! { ...; } > 文件; then`：bash 在复合命令重定向失败时
    # 会让 `!` 后的条件走向假分支并继续执行，旧版因此曾静默成功但没写 collected.json。
    if {
        printf '{\n'
        printf '  "report_id": "%s",\n' "$(json_escape "$(basename "$DEST")")"
        printf '  "collected_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '  "host": "%s",\n' "$(json_escape "$(uname -n 2>/dev/null || echo unknown)")"
        printf '  "collector": "collect-install-log.sh",\n'
        printf '  "source": "%s",\n' "$(json_escape "$SOURCE_VALUE")"
        printf '  "note": "%s"\n' "$(json_escape "$NOTE")"
        printf '}\n'
    } > "$STAGING/collected.json"; then
        :
    else
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: failed to write collected.json for $BASE (staging removed)" >&2
        exit 2
    fi
    # 20 MiB 上限按最终入库内容的文件字节总和计算，避免源目录刚好 20 MiB
    # 时补写 collected.json 后超限；与上传器同口径，不受文件系统块取整影响。
    STAGING_BYTES=$(find "$STAGING" -type f -printf '%s\n' | awk '{s+=$1} END{printf "%d\n", s+0}')
    if [ "${STAGING_BYTES:-0}" -gt $((20 * 1024 * 1024)) ]; then
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: refusing report $BASE: ${STAGING_BYTES} bytes exceeds 20 MiB limit after collected.json (skipped)" >&2
        SKIPPED=$((SKIPPED + 1))
        continue
    fi
    if ! mv -T "$STAGING" "$DEST"; then
        rm -rf "$STAGING"
        STAGING=""
        echo "ERROR: failed to finalize report $BASE (staging removed)" >&2
        exit 2
    fi
    STAGING=""
    echo "collected: ${DEST#$REPO_ROOT/}"
    COUNT=$((COUNT + 1))
done

if [ "$COUNT" -eq 0 ]; then
    if [ "$SKIPPED" -gt 0 ]; then
        echo "ERROR: no valid report collected under $SRC ($SKIPPED invalid skipped)" >&2
        exit 2
    fi
    echo "ERROR: no report found under $SRC" >&2
    exit 3
fi

echo "SY_LOG_COLLECTED count=$COUNT dir=$DEST_ROOT"
if [ "$SKIPPED" -gt 0 ]; then
    echo "WARN: skipped $SKIPPED invalid report(s) under $SRC" >&2
fi
echo "next: bash scripts/installer/upload-install-log.sh install-logs/<report-id>"