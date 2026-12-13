#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 等 9905 起来后跑审批自检；本服务以 root 运行。
# 顺序：建两个任务（T1 留给 system 越权/放行，T2 用于 digest 不匹配）→
#       等 system 写申请单 → 批准两张凭证 → root 自批回路回归。
sleep 20
/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log \
    > /data/local/tmp/shuyuan_root_task_stdout.log 2>&1
echo "create_root_task_rc=$?" >> /data/local/tmp/shuyuan_cross_owner.log

# system 约 32 秒写申请单；最多等到 90 秒。
i=0
while [ $i -lt 60 ]; do
    if [ -f /data/shuyuan_approval_ids.txt ]; then
        break
    fi
    sleep 1
    i=$((i + 1))
done
/system/bin/shuyuan_status --approve-cross-owner --log /data/shuyuan_v2_approver.log \
    > /data/local/tmp/shuyuan_v2_approver_stdout.log 2>&1
echo "approve_cross_owner_rc=$?" >> /data/local/tmp/shuyuan_cross_owner.log

/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log \
    > /data/local/tmp/shuyuan_approver_stdout.log 2>&1
echo "approver_rc=$?" >> /data/local/tmp/shuyuan_approver.log
sync
