# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# LoongArch64 QEMU 五层 SA 冒烟测试的 Windows 入口。
# 用法：
#   pwsh -File scripts/qemu-smoke-test-loongarch.ps1
param(
    [int]$TimeoutSec = 150
)

$distro = 'Ubuntu-22.04'
$script = '/mnt/f/ShuyuanAgent OS/scripts/qemu-smoke-test-loongarch.sh'

$bash = "BOOT_TIMEOUT=$TimeoutSec bash '$script'"
wsl.exe -d $distro -u root -- bash -lc $bash
exit $LASTEXITCODE
