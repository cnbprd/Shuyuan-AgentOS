#!/system/bin/sh
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch QEMU 冒烟的一次性验证脚本。
# 由 shuyuan_verify.cfg 以 `/system/bin/sh /system/bin/shuyuan_verify.sh` 拉起；
# 不把整条命令塞进 init cfg，避免触发 init 的参数长度上限。

sleep 25

# SELinux 侧证据：无策略的镜像上这些路径不存在，标记为 none，不参与严格判定
if [ -f /sys/fs/selinux/enforce ]; then
    echo "enforce=$(cat /sys/fs/selinux/enforce)" > /data/shuyuan_selinux.log
else
    echo "enforce=none" > /data/shuyuan_selinux.log
fi
ls -l /system/etc/selinux/targeted/policy/ >> /data/shuyuan_selinux.log 2>&1
echo "config=$(cat /system/etc/selinux/config 2>/dev/null)" >> /data/shuyuan_selinux.log
for s in lingtai_service jianguan_service heming_service lingzhong_service jingzhi_service; do
    p=$(pidof "$s" 2>/dev/null)
    if [ -n "$p" ]; then
        echo "$s pid=$p ctx=$(cat /proc/$p/attr/current 2>/dev/null)" >> /data/shuyuan_selinux.log
    else
        echo "$s pid=none" >> /data/shuyuan_selinux.log
    fi
done

/system/bin/shuyuan_status > /data/shuyuan_status.log 2>&1
echo "status_rc=$?" >> /data/shuyuan_status.log

/system/bin/shuyuan_demo_client > /data/shuyuan_demo.log 2>&1
echo "demo_rc=$?" >> /data/shuyuan_demo.log

# QEMU 由宿主 timeout 强杀，ext4 延迟分配可能让日志只有 inode、没有数据；
# 这里强制落盘，否则 debugfs 读回的是 0 字节空文件（会被误判成链路失败）。
sync
