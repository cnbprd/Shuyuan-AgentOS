# 枢元启动盘制作 · 铸简台：真实窗口冒烟（不写盘、不提权）
# 用法：pwsh -File zhuojian-live-smoke.ps1 -Exe <exe> -OutDir <dir> [-Image <fixture.img>]
# 做的事（v2.3.1 起）：
#   1) 以 --no-elevate --zhuojian [--image <fixture>] 启动真实窗体 → 等扫描/校验跑完 → PrintWindow 抓 live-01-window.png
#      （选盘幕：只列可用的 USB 整盘；单盘自动选中、多盘不预选）。
#   2) 先按 D1080 的方式向客户区 (861,619)（右下角主按钮【下一步 · 选好了】/【用这个镜像】中心）发 WM_LBUTTONDOWN/UP；
#      若截图未变（部分会话/锁屏状态下鼠标消息不进 WinForms），改发回车 WM_KEYDOWN VK_RETURN 推进到“第二步 · 选择安装镜像（验卷）”，
#      校验完成后再抓 live-02-image-view.png。
#   3) 再发一次回车 = 【用这个镜像】→ 进入“第三步 · 开始制作（铭刻）”朱砂确认幕（不点【准 · 开始制作】，不写盘）→ 抓 live-03-confirm.png。
#   4) 确认幕回车 = 【止 · 取消】→ 回到验卷幕（不写入）→ 抓 live-04-back-to-image.png（应与 live-02 逐字节一致）。
#   5) 验卷幕 Esc = 安全退出 → 窗体自关，记录退出码。全程不触碰任何块设备。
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
function Save-Shot([IntPtr]$h, [int]$w, [int]$ht, [string]$path, [ref]$lum, [ref]$okFlag) {
    $bmp = New-Object System.Drawing.Bitmap($w, $ht)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = [ZjWin]::PrintWindow($h, $hdc, 2)
    $g.ReleaseHdc($hdc); $g.Dispose()
    $ratio = Get-LumRatio $bmp
    if (-not $ok -or $ratio -lt 0.03) { $bmp.Dispose(); return $false }
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    $lum.Value = $ratio; $okFlag.Value = $ok
    return $true
}
function Get-Sha([string]$path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$argsLine = "--no-elevate --zhuojian"
if ($Image) { $argsLine += " --image `"$Image`"" }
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
Start-Sleep -Milliseconds 3500          # 等磁盘扫描与镜像校验完成（fixture 1 MiB，毫秒级；留足余量）
$proc.Refresh()
$title = $proc.MainWindowTitle
$r = New-Object ZjWin+RECT
[void][ZjWin]::GetWindowRect($hwnd, [ref]$r)
$w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
$lum = 0.0; $okFlag = $false
$shot1 = Join-Path $OutDir 'live-01-window.png'
if (-not (Save-Shot $hwnd $w $h $shot1 ([ref]$lum) ([ref]$okFlag))) {
    Write-Output "LIVE_SMOKE_FAIL reason=printwindow_blank"
    if (-not $proc.HasExited) { $proc.Kill() }
    exit 1
}

# 1) 先按原方式点击 (861,619)（选盘幕主按钮中心）；若鼠标消息没被处理（截图不变）再用回车推进
$clickX = 861; $clickY = 619
$lp = [IntPtr](($clickY -shl 16) -bor ($clickX -band 0xFFFF))
[void][ZjWin]::PostMessage($hwnd, 0x0201, [IntPtr]1, $lp)
[void][ZjWin]::PostMessage($hwnd, 0x0202, [IntPtr]::Zero, $lp)
Start-Sleep -Milliseconds 1500
$probe = Join-Path $OutDir 'live-02-image-view.png'
$l2 = 0.0; $o2 = $false
[void](Save-Shot $hwnd $w $h $probe ([ref]$l2) ([ref]$o2))
$clickWorked = (Get-Sha $probe) -ne (Get-Sha $shot1)
$via = 'click'
if (-not $clickWorked) {
    $via = 'enter'
    [void][ZjWin]::PostMessage($hwnd, 0x0100, [IntPtr]0x0D, [IntPtr]0)   # WM_KEYDOWN VK_RETURN =【下一步 · 选好了】
    Start-Sleep -Milliseconds 1500
    [void](Save-Shot $hwnd $w $h $probe ([ref]$l2) ([ref]$o2))
}
$advanced = (Get-Sha $probe) -ne (Get-Sha $shot1)
Write-Output ("LIVE_SMOKE_STEP2 via={0} click_worked={1} advanced={2} printwindow={3} lum={4} shot={5}" -f $via, $clickWorked, $advanced, $o2, $l2, $probe)

# 2) 验卷幕回车 = 【用这个镜像】 → 第三步朱砂确认幕（不点【准 · 开始制作】，不写盘）
$shot3 = Join-Path $OutDir 'live-03-confirm.png'
$l3 = 0.0; $o3 = $false
if ($advanced -and -not $proc.HasExited) {
    [void][ZjWin]::PostMessage($hwnd, 0x0100, [IntPtr]0x0D, [IntPtr]0)
    Start-Sleep -Milliseconds 900
    [void](Save-Shot $hwnd $w $h $shot3 ([ref]$l3) ([ref]$o3))
}
$confirmShown = (Test-Path -LiteralPath $shot3) -and ((Get-Sha $shot3) -ne (Get-Sha $probe))

# 3) 确认幕回车 = 【止 · 取消】 → 回验卷幕（与 live-02 同状态）
$shot4 = Join-Path $OutDir 'live-04-back-to-image.png'
$backSame = $false
if ($confirmShown -and -not $proc.HasExited) {
    [void][ZjWin]::PostMessage($hwnd, 0x0100, [IntPtr]0x0D, [IntPtr]0)
    Start-Sleep -Milliseconds 900
    $l4 = 0.0; $o4 = $false
    [void](Save-Shot $hwnd $w $h $shot4 ([ref]$l4) ([ref]$o4))
    $backSame = (Test-Path -LiteralPath $shot4) -and ((Get-Sha $shot4) -eq (Get-Sha $probe))
}
Write-Output ("LIVE_SMOKE_STEPS confirm_shown={0} enter_on_confirm_is_cancel={1} shot3={2} shot4={3}" -f $confirmShown, $backSame, $shot3, $shot4)

# 4) 验卷幕 Esc = 安全退出（关窗）；若未退出再发 WM_CLOSE
$escCount = 0
if (-not $proc.HasExited) {
    [void][ZjWin]::PostMessage($hwnd, 0x0100, [IntPtr]0x1B, [IntPtr]0)
    $escCount++
    for ($i = 0; $i -lt 12; $i++) { Start-Sleep -Milliseconds 250; if ($proc.HasExited) { break } }
}
$escaped = $proc.HasExited
$viaClose = $false
if (-not $escaped) {
    [void][ZjWin]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    for ($i = 0; $i -lt 16; $i++) { Start-Sleep -Milliseconds 250; if ($proc.HasExited) { $viaClose = $true; break } }
}
if (-not $escaped -and -not $viaClose) { try { $proc.Kill() } catch { } }
$code = if ($proc.HasExited) { $proc.ExitCode } else { -999 }
Write-Output ("LIVE_SMOKE window_title={0} size={1}x{2} printwindow={3} lum={4} shot={5} esc_sent={6} esc_closed={7} wmclose_closed={8} exit={9}" -f $title, $w, $h, $okFlag, $lum, $shot1, $escCount, $escaped, $viaClose, $code)
if ($advanced -and $confirmShown -and $backSame -and ($escaped -or $viaClose)) { exit 0 } else { exit 1 }