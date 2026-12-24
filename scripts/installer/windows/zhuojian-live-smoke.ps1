# 枢元启动盘制作 · 铸简台：真实窗口冒烟（不写盘、不提权）
# 用法：pwsh -File zhuojian-live-smoke.ps1 -Exe <exe> -OutDir <dir> [-Image <fixture.img>]
# 做的事：以 --no-elevate 启动真实窗体 → 等窗口出现并让扫描/校验跑完 → 抓一张真实窗口截图
#         → 发 Esc 让窗体自关 → 若未退出再发 WM_CLOSE → 记录退出码。整个过程不触碰任何块设备。
param(
    [Parameter(Mandatory=$true)][string]$Exe,
    [Parameter(Mandatory=$true)][string]$OutDir,
    [string]$Image = ""
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
if (-not ('ZjWin' -as [type])) {
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class ZjWin {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@
}
function Get-LumRatio([System.Drawing.Bitmap]$bmp) {
    $n = 0; $lit = 0
    for ($y = 0; $y -lt $bmp.Height; $y += 6) {
        for ($x = 0; $x -lt $bmp.Width; $x += 6) {
            $c = $bmp.GetPixel($x, $y); $n++
            if (($c.R + $c.G + $c.B) -gt 90) { $lit++ }
        }
    }
    return [math]::Round($lit / [double]$n, 4)
}
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$argsLine = "--no-elevate --zhuojian"
if ($Image) { $argsLine += " --image $Image" }
$proc = Start-Process -FilePath $Exe -ArgumentList $argsLine -PassThru
$hwnd = [IntPtr]::Zero
for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 250
    $proc.Refresh()
    if ($proc.HasExited) { break }
    if ($proc.MainWindowHandle -ne [IntPtr]::Zero) { $hwnd = $proc.MainWindowHandle; break }
}
if ($hwnd -eq [IntPtr]::Zero) {
    if (-not $proc.HasExited) { $proc.Kill() }
    Write-Output "LIVE_SMOKE_FAIL reason=no_window"
    exit 1
}
[void][ZjWin]::SetForegroundWindow($hwnd)
Start-Sleep -Milliseconds 3500          # 等磁盘扫描与镜像校验完成（fixture 6MB，毫秒级；留足余量）
$proc.Refresh()
$title = $proc.MainWindowTitle
$r = New-Object ZjWin+RECT
[void][ZjWin]::GetWindowRect($hwnd, [ref]$r)
$w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
$bmp = New-Object System.Drawing.Bitmap($w, $h)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$hdc = $g.GetHdc()
$ok = [ZjWin]::PrintWindow($hwnd, $hdc, 2)
$g.ReleaseHdc($hdc); $g.Dispose()
$ratio = Get-LumRatio $bmp
$shot = Join-Path $OutDir 'live-01-window.png'
if (-not $ok -or $ratio -lt 0.03) {
    $bmp.Dispose()
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size($w, $h)))
    $g.Dispose()
    $ratio = Get-LumRatio $bmp
    $shot = Join-Path $OutDir 'live-01-window.png'
}
$bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()

# 点一次主按钮【下一步 · 选好了】（客户区 861,619）→ 进入“选择安装镜像”幕并等校验完成 → 再抓一张
$clickX = 861; $clickY = 619
$lp = [IntPtr](($clickY -shl 16) -bor ($clickX -band 0xFFFF))
[void][ZjWin]::PostMessage($hwnd, 0x0201, [IntPtr]1, $lp)
[void][ZjWin]::PostMessage($hwnd, 0x0202, [IntPtr]::Zero, $lp)
Start-Sleep -Milliseconds 3000
$proc.Refresh()
if (-not $proc.HasExited) {
    $bmp2 = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp2)
    $hdc2 = $g.GetHdc()
    $ok2 = [ZjWin]::PrintWindow($hwnd, $hdc2, 2)
    $g.ReleaseHdc($hdc2); $g.Dispose()
    $ratio2 = Get-LumRatio $bmp2
    $shot2 = Join-Path $OutDir 'live-02-image-view.png'
    $bmp2.Save($shot2, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp2.Dispose()
    Write-Output ("LIVE_SMOKE_STEP2 printwindow={0} lum={1} shot={2}" -f $ok2, $ratio2, $shot2)
}

# Esc：镜像幕 → 返回选盘幕 → 再 Esc 关闭窗体（两幕都按 Esc 均应安全退出，不进入确认/写入）
$escCount = 0
for ($k = 0; $k -lt 2; $k++) {
    if ($proc.HasExited) { break }
    [void][ZjWin]::PostMessage($hwnd, 0x0100, [IntPtr]0x1B, [IntPtr]0)
    $escCount++
    for ($i = 0; $i -lt 8; $i++) { Start-Sleep -Milliseconds 250; if ($proc.HasExited) { break } }
}
$escaped = $proc.HasExited
$viaClose = $false
if (-not $escaped) {
    [void][ZjWin]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    for ($i = 0; $i -lt 16; $i++) { Start-Sleep -Milliseconds 250; if ($proc.HasExited) { $viaClose = $true; break } }
}
if (-not $escaped -and -not $viaClose) { try { $proc.Kill() } catch { } }
$code = if ($proc.HasExited) { $proc.ExitCode } else { -999 }
Write-Output ("LIVE_SMOKE window_title={0} size={1}x{2} printwindow={3} lum={4} shot={5} esc_sent={6} esc_closed={7} wmclose_closed={8} exit={9}" -f $title, $w, $h, $ok, $ratio, $shot, $escCount, $escaped, $viaClose, $code)
if ($escaped -or $viaClose) { exit 0 } else { exit 1 }