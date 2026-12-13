#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# Test-only: root creates T1/T3/T4 for the structured-owner negative probe.
exec >> /data/shuyuan_owner_root.log 2>&1
echo "[owner-root] start uid=$(id -u)"
/system/bin/shuyuan_status --create-root-task
echo "[owner-root] rc=$?"
sync
