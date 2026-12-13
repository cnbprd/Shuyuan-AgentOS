#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# Test-only: root creates T1/T3/T4, then approves a system-owned structured request.
exec >> /data/shuyuan_owner_root.log 2>&1
echo "[owner-root] start uid=$(id -u)"
rc=0
/system/bin/shuyuan_status --create-root-task
root_rc=$?
echo "[owner-root] create_root_rc=$root_rc"
[ "$root_rc" -ne 0 ] && rc=$root_rc
/system/bin/shuyuan_status --structured-approver-approve \
    --log /data/shuyuan_structured_approve.log
approve_rc=$?
echo "[owner-root] structured_approve_rc=$approve_rc"
[ "$approve_rc" -ne 0 ] && rc=$approve_rc
echo "[owner-root] rc=$rc"
sync
