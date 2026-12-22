# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
# 构建 Windows 安装 U 盘制作工具 shuyuan-usb-maker.exe（.NET Framework 4.x WinForms，无需额外 SDK）。
# 加固：只接受 -OutDir/-Help；拒绝源文件与输出路径的符号链接/junction 及目录型目标；
#       全部产物先在同目录 staging 生成并校验，再逐个原子替换；编译/预检失败不覆盖旧产物。
param(
    [string]$OutDir = "",
    [switch]$Help
)
$ErrorActionPreference = "Stop"
$script:Stage = $null
$script:CreatedOutDir = $false
$script:CreatedOutDirPath = ""

function Show-Usage {
    Write-Host "usage: build-exe.ps1 [-OutDir <dir>] [-Help]"
    Write-Host "  -OutDir <dir>  output directory (default: release\installer\windows)"
    Write-Host "  -Help          show this help and exit"
}

function Test-ReparsePoint {
    param([System.IO.FileSystemInfo]$Item)
    return (($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

# 检查整条路径的每一级是否经过 junction/符号链接；尚未创建的后缀不视为链接。
function Test-ReparsePointInPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $true }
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

function Assert-DirectoryChain {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "OutDir is empty" }
    $full = $null
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { throw "invalid OutDir path: $Path" }
    $root = [System.IO.Path]::GetPathRoot($full)
    if ([string]::IsNullOrEmpty($root)) { throw "invalid OutDir path: $Path" }
    $rest = $full.Substring($root.Length)
    $cur = $root
    foreach ($comp in ($rest -split '[\\/]')) {
        if ([string]::IsNullOrEmpty($comp)) { continue }
        $cur = Join-Path $cur $comp
        $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) { return }
        if (Test-ReparsePoint -Item $item) { throw "OutDir path contains a symlink/junction: $cur" }
        if (-not $item.PSIsContainer) {
            if ($cur -eq $full) { throw "OutDir exists and is not a directory: $full" }
            throw "OutDir ancestor is not a directory: $cur"
        }
    }
}

function Assert-RegularInputFile {
    param([string]$Path, [string]$Label)
    if (Test-ReparsePointInPath -Path $Path) { throw "$Label path contains a symlink/junction: $Path" }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { throw "missing $Label : $Path" }
    if (Test-ReparsePoint -Item $item) { throw "$Label is a symlink/junction: $Path" }
    if ($item.PSIsContainer) { throw "$Label is a directory: $Path" }
    if ($item.Length -le 0) { throw "$Label is empty: $Path" }
}

function Assert-TargetPath {
    param([string]$Path)
    if (Test-ReparsePointInPath -Path $Path) { throw "output target path contains a symlink/junction: $Path" }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return }
    if (Test-ReparsePoint -Item $item) { throw "output target is a symlink/junction: $Path" }
    if ($item.PSIsContainer) { throw "output target is a directory: $Path" }
}

function Ensure-OutDir {
    param([string]$Path)
    Assert-DirectoryChain -Path $Path
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        New-Item -ItemType Directory -Path $Path -ErrorAction Stop | Out-Null
        $script:CreatedOutDir = $true
        $script:CreatedOutDirPath = $Path
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (Test-ReparsePoint -Item $item) { throw "OutDir is a symlink/junction: $Path" }
    if (-not $item.PSIsContainer) { throw "OutDir is not a directory: $Path" }
}

function Get-Sha256Hex {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            $bytes = $sha.ComputeHash($fs)
        } finally {
            $fs.Dispose()
        }
    } finally {
        $sha.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
}

