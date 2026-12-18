# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 构建 Windows 安装 U 盘制作工具 shuyuan-usb-maker.exe（.NET Framework 4.x WinForms，无需额外 SDK）。
param(
    [string]$OutDir = ""
)
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $RepoRoot "release\installer\windows"
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$CscCandidates = @(
    (Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
    (Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe")
)
$Csc = $null
foreach ($c in $CscCandidates) {
    if (Test-Path -LiteralPath $c) { $Csc = $c; break }
}
if (-not $Csc) { throw "未找到 .NET Framework 4.x csc.exe（需要 Windows 自带的 4.x 运行时）" }

$Source = Join-Path $PSScriptRoot "ShuyuanUsbMaker.cs"
$Manifest = Join-Path $PSScriptRoot "app.manifest"
$Icon = Join-Path $PSScriptRoot "shuyuan-usb-maker.ico"
if (-not (Test-Path -LiteralPath $Icon)) {
    throw "缺少应用图标文件: $Icon（可用 make-icon.py 从 assets/brand/logo 生成）"
}
$OutExe = Join-Path $OutDir "shuyuan-usb-maker.exe"

$argsList = @(
    "/nologo",
    "/codepage:65001",
    "/target:winexe",
    "/platform:anycpu",
    "/optimize+",
    "/win32manifest:$Manifest",
    "/win32icon:$Icon",
    "/reference:System.dll",
    "/reference:System.Windows.Forms.dll",
    "/reference:System.Drawing.dll",
    "/reference:System.Management.dll",
    "/reference:System.Security.dll",
    "/out:$OutExe",
    $Source
)

Write-Host "[build] $Csc"
& $Csc @argsList
if ($LASTEXITCODE -ne 0) { throw "csc.exe 编译失败 (exit $LASTEXITCODE)" }

$Hash = (Get-FileHash -LiteralPath $OutExe -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath ($OutExe + ".sha256") -Value $Hash -Encoding ASCII

$Helper = Join-Path $PSScriptRoot "run-unblocked.cmd"
if (-not (Test-Path -LiteralPath $Helper)) { throw "缺少 SmartScreen 解除锁定启动脚本: $Helper" }
Copy-Item -LiteralPath $Helper -Destination (Join-Path $OutDir "run-unblocked.cmd") -Force

$Size = (Get-Item -LiteralPath $OutExe).Length
Write-Host "[ok] $OutExe ($Size bytes)"
Write-Host "[sha256] $Hash"
Write-Host "[helper] $(Join-Path $OutDir 'run-unblocked.cmd')"