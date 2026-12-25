#!/system/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch QEMU 冒烟的一次性验证脚本。
# 由 shuyuan_verify.cfg 以 `/system/bin/sh /system/bin/shuyuan_verify.sh` 拉起；
# 不把整条命令塞进 init cfg，避免触发 init 的参数长度上限。
#
# D1074 / CR-047：本脚本以 root 运行（shuyuan_verify.cfg L9 `uid: root`），三份日志却落在
# /data 根——`/data` 为 `chown system system /data; chmod 0771 /data`（45 号报告前文），
# system(1000) 可在其中预置同名符号链接。旧的 `>` / `>>` 重定向会跟随末级符号链接：root
# 把任意 root 文件截断再续写（`> /data/shuyuan_selinux.log` 先截断、`>>` 接着追加），
# 悬空链接则让 root 在链接目标处新建文件。修法（与 D1070 的 shuyuan_approver_delay.sh 同口径）：
#   1. `set -C`（noclobber）：`>` 对已存在的普通文件 / 符号链接 / 悬空链接一律失败（不跟随、
#      不截断、不新建目标）；
#   2. 全脚本不再用 `>>` 追加（noclobber 不拦 append）：每份日志在 shell 分组里一次生成，
#      最后一句 `> 日志` 写出（`status_rc=$?` / `demo_rc=$?` 仍在分组内紧跟命令取退出码）；
#   3. 每次写出前先 `rm -f 旧日志`：对方预置的符号链接 / FIFO 先被删掉，脚本照常出日志；
#      对方抢在 `rm -f` 与 `>` 之间放回同名符号链接（或普通文件）→ 这次重定向失败
#      （该份日志缺失，冒烟判失败），不会把 root 的写入引走；抢放 FIFO 则 `>` 阻塞在 open
#      （POSIX noclobber 只对普通文件强制失败）——两者都只是同 uid 可做的 DoS。
#   4. 不处理中间目录链接：日志路径固定为 `/data/<name>`，`/data` 本身挂在 root 属主的 `/`
#      下，system 换不掉它。
set -C

sleep 25

# SELinux 侧证据：无策略的镜像上这些路径不存在，标记为 none，不参与严格判定。
rm -f /data/shuyuan_selinux.log
{
    if [ -f /sys/fs/selinux/enforce ]; then
        echo "enforce=$(cat /sys/fs/selinux/enforce)"
    else
        echo "enforce=none"
    fi
    ls -l /system/etc/selinux/targeted/policy/ 2>&1
    echo "config=$(cat /system/etc/selinux/config 2>/dev/null)"
    for s in lingtai_service jianguan_service heming_service lingzhong_service jingzhi_service; do
        p=$(pidof "$s" 2>/dev/null)
        if [ -n "$p" ]; then
            echo "$s pid=$p ctx=$(cat /proc/$p/attr/current 2>/dev/null)"
        else
            echo "$s pid=none"
        fi
    done
} > /data/shuyuan_selinux.log

rm -f /data/shuyuan_status.log
{
    /system/bin/shuyuan_status 2>&1
    echo "status_rc=$?"
} > /data/shuyuan_status.log

rm -f /data/shuyuan_demo.log
{
    /system/bin/shuyuan_demo_client 2>&1
    echo "demo_rc=$?"
} > /data/shuyuan_demo.log

# QEMU 由宿主 timeout 强杀，ext4 延迟分配可能让日志只有 inode、没有数据；
# 这里强制落盘，否则 debugfs 读回的是 0 字节空文件（会被误判成链路失败）。
sync
