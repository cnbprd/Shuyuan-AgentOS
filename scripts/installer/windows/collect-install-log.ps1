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

function Test-ReparsePoint {
    param([System.IO.FileSystemInfo]$Item)
    return (($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

# 拒绝硬链接（与 Linux upload-install-log.sh 的 find -links +1 口径一致）：
# NTFS 允许普通用户为同一文件建立多个目录项，来自本地卷/解包目录的硬链接会把
# 宿主机其他文件的内容当成日志复制进 install-logs 并上传。用 Win32
# GetFileInformationByHandle 读取 NumberOfLinks；查询失败一律抛错（fail-closed）。
if (-not ("SyFileLinkCount" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class SyFileLinkCount
{
    [StructLayout(LayoutKind.Sequential)]
    private struct BY_HANDLE_FILE_INFORMATION
    {
        public uint FileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFileW(
        string lpFileName, uint dwDesiredAccess, uint dwShareMode,
        IntPtr lpSecurityAttributes, uint dwCreationDisposition,
        uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(
        SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION info);

    public static uint GetLinkCount(string path)
    {
        using (SafeFileHandle h = CreateFileW(path, 0x80, 7, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero))
        {
            if (h == null || h.IsInvalid)
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            BY_HANDLE_FILE_INFORMATION info;
            if (!GetFileInformationByHandle(h, out info))
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            return info.NumberOfLinks;
        }
    }
}
"@
}

# 句柄绑定复制（CR-039）：打开源文件后校验「不是重解析点/目录、链接数 1、
# 句柄解析出的最终路径仍等于计划里的路径」，再从同一句柄写到新建的目标文件（CreateNew）。
# 旧实现 [System.IO.File]::Copy 按路径重新打开：计划后把父目录换成 junction 就会被解引用。
if (-not ("SySafeCopy" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class SySafeCopy
{
    [StructLayout(LayoutKind.Sequential)]
    private struct BY_HANDLE_FILE_INFORMATION
    {
        public uint FileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFileW(
        string lpFileName, uint dwDesiredAccess, uint dwShareMode,
        IntPtr lpSecurityAttributes, uint dwCreationDisposition,
        uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(
        SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION info);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern uint GetFinalPathNameByHandleW(
        SafeFileHandle hFile, System.Text.StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern uint GetLongPathNameW(
        string lpszShortPath, System.Text.StringBuilder lpszLongPath, uint cchBuffer);

    private static string StripPrefix(string p)
    {
        if (p.StartsWith("\\\\?\\UNC\\", StringComparison.OrdinalIgnoreCase))
        {
            return "\\\\" + p.Substring(8);
        }
        if (p.StartsWith("\\\\?\\", StringComparison.OrdinalIgnoreCase))
        {
            return p.Substring(4);
        }
        return p;
    }

    private static string LongFullPath(string p)
    {
        string full = Path.GetFullPath(p);
        StringBuilder sb = new StringBuilder(full.Length + 260);
        uint n = GetLongPathNameW(full, sb, (uint)sb.Capacity);
        if (n > 0 && n < sb.Capacity)
        {
            return StripPrefix(sb.ToString());
        }
        return StripPrefix(full);
    }

    public static long CopyRegularFile(string srcPath, string dstPath, string expectedPath, long maxBytes)
    {
        const uint GENERIC_READ = 0x80000000;
        const uint FILE_SHARE_READ = 0x00000001;
        const uint OPEN_EXISTING = 3;
        const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
        const uint FILE_FLAG_SEQUENTIAL_SCAN = 0x08000000;
        const uint ATTR_REPARSE = 0x0400;
        const uint ATTR_DIRECTORY = 0x0010;
        if (maxBytes < 0)
        {
            throw new InvalidOperationException("size limit exceeded");
        }
        using (SafeFileHandle h = CreateFileW(srcPath, GENERIC_READ, FILE_SHARE_READ, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero))
        {
            if (h == null || h.IsInvalid)
            {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "cannot open source: " + srcPath);
            }
            BY_HANDLE_FILE_INFORMATION info;
            if (!GetFileInformationByHandle(h, out info))
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            if ((info.FileAttributes & ATTR_REPARSE) != 0)
            {
                throw new InvalidOperationException("source is a reparse point: " + srcPath);
            }
            if ((info.FileAttributes & ATTR_DIRECTORY) != 0)
            {
                throw new InvalidOperationException("source is a directory: " + srcPath);
            }
            if (info.NumberOfLinks != 1)
            {
                throw new InvalidOperationException("source has multiple links (" + info.NumberOfLinks + "): " + srcPath);
            }
            StringBuilder fp = new StringBuilder(1024);
            uint fn = GetFinalPathNameByHandleW(h, fp, (uint)fp.Capacity, 0);
            if (fn == 0)
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            if (fn >= fp.Capacity)
            {
                fp = new StringBuilder((int)fn + 2);
                fn = GetFinalPathNameByHandleW(h, fp, (uint)fp.Capacity, 0);
                if (fn == 0 || fn >= fp.Capacity)
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "cannot resolve final path");
                }
            }
            string want = LongFullPath(expectedPath);
            string got = StripPrefix(fp.ToString());
            if (!string.Equals(got, want, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("source path resolved elsewhere: " + got);
            }
            long size = ((long)info.FileSizeHigh << 32) | (long)info.FileSizeLow;
            if (size < 0 || size > maxBytes)
            {
                throw new InvalidOperationException("source size out of bounds: " + size);
            }
            using (FileStream rd = new FileStream(h, FileAccess.Read, 65536, false))
            using (FileStream wr = new FileStream(dstPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, FileOptions.SequentialScan))
            {
                byte[] buf = new byte[65536];
                long total = 0;
                int n;
                while ((n = rd.Read(buf, 0, buf.Length)) > 0)
                {
                    total += n;
                    if (total > maxBytes)
                    {
                        throw new InvalidOperationException("source grew beyond size limit");
                    }
                    wr.Write(buf, 0, n);
                }
                wr.Flush(true);
                return total;
            }
        }
    }
}
"@
}

function Get-HardLinkCount {
    param([string]$Path)
    return [uint32][SyFileLinkCount]::GetLinkCount($Path)
}

# SY-LOGS 本身必须是真实目录：旧实现只 Test-Path，NTFS junction/符号链接
# 指向宿主目录时会被当成 U 盘报告根，把本地文件复制进 install-logs 并上传。
function Test-SafeDirectory {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $false }
    if (-not $item.PSIsContainer) { return $false }
    return (-not (Test-ReparsePoint -Item $item))
}

# 检查整条路径的每一级（含父目录与最终叶子）是否经过 junction/符号链接。
# 旧实现只检查最终 SY-LOGS 目录本身：`-FromPath linkroot`（linkroot 是指向
# realroot 的 junction，realroot\SY-LOGS 是真实目录）会被放行，从而把链接
# 目标里的报告收进 install-logs；带尾斜杠时 `Get-Item` 也可能直接跟随链接。
function Test-ReparsePointInPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $full = $null
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { return $true }
    $root = [System.IO.Path]::GetPathRoot($full)
    if ([string]::IsNullOrEmpty($root)) { return $true }
    $rest = $full.Substring($root.Length)
    $cur = $root
    foreach ($comp in ($rest -split '[\\/]')) {
        if ([string]::IsNullOrEmpty($comp)) { continue }
        $cur = Join-Path $cur $comp
        $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) { return $false }
        if (Test-ReparsePoint -Item $item) { return $true }
    }
    return $false
}

function Test-ReportRoot {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
    $logsDir = Join-Path $Root "SY-LOGS"
    if (-not (Test-Path -LiteralPath $logsDir)) { return $false }
    return (Test-SafeDirectory -Path $logsDir)
}

# 与 upload-install-log.sh / log-receiver.py 同一口径：只接受普通文件与目录，
# 拒绝 junction/符号链接、超 20 MiB 或超过 200 个成员的不可信报告目录。
# 冲突时生成仍符合 ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ 且 ≤128 字符的名字；
# 旧写法直接 "$id-$n" 在 id 长 127/128 时变 129/130 字符，后续上传必被拒收。
function Get-BoundedReportLeaf {
    param([string]$Base, [int]$Attempt)
    $suffix = "-{0}" -f $Attempt
    $maxBase = 128 - $suffix.Length
    if ($Base.Length -gt $maxBase) { $Base = $Base.Substring(0, $maxBase) }
    return ($Base + $suffix)
}

function Get-ReportPlan {
    param([string]$Root)
    $files = New-Object System.Collections.ArrayList
    $dirs = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack
    $stack.Push((New-Object System.IO.DirectoryInfo -ArgumentList $Root))
    $totalBytes = [int64]0
    $members = 0
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        foreach ($entry in $dir.GetFileSystemInfos()) {
            $members++
            # log-receiver.py 上限 200 个 tar 成员：含顶层报告目录与 collected.json，故子项最多 198。
            if ($members -gt 198) { throw "too many entries (> 198, receiver limit 200 includes top dir + collected.json)" }
            if (Test-ReparsePoint -Item $entry) {
                throw "contains reparse point/junction/symlink: $($entry.Name)"
            }
            if ($entry -is [System.IO.DirectoryInfo]) {
                [void]$dirs.Add($entry)
                $stack.Push($entry)
            } elseif ($entry -is [System.IO.FileInfo]) {
                $linkCount = Get-HardLinkCount -Path $entry.FullName
                if ($linkCount -gt 1) {
                    throw "contains hardlink (link count $linkCount): $($entry.Name)"
                }
                $totalBytes += $entry.Length
                if ($totalBytes -gt (20 * 1024 * 1024)) { throw "size exceeds 20 MiB limit" }
                [void]$files.Add($entry)
            } else {
                throw "contains special file: $($entry.Name)"
            }
        }
    }
    return [pscustomobject]@{ Dirs = $dirs; Files = $files; TotalBytes = $totalBytes }
}

# 统计报告目录内所有普通文件的字节总和，与 upload-install-log.sh / Linux
# collect-install-log.sh 的 20 MiB（20971520 字节）口径一致。旧版用 `du -sk`
# 按块占用判定，受文件系统影响：198 个 101 KiB 文件（总字节 19.53 MiB）在
# ext4 上按 4 KiB 尾块取整成 20592 KiB 被误拒，而 20 MiB 边界源报告在 NTFS
# 上又因小文件常驻 MFT 不计块、被 `du` 低估而漏拒；Windows 收集器旧版则只
# 检查补写 collected.json 之前的字节数，补写后超限仍落盘、上传时才被拒。
function Get-ReportBytes {
    param([string]$Root)
    $totalBytes = [int64]0
    $stack = New-Object System.Collections.Stack
    $stack.Push((New-Object System.IO.DirectoryInfo -ArgumentList $Root))
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        foreach ($entry in $dir.GetFileSystemInfos()) {
            if (Test-ReparsePoint -Item $entry) {
                throw "contains reparse point/junction/symlink: $($entry.Name)"
            }
            if ($entry -is [System.IO.DirectoryInfo]) {
                $stack.Push($entry)
            } elseif ($entry -is [System.IO.FileInfo]) {
                $linkCount = Get-HardLinkCount -Path $entry.FullName
                if ($linkCount -gt 1) {
                    throw "contains hardlink (link count $linkCount): $($entry.Name)"
                }
                $totalBytes += $entry.Length
            } else {
                throw "contains special file: $($entry.Name)"
            }
        }
    }
    return $totalBytes
}

function Test-ReportComplete {
    param([string]$Root)
    $children = @(Get-ChildItem -LiteralPath $Root -File -Force -ErrorAction SilentlyContinue)
    $missing = @()
    foreach ($f in @("meta.txt", "install.log", "dmesg.txt", "probe.txt")) {
        $ok = $false
        foreach ($child in $children) {
            if ($child.Name -ceq $f -and -not (Test-ReparsePoint -Item $child) -and $child.Length -gt 0) {
                $ok = $true
                break
            }
        }
        if (-not $ok) { $missing += $f }
    }
    return $missing
}

$sources = @()
$tempAccess = @()

$collected = 0
$collectedNames = @()
try {
    if (-not [string]::IsNullOrWhiteSpace($FromPath)) {
        if (Test-ReparsePointInPath -Path $FromPath) {
            throw "拒绝收集：-FromPath 路径包含 junction/符号链接（reparse point）：$FromPath"
        }
        $resolved = (Resolve-Path -LiteralPath $FromPath).Path
        if ((Split-Path $resolved -Leaf) -ieq "SY-LOGS") {
            $markerPath = $resolved
            $resolved = Split-Path $resolved -Parent
        } else {
            $markerPath = Join-Path $resolved "SY-LOGS"
        }
        if (Test-Path -LiteralPath $markerPath) {
            $markerItem = Get-Item -LiteralPath $markerPath -Force -ErrorAction SilentlyContinue
            if ($markerItem -and (Test-ReparsePoint -Item $markerItem)) {
                throw "拒绝收集：$markerPath 是 junction/符号链接（reparse point），不跟随到宿主目录"
            }
            if ($markerItem -and -not $markerItem.PSIsContainer) {
                throw "拒绝收集：$markerPath 不是目录"
            }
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
                        if ($letter) {
                            $tempAccess += [pscustomobject]@{
                                DiskNumber      = [int]$p.DiskNumber
                                PartitionNumber = [int]$p.PartitionNumber
                                AccessPath      = ("{0}:" -f $letter)
                            }
                        }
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
        throw "未找到可用的 SY-LOGS 报告目录（不存在、不是目录或为 junction/符号链接均拒绝）。确认这是本次安装失败的那支 U 盘，且安装器打印过 SY_LOG_SAVED。"
    }

    foreach ($src in $sources) {
        $srcRoot = Join-Path $src.Root "SY-LOGS"
        if (-not (Test-Path -LiteralPath $srcRoot)) {
            Write-Host "[warn] no SY-LOGS under $($src.Root), skipped" -ForegroundColor Yellow
            continue
        }
        if (-not (Test-SafeDirectory -Path $srcRoot)) {
            throw "拒绝收集：$srcRoot 是 junction/符号链接或不是目录"
        }
        Write-Host "[log] source: $srcRoot"
        foreach ($dir in @(Get-ChildItem -LiteralPath $srcRoot -Directory -Force)) {
            $id = $dir.Name
            if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
                Write-Host ("[warn] report directory name rejected (want [A-Za-z0-9][A-Za-z0-9._-]{{0,127}}): {0}" -f $id) -ForegroundColor Yellow
                continue
            }
            if (Test-ReparsePoint -Item $dir) {
                Write-Host ("[warn] report {0} skipped: directory is a reparse point/junction/symlink" -f $id) -ForegroundColor Yellow
                continue
            }
            $missing = @(Test-ReportComplete -Root $dir.FullName)
            if ($missing.Count -gt 0) {
                Write-Host ("[warn] report {0} skipped, missing/empty: {1}" -f $id, ($missing -join ", ")) -ForegroundColor Yellow
                continue
            }
            try {
                $plan = Get-ReportPlan -Root $dir.FullName
            } catch {
                Write-Host ("[warn] report {0} skipped: {1}" -f $id, $_.Exception.Message) -ForegroundColor Yellow
                continue
            }

            $dest = Join-Path $Destination $id
            $n = 1
            while (Test-Path -LiteralPath $dest) {
                $n++
                $dest = Join-Path $Destination (Get-BoundedReportLeaf -Base $id -Attempt $n)
            }
            $leaf = Split-Path $dest -Leaf
            $staging = Join-Path $Destination (".staging-" + [Guid]::NewGuid().ToString("N"))
            try {
                [void][System.IO.Directory]::CreateDirectory($staging)
                $rootFull = $dir.FullName.TrimEnd('\')
                foreach ($d in $plan.Dirs) {
                    $rel = $d.FullName.Substring($rootFull.Length).TrimStart('\')
                    [void][System.IO.Directory]::CreateDirectory((Join-Path $staging $rel))
                }
                $copiedBytes = [int64]0
                $maxReportBytes = [int64](20 * 1024 * 1024)
                foreach ($f in $plan.Files) {
                    $rel = $f.FullName.Substring($rootFull.Length).TrimStart('\')
                    $outFile = Join-Path $staging $rel
                    $outDir = Split-Path $outFile -Parent
                    [void][System.IO.Directory]::CreateDirectory($outDir)
                    # CR-039：句柄绑定复制。打开源文件后在同一句柄上复核「非重解析点/非目录、
                    # 链接数 1、最终路径 == 计划路径」，再从该句柄写出到 CreateNew 的新文件；
                    # 计划后把目录换成 junction/符号链接会被拒（不再 [System.IO.File]::Copy 按路径解引用）。
                    $remain = $maxReportBytes - $copiedBytes
                    if ($remain -lt 0) { throw "size exceeds 20 MiB limit" }
                    $copiedBytes += [int64][SySafeCopy]::CopyRegularFile($f.FullName, $outFile, $f.FullName, $remain)
                }
                $stageMissing = @(Test-ReportComplete -Root $staging)
                if ($stageMissing.Count -gt 0) {
                    throw ("missing/empty after copy: {0}" -f ($stageMissing -join ", "))
                }

                $info = [ordered]@{
                    report_id    = $leaf
                    collected_at = (Get-Date).ToString("o")
                    host         = $env:COMPUTERNAME
                    collector    = "collect-install-log.ps1"
                    disk_model   = if ($src.Disk) { $src.Disk.FriendlyName } else { "" }
                    disk_serial  = if ($src.Disk) { $src.Disk.SerialNumber } else { "" }
                    source       = $srcRoot
                    note         = $Note
                }
                ($info | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $staging "collected.json") -Encoding UTF8
                $finalBytes = Get-ReportBytes -Root $staging
                if ($finalBytes -gt (20 * 1024 * 1024)) {
                    throw ("size exceeds 20 MiB limit after collected.json ({0} bytes)" -f $finalBytes)
                }
                [System.IO.Directory]::Move($staging, $dest)
            } catch {
                if (Test-Path -LiteralPath $staging) {
                    Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
                }
                Write-Host ("[warn] report {0} skipped during copy: {1}" -f $id, $_.Exception.Message) -ForegroundColor Yellow
                continue
            }
            Write-Host ("[ok] collected: install-logs\{0}" -f $leaf) -ForegroundColor Green
            $collectedNames += $leaf
            $collected++
        }
    }

    if ($collected -eq 0) { throw "没有收集到任何有效报告包（四件套缺失、名称非法、链接或超限均已跳过）。" }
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
}
finally {
    foreach ($item in $tempAccess) {
        try {
            Remove-PartitionAccessPath -DiskNumber $item.DiskNumber -PartitionNumber $item.PartitionNumber -AccessPath $item.AccessPath -ErrorAction Stop
        } catch {
            Write-Host ("[warn] 未能移除临时盘符 {0}: {1}" -f $item.AccessPath, $_.Exception.Message) -ForegroundColor Yellow
        }
    }
}