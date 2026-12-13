#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# Test-only: system requests a structured private read, cannot self-approve,
# waits for root approval, consumes the token, then runs the cross-owner negative probe.
exec >> /data/shuyuan_owner_system.log 2>&1
echo "[owner-system] start uid=$(id -u)"
sleep 12
rc=0
/system/bin/shuyuan_status --structured-approver-request \
    --log /data/shuyuan_structured_request.log
request_rc=$?
echo "[owner-system] structured_request_rc=$request_rc"
[ "$request_rc" -ne 0 ] && rc=$request_rc
/system/bin/shuyuan_status --structured-approver-consume \
    --log /data/shuyuan_structured_consume.log
consume_rc=$?
echo "[owner-system] structured_consume_rc=$consume_rc"
[ "$consume_rc" -ne 0 ] && rc=$consume_rc
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log
cross_rc=$?
echo "[owner-system] cross_owner_rc=$cross_rc"
[ "$cross_rc" -ne 0 ] && rc=$cross_rc
echo "[owner-system] rc=$rc"
sync
