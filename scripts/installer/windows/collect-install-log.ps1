# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 从安装 U 盘收集营室（安装器）失败报告包到仓库 install-logs/，可选直接提交推送。
# 报告包由安装器在 SY_INSTALL_FAIL 时写入 U 盘 ESP 的 /SY-LOGS/<report-id>/。
# 用法（管理员 PowerShell）：
#   powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1 -Upload
#   ... -FromPath "E:\SY-LOGS"        # U 盘 ESP 已分配盘符时直接给路径
#   ... -DiskNumber 3 -Note "3A6000 首装 nvme 写盘失败"
[CmdletBinding()]
param(
    [string]$RepoRoot = "",
    [string]$Destination = "",
    [string]$FromPath = "",
    [string]$ImagePath = "",
    [int]$DiskNumber = -1,
    [string]$Note = "",
    [switch]$Upload
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
}
if ([string]::IsNullOrWhiteSpace($Destination)) {
    $Destination = Join-Path $RepoRoot "install-logs"
}
New-Item -ItemType Directory -Force -Path $Destination | Out-Null

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host "[log] repo     : $RepoRoot"
Write-Host "[log] dest     : $Destination"
Write-Host "[log] admin    : $IsAdmin"

function Get-UsbDiskList {
    if (Get-Command Get-Disk -ErrorAction SilentlyContinue) {
        return @(Get-Disk | Where-Object { $_.BusType -eq 'USB' } |
            ForEach-Object {
                [pscustomobject]@{
                    Number       = [int]$_.Number
                    FriendlyName = [string]$_.FriendlyName
                    SerialNumber = [string]$_.SerialNumber
                    Size         = [uint64]$_.Size
                }
            })
    }
    return @(Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceType -eq 'USB' } |
        ForEach-Object {
            [pscustomobject]@{
                Number       = [int]$_.Index
                FriendlyName = [string]$_.Model
                SerialNumber = [string]$_.SerialNumber
                Size         = [uint64]$_.Size
            }
        })
}

function Get-PartitionList {
    param([int]$Number)
    if (Get-Command Get-Partition -ErrorAction SilentlyContinue) {
        return @(Get-Partition -DiskNumber $Number -ErrorAction SilentlyContinue)
    }
    return @()
}

function Get-PartitionDriveLetter {
    param($Partition)
    try {
        $vol = Get-Volume -Partition $Partition -ErrorAction Stop
        if ($vol -and $vol.DriveLetter) { return [string]$vol.DriveLetter }
    } catch { }
    return ""
}

function Test-ReportRoot {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
    if (-not (Test-Path -LiteralPath (Join-Path $Root "SY-LOGS"))) { return $false }
    return $true
}

$sources = @()
$tempLetters = @()

