#!/bin/bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 上传一份安装失败报告包（目录内含 meta.txt / install.log / dmesg.txt / probe.txt）。
#
# 两个后端：
#   repo  第一版正式版发布前：提交并推送到仓库 install-logs/<report-id>/
#   http  第一版正式版发布后：把报告目录打成 tar.gz，POST 到日志归集服务（ENDPOINT）
#
# 配置优先级（高 → 低）：环境变量 → scripts/installer/log-destination.conf → 自动。
#   环境变量：SY_LOG_BACKEND=repo|http  SY_LOG_ENDPOINT=<url>  SY_LOG_TOKEN=<bearer>
#             SY_LOG_CACERT=<pem>（可选：自签/私有 CA 的 HTTPS 证书，传给 curl --cacert）
#   自动规则：仓库出现正式版 tag（v[0-9]* 且不带 -rc/-dev 等预发布后缀）→ http，否则 → repo。
#   过渡期确需在正式版后继续用 repo 后端：SY_LOG_ALLOW_AFTER_RELEASE=1。
#   repo 后端自测：SY_LOG_NO_PUSH=1 只提交不推送。
#
# 用法: bash scripts/installer/upload-install-log.sh <report-dir>
#   repo 后端要求 <report-dir> 位于 <repo>/install-logs/ 下；
#   http 后端接受任意路径下含四件套的报告目录。
# 退出码: 0 成功；1 报告包无效（缺文件/超限/硬链接/改动已提交报告/文件被 .gitignore 忽略）；2 参数或配置错误；3 正式版后 repo 入库已日落；4 上传失败。
set -euo pipefail

REPORT_ARG=${1:-}
if [ -z "$REPORT_ARG" ]; then
    echo "usage: upload-install-log.sh <report-dir>" >&2
    exit 2
fi
# 在 cd 到 REPO_ROOT 之前记下调用者当前目录：相对路径的 <report-dir> 按调用者 cwd
# 解析（http 后端接受任意路径），调用者 cwd 下不存在时再回退到仓库根目录（兼容旧用法）。
CALLER_PWD=$(pwd)

REPO_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
REPO_REAL=$(cd "$REPO_ROOT" && pwd -P)
cd "$REPO_ROOT"

# ---- 读取可选配置 scripts/installer/log-destination.conf ----
CONF_BACKEND=""
CONF_ENDPOINT=""
CONF_TOKEN=""
CONF_CACERT=""
CONF="$REPO_ROOT/scripts/installer/log-destination.conf"
if [ -f "$CONF" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line%$'\r'}
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *=*) ;; *) continue ;; esac
        key=${line%%=*}
        val=${line#*=}
        # 去首尾空白
        key=$(printf '%s' "$key" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        val=$(printf '%s' "$val" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        case "$key" in
            BACKEND)  CONF_BACKEND=$val ;;
            ENDPOINT) CONF_ENDPOINT=$val ;;
            TOKEN)    CONF_TOKEN=$val ;;
            CACERT)   CONF_CACERT=$val ;;
        esac
    done < "$CONF"
fi

BACKEND=${SY_LOG_BACKEND:-$CONF_BACKEND}
ENDPOINT=${SY_LOG_ENDPOINT:-$CONF_ENDPOINT}
TOKEN=${SY_LOG_TOKEN:-$CONF_TOKEN}
CACERT=${SY_LOG_CACERT:-$CONF_CACERT}

# ---- 正式版 tag 检测（日落条款判定）----
RELEASE_TAG=$(git tag -l 'v[0-9]*' | grep -Ev -- '-' | sort -V | tail -n 1 || true)

if [ -z "$BACKEND" ]; then
    if [ -n "$RELEASE_TAG" ]; then
        BACKEND=http
    else
        BACKEND=repo
    fi
fi

