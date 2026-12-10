# Logo 尺寸验收页（ArkUI）

用于在真实 ArkUI 光栅化下验收枢元主标的 16/24/32 vp 表现。它不是品牌资产目录，正式主标在 `assets/brand/logo/`。

## 结论

- A3（128 线宽）在 24/32 vp 清晰，S 缝没有糊死；24 vp 磁贴背景印记 `opacity 0.6` 不抢时间文字。
- A3 在 16 vp 接近下限，16 vp 采用 A（140 线宽）光学字重。
- 因此 A3 定稿为主标，A 只保留为 16 vp 字重，B/C 淘汰。

## 构建与安装

```powershell
$dev='F:\whale3d\deveco'
$env:DEVECO_SDK_HOME="$dev\sdk"
$env:JAVA_HOME="$dev\jbr"
$env:PATH="$dev\tools\node;$dev\jbr\bin;$env:PATH"

Set-Location -LiteralPath 'F:\ShuyuanAgent OS\prototypes\logo-size-test'
& "$dev\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

$hdc="$dev\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc -t 127.0.0.1:5555 install -r '.\entry\build\default\outputs\default\entry-default-unsigned.hap'
& $hdc -t 127.0.0.1:5555 shell aa start -a EntryAbility -b com.cnbprd.shuyuan.logosize
```

## 模拟器启动（本机实测参数）

```powershell
$emu='F:\whale3d\deveco\tools\emulator\Emulator.exe'
$inst='C:\Users\yangmengke\AppData\Local\Huawei\Emulator\deployed'
$img='C:\Users\yangmengke\AppData\Local\Huawei\Sdk'
$argLine='-start "Mate 90 Pro" -instancePath "'+$inst+'" -imageRoot "'+$img+'" -bootMode coldboot'
Start-Process -FilePath $emu -ArgumentList $argLine
```

`-instancePath` 必须传实例的父目录，`-start` 会把实例名拼到它后面；传实例目录本身会得到 `"...\Mate 90 Pro\Mate 90 Pro" is not found`。

模拟器起来后，`hdc list targets` 仍可能是空；用 `hdc tconn 127.0.0.1:5555` 直连，再 `hdc list targets` 应显示 `127.0.0.1:5555`。

锁屏状态下启动 Ability 会报 `10106102`。先上滑解锁：

```powershell
& $hdc -t 127.0.0.1:5555 shell "uitest uiInput swipe 640 2400 640 500 400"
```

截图：

```powershell
& $hdc -t 127.0.0.1:5555 shell "snapshot_display -f /data/local/tmp/logo-page.jpeg"
& $hdc -t 127.0.0.1:5555 file recv /data/local/tmp/logo-page.jpeg '.\logo-page.jpeg'
```

## 实测环境与边界

- DevEco Studio 26.0.1；HarmonyOS 7.0.1 x86 模拟器 `Mate 90 Pro`。
- 1280×2832、560 dpi；1 vp = 3.5 物理像素。
- 页面按 16/24/32 vp 渲染，截图对应 56/84/112 物理像素；这是设计尺寸验收，不是 16 个物理像素的极限测试。
- 截图归档：`assets/brand/logo/arkui-size-test-20261210.jpeg`、`assets/brand/logo/arkui-tile-test-20261210.jpeg`。

## 文件

- `entry/src/main/ets/pages/Index.ets`：验收页；A3/A 两行 16/24/32 vp，外加 24 vp 磁贴 `opacity 1.0/0.6/0.4`。
- `entry/src/main/ets/entryability/EntryAbility.ets`：加载页面，设置全屏与深色系统栏。
- `entry/src/main/resources/base/media/logo_a3.svg`、`logo_a.svg`：A3/A 矢量源，与正式资产同几何。
- `entry/build/`、`.hvigor/` 是构建产物，不入库。
