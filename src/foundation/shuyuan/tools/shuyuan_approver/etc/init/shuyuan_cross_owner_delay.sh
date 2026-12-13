#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# system(1000) 身份：对 root 的任务做跨属主派发/收口，期望被拒（-4）。
# 任务 ID 由 root 的 --create-root-task 在 20 秒时写入。
# 注意：/data/local/tmp 属主是 2000，system 写不进去；本脚本的日志落 /data 根。
exec >> /data/shuyuan_cross_diag.log 2>&1
echo "[cross-owner] script start uid=$(id -u)"
sleep 40
echo "[cross-owner] waking uid=$(id -u) task=$(cat /data/local/tmp/shuyuan_root_task.txt 2>/dev/null)"
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log
echo "[cross-owner] rc=$?"
sync