# ---- 定位并校验报告包 ----
case "$REPORT_ARG" in
    /*) ABS="$REPORT_ARG" ;;
    *)
        if [ -d "$CALLER_PWD/$REPORT_ARG" ]; then
            ABS=$(cd "$CALLER_PWD/$REPORT_ARG" && pwd)
        elif [ -d "$REPO_ROOT/$REPORT_ARG" ]; then
            ABS=$(cd "$REPO_ROOT/$REPORT_ARG" && pwd)
        else
            ABS="$REPO_ROOT/$REPORT_ARG"
        fi
        ;;
esac
[ -d "$ABS" ] || { echo "ERROR: report dir not found: $REPORT_ARG" >&2; exit 2; }
ABS=$(cd "$ABS" && pwd)
if [ -L "$ABS" ]; then
    echo "ERROR: refusing symlink report directory: $ABS" >&2
    exit 1
fi
ABS=$(cd "$ABS" && pwd -P)
NAME=$(basename "$ABS")
# 与 log-receiver.py 的 REPORT_ID_RE 保持同一口径：报告目录名会进入 tar 参数、
# HTTP 头和接收端落盘路径；拒绝 '-' 开头、空白/换行（防选项注入与 HTTP 头注入）以及超长名。
if ! [[ "$NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
    echo "ERROR: invalid report directory name '$NAME' (want [A-Za-z0-9][A-Za-z0-9._-]{0,127})" >&2
    exit 2
fi
REL=${ABS#"$REPO_REAL"/}

# 报告包来自 U 盘/他人提交：拒绝符号链接、硬链接与特殊文件，避免 git/tar 把宿主机
# 其他文件打进日志库或 HTTP 上传包（GNU tar 对硬链接会生成 LNKTYPE 成员，
# log-receiver.py 只接受普通文件/目录，会在解包阶段以 400 拒收）。
UNSAFE=$(find "$ABS" -mindepth 1 \( -type l -o \( -type f -links +1 \) -o \( ! -type f ! -type d \) \) -print -quit)
if [ -n "$UNSAFE" ]; then
    echo "ERROR: refusing report $NAME: contains symlink, hardlink or special file: $UNSAFE" >&2
    exit 1
fi

# 与接收端 MAX_MEMBERS=200 对齐：http 后端执行 `tar -czf -C parent -- NAME` 时
# 会把顶层报告目录本身也打成一个成员，因此报告目录内条目最多 199。旧版不限制，
# 200+ 条目的报告会先被打包上传，再被接收端以 400 too many members 拒绝。
MEMBER_COUNT=$(find "$ABS" -mindepth 1 -printf '.' | wc -c | tr -d '[:space:]')
if [ "${MEMBER_COUNT:-0}" -gt 199 ]; then
    echo "ERROR: report $NAME has ${MEMBER_COUNT:-0} entries; tar would exceed receiver member limit 200 (top-level dir + entries)" >&2
    exit 1
fi

for f in meta.txt install.log dmesg.txt probe.txt; do
    [ ! -L "$ABS/$f" ] && [ -f "$ABS/$f" ] && [ -s "$ABS/$f" ] ||
        { echo "ERROR: missing or empty $f in $NAME" >&2; exit 1; }
done

# 20 MiB 上限按报告内普通文件字节总和计算（与 Windows/Linux 收集器同口径）。
# 旧实现用 `du -sk` 按文件系统块取整：ext4 上 19.53 MiB 的 198×101 KiB 报告
# 会被算成 20596 KiB 误拒；NTFS 上小文件常驻 MFT 计 0 块，刚过 20 MiB 的报告
# 反而可能被放行。字节口径不受文件系统影响。
SIZE_BYTES=$(find "$ABS" -type f -printf '%s\n' | awk '{s+=$1} END{printf "%d\n", s+0}')
if [ "${SIZE_BYTES:-0}" -gt $((20 * 1024 * 1024)) ]; then
    echo "ERROR: report is ${SIZE_BYTES} bytes, limit is $((20 * 1024 * 1024)) bytes (20 MiB)" >&2
    exit 1
fi

# 不用 `sed | head -1`：pipefail 下 head 提前关管道会让 sed 收到 SIGPIPE(141)，
# set -e 直接把整个上传脚本中止。单进程 awk 读到首条匹配就退出，不产生管道。
RESULT=$(awk 'index($0, "result=") == 1 { print substr($0, 8); exit }' "$ABS/meta.txt")
REASON=$(awk 'index($0, "reason=") == 1 { print substr($0, 8); exit }' "$ABS/meta.txt" |
    cut -c1-120)

case "$BACKEND" in
    repo)
        if [ -n "$RELEASE_TAG" ] && [ "${SY_LOG_ALLOW_AFTER_RELEASE:-0}" != "1" ]; then
            echo "ERROR: formal release tag '$RELEASE_TAG' exists; uploading to install-logs/ is retired after the first formal release. Configure the new log destination (ENDPOINT in scripts/installer/log-destination.conf or SY_LOG_ENDPOINT; override for transition only: SY_LOG_ALLOW_AFTER_RELEASE=1)." >&2
            exit 3
        fi
        case "$ABS" in
            "$REPO_REAL/install-logs/"*) ;;
            *) echo "ERROR: report must be inside $REPO_REAL/install-logs" >&2; exit 2 ;;
        esac
        [ "$NAME" != "install-logs" ] || { echo "ERROR: refusing to commit install-logs/ root" >&2; exit 2; }

        if [ -z "$RELEASE_TAG" ]; then
            echo "NOTE: install-logs/ 是第一版正式版发布前的临时日志库；正式版发布后自动切换为 http 归集端。"
        else
            echo "WARN: 正式版 tag '$RELEASE_TAG' 已存在，SY_LOG_ALLOW_AFTER_RELEASE=1 过渡放行 repo 后端。"
        fi

        # 只增不改：已进入 HEAD 的报告必须与 HEAD 字节一致；任何工作区/暂存区改动
        # （改日志、加/删文件）都拒绝，避免把已提交证据改写后再提交。
        if git rev-parse --verify --quiet HEAD >/dev/null 2>&1 &&
           [ -n "$(git ls-tree -d --name-only HEAD -- "$REL" 2>/dev/null)" ]; then
            MODIFIED=$(git status --porcelain --untracked-files=all --ignored -- "$REL" 2>&1) || {
                echo "ERROR: cannot check committed report status: $MODIFIED" >&2
                exit 1
            }
            if [ -n "$MODIFIED" ]; then
                echo "ERROR: report $REL is already committed; install-logs is append-only (只增不改), refusing to modify it. Create a new report id instead." >&2
                printf '%s\n' "$MODIFIED" >&2
                exit 1
            fi
            echo "NOTE: $REL already committed; nothing to do"
        else
            # .gitignore 可能吞掉必需日志之外的附加证据文件（如 extra.log/boot.img）；
            # 旧实现只检查四件套，git add 静默漏掉被忽略文件却仍报上传成功。
            while IFS= read -r -d '' relfile; do
                relfile=${relfile#./}
                if git check-ignore -q -- "$REL/$relfile" 2>/dev/null; then
                    echo "ERROR: report file is ignored by .gitignore and would be silently dropped: $REL/$relfile" >&2
                    exit 1
                fi
            done < <(cd "$ABS" && find . -type f -print0)

            git add -- "$REL"
            # 防呆：报告内每个普通文件都必须真的进了暂存区（例如 *.log 规则曾把 install.log 吞掉）。
            while IFS= read -r -d '' relfile; do
                relfile=${relfile#./}
                if ! git ls-files --error-unmatch -- "$REL/$relfile" >/dev/null 2>&1; then
                    echo "ERROR: $REL/$relfile was not staged by git add (ignored by .gitignore?)" >&2
                    exit 1
                fi
            done < <(cd "$ABS" && find . -type f -print0)
            if git diff --cached --quiet -- "$REL"; then
                echo "NOTE: $REL already committed; nothing to do"
            else
                # --only 限定只提交本条日志路径，不能把用户已暂存的其他改动一起卷进日志提交。
                git commit --only -m "install-logs: add $NAME (result=${RESULT:-unknown})" \
                           -m "reason: ${REASON:-n/a}" -- "$REL"
            fi
        fi

        if [ "${SY_LOG_NO_PUSH:-0}" = "1" ]; then
            echo "SY_LOG_COMMIT=$(git rev-parse --short HEAD) (push skipped: SY_LOG_NO_PUSH=1)"
            exit 0
        fi

        BRANCH=$(git rev-parse --abbrev-ref HEAD)
        git push origin "$BRANCH"
        echo "SY_LOG_UPLOADED backend=repo dir=$REL commit=$(git rev-parse --short HEAD) branch=$BRANCH"
        ;;

    http)
        if [ -z "$ENDPOINT" ]; then
            if [ -n "$RELEASE_TAG" ]; then
                echo "ERROR: formal release tag '$RELEASE_TAG' exists; repo upload is retired after the first formal release. Configure the new log destination: ENDPOINT= in scripts/installer/log-destination.conf (or SY_LOG_ENDPOINT=http://host:port/v1/install-logs)." >&2
                exit 3
            fi
            echo "ERROR: backend=http requires ENDPOINT (scripts/installer/log-destination.conf or SY_LOG_ENDPOINT)" >&2
            exit 2
        fi
        command -v curl >/dev/null 2>&1 || { echo "ERROR: curl not found (required for http backend)" >&2; exit 2; }
        command -v tar >/dev/null 2>&1 || { echo "ERROR: tar not found (required for http backend)" >&2; exit 2; }

        TMP=$(mktemp -d "${TMPDIR:-/tmp}/sy-log-upload.XXXXXX")
        trap 'rm -rf "$TMP"' EXIT
        BUNDLE="$TMP/$NAME.tar.gz"
        tar -czf "$BUNDLE" -C "$(dirname "$ABS")" -- "$NAME"
        BUNDLE_SHA=$(sha256sum "$BUNDLE" | cut -d' ' -f1)
        BUNDLE_BYTES=$(wc -c < "$BUNDLE" | tr -d '[:space:]')
        RESP="$TMP/response.txt"
        ERR="$TMP/curl.err"

        CURL_ARGS=(-sS --connect-timeout 10 --max-time 180
            -o "$RESP" -w '%{http_code}'
            -X POST "$ENDPOINT"
            -H "Content-Type: application/gzip"
            -H "X-Sy-Report-Id: $NAME"
            -H "X-Sy-Sha256: $BUNDLE_SHA"
            -H "Idempotency-Key: $BUNDLE_SHA"
            --data-binary "@$BUNDLE")
        if [ -n "$TOKEN" ]; then
            # D1054：Bearer token 不再放进 curl 命令行——`ps`/`/proc/<pid>/cmdline` 对同机
            # 任意本地用户可读，180 秒超时 × 3 次重试期间凭据一直摊在进程表里（CWE-214）。
            # 改写到本次私有 TMP（mktemp -d，0700）下的 0600 curl 配置文件，由 `curl -K` 读取。
            # token 含 CR/LF/其他控制字符直接拒绝（防配置文件行注入）；引号与反斜杠按 curl
            # 配置语法转义。
            case "$TOKEN" in
                *[[:cntrl:]]*)
                    echo "ERROR: SY_LOG_TOKEN contains control characters" >&2
                    exit 2
                    ;;
            esac
            TOKEN_ESC=${TOKEN//\\/\\\\}
            TOKEN_ESC=${TOKEN_ESC//\"/\\\"}
            CURL_CFG="$TMP/curl.cfg"
            ( umask 077; printf 'header = "Authorization: Bearer %s"\n' "$TOKEN_ESC" > "$CURL_CFG" ) || {
                echo "ERROR: cannot write curl config for bearer token" >&2
                exit 2
            }
            CURL_ARGS+=(-K "$CURL_CFG")
        fi
        if [ -n "$CACERT" ]; then
            CURL_ARGS+=(--cacert "$CACERT")
        fi

        ATTEMPT=1
        MAX_ATTEMPTS=3
        HTTP_CODE="000"
        while :; do
            CURL_RC=0
            HTTP_CODE=$(curl "${CURL_ARGS[@]}" 2>"$ERR") || CURL_RC=$?
            if [ "$CURL_RC" -eq 0 ]; then
                case "$HTTP_CODE" in
                    2*) break ;;
                    429|5*) : ;;
                    *)
                        echo "ERROR: log receiver rejected upload: HTTP $HTTP_CODE" >&2
                        [ -s "$RESP" ] && head -c 2000 "$RESP" >&2 && echo >&2
                        exit 4
                        ;;
                esac
            fi
            if [ "$ATTEMPT" -ge "$MAX_ATTEMPTS" ]; then
                echo "ERROR: http upload failed after $MAX_ATTEMPTS attempts (curl rc=$CURL_RC http=$HTTP_CODE)" >&2
                [ -s "$ERR" ] && head -c 1000 "$ERR" >&2 && echo >&2
                [ -s "$RESP" ] && head -c 2000 "$RESP" >&2 && echo >&2
                exit 4
            fi
            SLEEP=$((ATTEMPT * 2))
            echo "WARN: upload attempt $ATTEMPT failed (curl rc=$CURL_RC http=$HTTP_CODE), retry in ${SLEEP}s" >&2
            sleep "$SLEEP"
            ATTEMPT=$((ATTEMPT + 1))
        done

        echo "SY_LOG_UPLOADED backend=http report=$NAME endpoint=$ENDPOINT http=$HTTP_CODE bytes=$BUNDLE_BYTES sha256=$BUNDLE_SHA"
        if [ -s "$RESP" ]; then
            echo "SY_LOG_RESPONSE $(head -c 500 "$RESP" | tr '\n' ' ')"
        fi
        ;;

    *)
        echo "ERROR: unknown backend '$BACKEND' (expected repo or http)" >&2
        exit 2
        ;;
esac