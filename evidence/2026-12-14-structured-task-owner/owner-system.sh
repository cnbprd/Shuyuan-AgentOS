#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# Test-only: system tries to dispatch/finish/authorize a root-owned task; all must fail.
exec >> /data/shuyuan_owner_system.log 2>&1
echo "[owner-system] start uid=$(id -u)"
sleep 12
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log
echo "[owner-system] rc=$?"
sync
