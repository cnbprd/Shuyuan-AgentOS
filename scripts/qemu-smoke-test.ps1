# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# QEMU 五层 SA 冒烟测试的 Windows 入口。
# 用法：
#   pwsh -File scripts/qemu-smoke-test.ps1
#   pwsh -File scripts/qemu-smoke-test.ps1 -Demo
param(
    [switch]$Demo,
    [int]$TimeoutSec = 120
)

$distro = 'Ubuntu-22.04'
$script = '/mnt/f/ShuyuanAgent OS/scripts/qemu-smoke-test.sh'
$mode = if ($Demo) { '--demo' } else { 'boot' }

$bash = "BOOT_TIMEOUT=$TimeoutSec bash '$script' $mode"
wsl.exe -d $distro -u root -- bash -lc $bash
exit $LASTEXITCODE
