#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# system(1000) 身份跑 CR-005 三段式：
#   1. 无凭证跨属主派发/收口 → 必须 -4（fail-closed 回归）；
#   2. 申请 dispatch/finish 两张凭证（subject=uid:1000）；
#   3. 等 root 批准后持凭证放行，并验证 digest 不匹配与重放都被拒。
# 任务 ID 由 root 的 --create-root-task 在 20 秒时写入。
# 注意：/data/local/tmp 属主是 2000，system 写不进去；本脚本的日志落 /data 根。
exec >> /data/shuyuan_cross_diag.log 2>&1
echo "[cross-owner] script start uid=$(id -u)"
sleep 32
echo "[cross-owner] waking uid=$(id -u) tasks=$(cat /data/local/tmp/shuyuan_root_task.txt 2>/dev/null)"
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log
echo "[cross-owner] no_token_probe_rc=$?"
/system/bin/shuyuan_status --request-cross-owner-approvals --log /data/shuyuan_v2_probe.log
echo "[cross-owner] request_rc=$?"
/system/bin/shuyuan_status --consume-cross-owner-approvals --log /data/shuyuan_v2_probe.log
echo "[cross-owner] consume_rc=$?"
# TTL 过期负向：等 320 秒（> 300 秒）再消费 root 已批准的 deadline:T4 凭证。
/system/bin/shuyuan_status --ttl-expiry-probe --log /data/shuyuan_v2_probe.log
echo "[cross-owner] ttl_probe_rc=$?"
sync
