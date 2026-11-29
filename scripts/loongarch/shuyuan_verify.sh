#!/system/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch QEMU 冒烟的一次性验证脚本。
# 由 shuyuan_verify.cfg 以 `/system/bin/sh /system/bin/shuyuan_verify.sh` 拉起；
# 不把整条命令塞进 init cfg，避免触发 init 的参数长度上限。

sleep 25

/system/bin/shuyuan_status > /data/shuyuan_status.log 2>&1
echo "status_rc=$?" >> /data/shuyuan_status.log

/system/bin/shuyuan_demo_client > /data/shuyuan_demo.log 2>&1
echo "demo_rc=$?" >> /data/shuyuan_demo.log