# 逐个原子发布产物；任一失败则按逆序回滚已发布的目标，避免 exe/sha/helper 半更新。
function Publish-Artifacts {
    param([string[]]$Sources, [string[]]$Destinations)
    if ($Sources.Count -ne $Destinations.Count) { throw "publish source/destination count mismatch" }
    $published = New-Object System.Collections.ArrayList
    try {
        for ($i = 0; $i -lt $Sources.Count; $i++) {
            $src = $Sources[$i]
            $dst = $Destinations[$i]
            Assert-TargetPath -Path $dst
            $existing = Get-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
            if ($null -ne $existing) {
                $backup = $dst + ".sy-backup-" + [Guid]::NewGuid().ToString("N")
                try {
                    [System.IO.File]::Replace($src, $dst, $backup, $true)
                } catch {
                    if (Test-Path -LiteralPath $backup) {
                        Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
                    }
                    throw "failed to atomically replace ${dst}: $($_.Exception.Message)"
                }
                [void]$published.Add([pscustomobject]@{ Dest = $dst; Existed = $true; Backup = $backup; KeepBackup = $false })
            } else {
                try {
                    [System.IO.File]::Move($src, $dst)
                } catch {
                    throw "failed to publish ${dst}: $($_.Exception.Message)"
                }
                [void]$published.Add([pscustomobject]@{ Dest = $dst; Existed = $false; Backup = $null; KeepBackup = $false })
            }
        }
    } catch {
        $primary = $_.Exception.Message
        $rollbackErrors = New-Object System.Collections.ArrayList
        for ($j = $published.Count - 1; $j -ge 0; $j--) {
            $rec = $published[$j]
            try {
                if ($rec.Existed) {
                    if (-not (Test-Path -LiteralPath $rec.Backup)) {
                        throw "backup missing: $($rec.Backup)"
                    }
                    $restoreJunk = $rec.Dest + ".sy-restore-" + [Guid]::NewGuid().ToString("N")
                    try {
                        [System.IO.File]::Replace($rec.Backup, $rec.Dest, $restoreJunk, $true)
                    } finally {
                        if (Test-Path -LiteralPath $restoreJunk) {
                            Remove-Item -LiteralPath $restoreJunk -Force -ErrorAction SilentlyContinue
                        }
                    }
                    $rec.Backup = $null
                } else {
                    if (Test-Path -LiteralPath $rec.Dest) {
                        Remove-Item -LiteralPath $rec.Dest -Force -ErrorAction SilentlyContinue
                    }
                }
            } catch {
                $rec.KeepBackup = $true
                [void]$rollbackErrors.Add("$($rec.Dest): $($_.Exception.Message)")
            }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw "$primary (rollback failed: $($rollbackErrors -join '; '))"
        }
        throw $primary
    } finally {
        foreach ($rec in $published) {
            if (-not $rec.KeepBackup -and $rec.Backup -and (Test-Path -LiteralPath $rec.Backup)) {
                Remove-Item -LiteralPath $rec.Backup -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-Build {
    $RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..\..") -ErrorAction Stop).Path
    $ScriptDir = (Resolve-Path -LiteralPath $PSScriptRoot -ErrorAction Stop).Path

    if ([string]::IsNullOrWhiteSpace($OutDir)) {
        $OutDir = Join-Path $RepoRoot "release\installer\windows"
    } else {
        if ($OutDir -match '[\x00-\x1f]') { throw "OutDir contains control characters" }
        if (-not [System.IO.Path]::IsPathRooted($OutDir)) {
            $OutDir = Join-Path (Get-Location).Path $OutDir
        }
        $fullOut = $null
        try { $fullOut = [System.IO.Path]::GetFullPath($OutDir) } catch { throw "invalid OutDir path: $OutDir" }
        $outRoot = [System.IO.Path]::GetPathRoot($fullOut)
        if ($fullOut.Length -gt $outRoot.Length) { $fullOut = $fullOut.TrimEnd('\', '/') }
        $OutDir = $fullOut
    }

    $Source = Join-Path $ScriptDir "ShuyuanUsbMaker.cs"
    $Manifest = Join-Path $ScriptDir "app.manifest"
    $Icon = Join-Path $ScriptDir "shuyuan-usb-maker.ico"
    $Helper = Join-Path $ScriptDir "run-unblocked.cmd"
    Assert-RegularInputFile -Path $Source -Label "C# source"
    Assert-RegularInputFile -Path $Manifest -Label "application manifest"
    Assert-RegularInputFile -Path $Icon -Label "application icon"
    Assert-RegularInputFile -Path $Helper -Label "SmartScreen helper script"

    $OutExe = Join-Path $OutDir "shuyuan-usb-maker.exe"
    $OutSha = $OutExe + ".sha256"
    $OutHelper = Join-Path $OutDir "run-unblocked.cmd"
    $Inputs = @($Source, $Manifest, $Icon, $Helper)
    $Targets = @($OutExe, $OutSha, $OutHelper)

    Assert-DirectoryChain -Path $OutDir
    foreach ($t in $Targets) {
        $tFull = [System.IO.Path]::GetFullPath($t)
        foreach ($s in $Inputs) {
            $sFull = [System.IO.Path]::GetFullPath($s)
            if ([string]::Equals($tFull, $sFull, [StringComparison]::OrdinalIgnoreCase)) {
                throw "output target collides with an input file: $t"
            }
        }
        Assert-TargetPath -Path $t
    }

    $CscCandidates = @(
        (Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
        (Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe")
    )
    $Csc = $null
    foreach ($c in $CscCandidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { $Csc = $c; break }
    }
    if (-not $Csc) { throw "未找到 .NET Framework 4.x csc.exe（需要 Windows 自带的 4.x 运行时）" }

    Ensure-OutDir -Path $OutDir
    $Stage = Join-Path $OutDir (".sy-build-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
    $script:Stage = $Stage

    $TmpExe = Join-Path $Stage "shuyuan-usb-maker.exe"
    $TmpSha = $TmpExe + ".sha256"
    $TmpHelper = Join-Path $Stage "run-unblocked.cmd"

    Write-Host "[build] $Csc"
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
        "/out:$TmpExe",
        $Source
    )
    & $Csc @argsList
    if ($LASTEXITCODE -ne 0) { throw "csc.exe 编译失败 (exit $LASTEXITCODE)" }
    $built = Get-Item -LiteralPath $TmpExe -Force -ErrorAction SilentlyContinue
    if ($null -eq $built -or $built.PSIsContainer -or (Test-ReparsePoint -Item $built) -or $built.Length -le 0) {
        throw "csc.exe 未生成有效的 EXE: $TmpExe"
    }

    $Hash = Get-Sha256Hex -Path $TmpExe
    if ($Hash -notmatch '^[0-9a-f]{64}$') { throw "EXE SHA-256 校验值无效: $Hash" }
    Set-Content -LiteralPath $TmpSha -Value $Hash -Encoding ASCII -ErrorAction Stop
    $shaItem = Get-Item -LiteralPath $TmpSha -Force -ErrorAction Stop
    if ($shaItem.PSIsContainer -or (Test-ReparsePoint -Item $shaItem) -or $shaItem.Length -le 0) {
        throw "无法生成有效的 SHA-256 文件: $TmpSha"
    }
    [System.IO.File]::Copy($Helper, $TmpHelper, $false)
    $copiedHelper = Get-Item -LiteralPath $TmpHelper -Force -ErrorAction Stop
    if ($copiedHelper.Length -ne (Get-Item -LiteralPath $Helper -Force -ErrorAction Stop).Length) {
        throw "helper 复制后大小不一致: $TmpHelper"
    }

    # 发布前重新核对目标，阻止预检后把目标换成目录/junction/符号链接。
    Ensure-OutDir -Path $OutDir
    foreach ($t in $Targets) { Assert-TargetPath -Path $t }
    Publish-Artifacts -Sources @($TmpExe, $TmpSha, $TmpHelper) -Destinations @($OutExe, $OutSha, $OutHelper)
    $script:CreatedOutDir = $false

    $Size = (Get-Item -LiteralPath $OutExe -Force -ErrorAction Stop).Length
    Write-Host "[ok] $OutExe ($Size bytes)"
    Write-Host "[sha256] $Hash"
    Write-Host "[helper] $OutHelper"
}

if ($Help) {
    Show-Usage
    exit 0
}
if (@($args).Count -gt 0) {
    [Console]::Error.WriteLine("ERROR: unexpected argument(s): " + ($args -join " "))
    Show-Usage
    exit 2
}

try {
    Invoke-Build
    exit 0
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
} finally {
    if ($script:Stage -and (Test-Path -LiteralPath $script:Stage)) {
        Remove-Item -LiteralPath $script:Stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($script:CreatedOutDir -and $script:CreatedOutDirPath -and (Test-Path -LiteralPath $script:CreatedOutDirPath)) {
        $left = @(Get-ChildItem -LiteralPath $script:CreatedOutDirPath -Force -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) {
            Remove-Item -LiteralPath $script:CreatedOutDirPath -Force -ErrorAction SilentlyContinue
        }
    }
}