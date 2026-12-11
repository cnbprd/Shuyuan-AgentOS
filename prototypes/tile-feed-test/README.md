# 信息磁贴交互原型（ArkUI）

用于验证 `24-UIUX设计基线与冲突裁决.md` 第 3.1 节“信息磁贴”的最小交互：2×1 常驻奏报流、2×2 任务日志尾部，以及分页、暂停、减少动态效果、断流 `STALE`、用户上翻不抢滚动。

数据全部是本地 mock，不连接 `TileFeed`、通政司、灵台或真实任务账本；本工程只验收交互与视觉，不作为业务实现。

## 验收目标

| 编号 | 场景 | 通过标准 |
| --- | --- | --- |
| A | 2×1 奏报分页 | 3 条 mock 简报每 6 秒翻一页，最多 3 页循环；页码与来源/时间同步。 |
| B | 2×2 日志尾部 | 每 2.2 秒追加一条 mock 日志，始终显示最近 3 行；`rev` 单调递增。 |
| C | 用户上翻 | 点“模拟上翻·暂停跟随”后，视图冻结、`pending` 累计；点“回到最新”恢复跟随并把 `pending` 清零。 |
| D | 暂停刷新 | 打开“暂停刷新”后分页与日志都停止，磁贴与页头显示 `PAUSED`。 |
| E | 减少动态效果 | 打开“减少动态效果”后分页与日志冻结，改为静态显示。 |
| F | 断流 | 打开“强制断流”后保留上次成功快照，显示 `STALE` 与旧时间；恢复后回到 `LIVE`。 |

## 构建与安装

```powershell
$dev='F:\whale3d\deveco'
$env:DEVECO_SDK_HOME="$dev\sdk"
$env:JAVA_HOME="$dev\jbr"
$env:PATH="$dev\tools\node;$dev\jbr\bin;$env:PATH"

Set-Location -LiteralPath 'F:\ShuyuanAgent OS\prototypes\tile-feed-test'
& "$dev\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

$hdc="$dev\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc -t 127.0.0.1:5555 install -r '.\entry\build\default\outputs\default\entry-default-unsigned.hap'
& $hdc -t 127.0.0.1:5555 shell aa start -a EntryAbility -b com.cnbprd.shuyuan.tilefeed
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
& $hdc -t 127.0.0.1:5555 shell "snapshot_display -f /data/local/tmp/tile-feed.jpeg"
& $hdc -t 127.0.0.1:5555 file recv /data/local/tmp/tile-feed.jpeg '.\tile-feed.jpeg'
```

## 实测环境与边界

- DevEco Studio 26.0.1；HarmonyOS 7.0.1 x86 模拟器 `Mate 90 Pro`。
- 1280×2832、560 dpi；1 vp = 3.5 物理像素。
- 页面按 56 vp 顶部安全区避让状态栏；这是手机模拟器验证，3A6000/2in1 桌面布局尚未验证。
- 手机模拟器只声明 `phone/tablet`，暂不声明 `2in1`；`setWindowSystemBarProperties` 对 2in1 不可用的编译警告因此消除。
- 页面数据是 mock，未实现 `TileFeed` 的 `getSnapshot/subscribe/pause/resume/ack`，也未接入真实 Form/GenUI。
- 截图归档：`tile-feed.jpeg`（初始 LIVE）、`tile-feed-paused.jpeg`（上翻冻结）、`tile-feed-toggle.jpeg`（暂停 PAUSED）等，均在本目录。

## 实测记录（2026-12-11）

- `assembleHap` 成功，33 tasks；ArkTS 无功能警告，仅 `No signingConfig found`。
- 初始 `LIVE`：2×1 从 1/3 翻到 2/3，2×2 日志 `rev` 持续递增。
- 暂停：打开“暂停刷新”后页头、奏报磁贴、日志磁贴均显示 `PAUSED`，分页与追加停止。
- 减少动态：打开后 3 秒内 `rev` 保持 26 不变，分页不前进。
- 断流：打开“强制断流”后保留 `rev 26 · 20:38:28` 快照，奏报与日志状态点变琥珀，显示 `STALE`。
- 上翻：点“模拟上翻·暂停跟随”后日志停在 `#8–#10`，累计 1 条新日志；点“回到最新”恢复“跟随中”并清空计数。
- 截图见 `screenshots/01-live.jpeg`、`02-up-follow.jpeg`、`03-paused.jpeg`、`04-stale.jpeg`。

## 文件

- `entry/src/main/ets/pages/Index.ets`：两个信息磁贴与控制面板；所有状态与 mock 数据在本文件。
- `entry/src/main/ets/entryability/EntryAbility.ets`：加载页面，设置全屏与深色系统栏。
- `entry/src/main/resources/base/media/startIcon.png`：应用启动图标，保留自工程模板。
- `entry/build/`、`.hvigor/` 是构建产物，不入库。
