#!/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 等 9905 起来后跑审批自检；本服务以 root 运行。
# 顺序：建两个任务（T1 留给 system 越权/放行，T2 用于 digest 不匹配）→
#       等 system 写申请单 → 批准两张凭证 → root 自批回路回归。
#
# D1070 / CR-043：本脚本以 root 往 /data/local/tmp（属主 2000 可写）重定向 stdout。
# - set -C（noclobber）：`>` 只做 O_EXCL 新建，别人预置的符号链接/同名文件直接失败，
#   不会被 root 截断或跟随；每个 `>` 目标先 rm -f 再重定向，避免二次启动时文件已存在。
#   代价：对方抢在 rm -f 之后放回同名链接只会让这次重定向失败（该步自检不跑、不写
#   放行标记，后续步骤超时失败），属于同 uid 可做的 DoS，不会把 root 写入引走。
# - 不再用 `echo ... >> 日志` 追加 rc 行：纯 sh 的 `>>` 无法防符号链接。create_root_task_rc /
#   approve_cross_owner_rc 改由 shuyuan_status 写进自己的 --log（O_NOFOLLOW 句柄），
#   approver_rc 由 --approval-probe 写进 --log。
# D1071 / CR-044：审批门的「期望清单」以前在 --approve-cross-owner 里重读
#   /data/local/tmp/shuyuan_root_task.txt（属主 2000 可写）——换表就换了整张期望清单，
#   2000 换表 + system(1000) 按换后的表申请，root 就替非预期申请（如 finish:T3）盖章。
#   现在 --create-root-task 把 4 个任务 id 打到 stdout 一行 "shuyuan_root_tasks=T1,T2,T3,T4"，
#   本脚本用 $(...) 收进 root 自己的 shell 变量（不落磁盘，对方改不了），再经
#   --expect-tasks "$root_tasks" 传回 --approve-cross-owner；审批时不读那份 2000 可写文件。
#   root_task_stdout.log 仍写一份只为诊断（set -C + rm -f，写失败不影响变量）。
set -C
sleep 20
rm -f /data/local/tmp/shuyuan_root_task_stdout.log
root_tasks=$(/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log 2>&1)
printf '%s\n' "$root_tasks" > /data/local/tmp/shuyuan_root_task_stdout.log 2>/dev/null || true

# system 约 32 秒写申请单；最多等到 90 秒。
i=0
while [ $i -lt 60 ]; do
    if [ -f /data/shuyuan_approval_ids.txt ]; then
        break
    fi
    sleep 1
    i=$((i + 1))
done
rm -f /data/local/tmp/shuyuan_v2_approver_stdout.log
/system/bin/shuyuan_status --approve-cross-owner --expect-tasks "$root_tasks" \
    --log /data/shuyuan_v2_approver.log \
    > /data/local/tmp/shuyuan_v2_approver_stdout.log 2>&1

rm -f /data/local/tmp/shuyuan_approver_stdout.log
/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log \
    > /data/local/tmp/shuyuan_approver_stdout.log 2>&1
sync
