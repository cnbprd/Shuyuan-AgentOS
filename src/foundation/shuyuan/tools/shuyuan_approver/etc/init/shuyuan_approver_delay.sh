#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 等 9905 起来后跑审批自检；本服务以 root 运行。
# 先建一个留给 system 越权的任务（CR-005 跨属主探针），再做 root 自批回路。
# 只验证审批 IPC 与一次性凭证，不改变任何业务执行路径。
sleep 20
/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log \
    > /data/local/tmp/shuyuan_root_task_stdout.log 2>&1
echo "create_root_task_rc=$?" >> /data/local/tmp/shuyuan_cross_owner.log
/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log \
    > /data/local/tmp/shuyuan_approver_stdout.log 2>&1
echo "approver_rc=$?" >> /data/local/tmp/shuyuan_approver.log
sync