if (-not [string]::IsNullOrWhiteSpace($FromPath)) {
    $resolved = (Resolve-Path -LiteralPath $FromPath).Path
    if ((Split-Path $resolved -Leaf) -ieq "SY-LOGS") {
        $resolved = Split-Path $resolved -Parent
    }
    $sources += [pscustomobject]@{ Root = $resolved; Disk = $null; Letter = "" }
}
elseif (-not [string]::IsNullOrWhiteSpace($ImagePath)) {
    Write-Host "[log] image mode: use WSL/mtools to extract, e.g." -ForegroundColor Yellow
    Write-Host "      mcopy -i '<image>@@<p1-offset>' '::/SY-LOGS/*' /tmp/logs/" -ForegroundColor Yellow
    throw "ImagePath mode is not supported on Windows; run scripts/installer/collect-install-log.sh in WSL instead."
}
else {
    $disks = Get-UsbDiskList
    if ($DiskNumber -ge 0) { $disks = @($disks | Where-Object { $_.Number -eq $DiskNumber }) }
    if ($disks.Count -eq 0) {
        throw "未发现 USB 磁盘。请插好出错的安装 U 盘，或用 -FromPath 指定已挂载的 SY-LOGS 目录。"
    }
    foreach ($disk in $disks) {
        Write-Host ("[log] usb disk {0}: {1}" -f $disk.Number, $disk.FriendlyName)
        $parts = Get-PartitionList -Number $disk.Number
        foreach ($p in $parts) {
            $letter = Get-PartitionDriveLetter -Partition $p
            if (-not $letter -and $IsAdmin) {
                try {
                    Add-PartitionAccessPath -DiskNumber $p.DiskNumber -PartitionNumber $p.PartitionNumber -AssignDriveLetter -ErrorAction Stop
                    Start-Sleep -Milliseconds 300
                    $letter = Get-PartitionDriveLetter -Partition $p
                    if ($letter) { $tempLetters += ("{0}:" -f $letter) }
                } catch {
                    Write-Host ("[log] partition {0}: cannot assign drive letter ({1})" -f $p.PartitionNumber, $_.Exception.Message) -ForegroundColor Yellow
                }
            }
            if (-not $letter) { continue }
            $root = ("{0}:\" -f $letter)
            if (Test-ReportRoot -Root $root) {
                $sources += [pscustomobject]@{ Root = $root; Disk = $disk; Letter = $letter }
            }
        }
    }
}

if ($sources.Count -eq 0) {
    throw "U 盘上没有找到 SY-LOGS 报告目录。确认这是本次安装失败的那支 U 盘，且安装器打印过 SY_LOG_SAVED。"
}

$collected = 0
$collectedNames = @()
foreach ($src in $sources) {
    $srcRoot = Join-Path $src.Root "SY-LOGS"
    if (-not (Test-Path -LiteralPath $srcRoot)) {
        Write-Host "[warn] no SY-LOGS under $($src.Root), skipped" -ForegroundColor Yellow
        continue
    }
    Write-Host "[log] source: $srcRoot"
    foreach ($dir in Get-ChildItem -LiteralPath $srcRoot -Directory) {
        $id = $dir.Name
        $dest = Join-Path $Destination $id
        $n = 1
        while (Test-Path -LiteralPath $dest) {
            $n++
            $dest = Join-Path $Destination ("{0}-{1}" -f $id, $n)
        }
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Copy-Item -Path (Join-Path $dir.FullName "*") -Destination $dest -Recurse -Force

        $missing = @()
        foreach ($f in @("meta.txt", "install.log", "dmesg.txt", "probe.txt")) {
            $p = Join-Path $dest $f
            if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -eq 0) { $missing += $f }
        }
        if ($missing.Count -gt 0) {
            Write-Host ("[warn] report {0} missing/empty: {1}" -f $id, ($missing -join ", ")) -ForegroundColor Yellow
        }

        $info = [ordered]@{
            report_id    = (Split-Path $dest -Leaf)
            collected_at = (Get-Date).ToString("o")
            host         = $env:COMPUTERNAME
            collector    = "collect-install-log.ps1"
            disk_model   = if ($src.Disk) { $src.Disk.FriendlyName } else { "" }
            disk_serial  = if ($src.Disk) { $src.Disk.SerialNumber } else { "" }
            source       = $srcRoot
            note         = $Note
        }
        ($info | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $dest "collected.json") -Encoding UTF8
        Write-Host ("[ok] collected: install-logs\{0}" -f (Split-Path $dest -Leaf)) -ForegroundColor Green
        $collectedNames += (Split-Path $dest -Leaf)
        $collected++
    }
}

foreach ($path in $tempLetters) {
    try {
        $letter = $path.Substring(0, 1)
        $part = Get-Partition | Where-Object { $_.DriveLetter -eq $letter }
        if ($part) {
            Remove-PartitionAccessPath -DiskNumber $part.DiskNumber -PartitionNumber $part.PartitionNumber -AccessPath $path -ErrorAction Stop
        }
    } catch {
        Write-Host ("[warn] 未能移除临时盘符 {0}: {1}" -f $path, $_.Exception.Message) -ForegroundColor Yellow
    }
}

if ($collected -eq 0) { throw "没有收集到任何报告包。" }
Write-Host ("[done] {0} 份报告已放入 {1}" -f $collected, $Destination) -ForegroundColor Green

if ($Upload) {
    $wsl = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wsl) {
        throw "未找到 wsl.exe，无法调用仓库脚本。请在 WSL/Linux 执行: bash scripts/installer/upload-install-log.sh install-logs/<report-id>"
    }
    $wslRepo = "/mnt/" + $RepoRoot.Substring(0, 1).ToLower() + ($RepoRoot.Substring(2) -replace "\\", "/")
    foreach ($name in $collectedNames) {
        $rel = "install-logs/" + $name
        Write-Host "[log] upload: $rel"
        & wsl.exe bash "$wslRepo/scripts/installer/upload-install-log.sh" $rel
        if ($LASTEXITCODE -ne 0) { throw "上传失败（$rel, exit $LASTEXITCODE）" }
    }
}
else {
    Write-Host ""
    Write-Host "下一步：核对 install-logs\<report-id>\ 内容后提交上传：" -ForegroundColor Cyan
    Write-Host ("  powershell -ExecutionPolicy Bypass -File `"{0}`" -Upload" -f $PSCommandPath) -ForegroundColor Cyan
}