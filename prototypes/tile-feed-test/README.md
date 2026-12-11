# 信息磁贴交互原型（ArkUI / 2in1）

用于验证 `24-UIUX设计基线与冲突裁决.md` 第 3.1 节“信息磁贴”的最小交互：2×1 常驻奏报流、2×2 任务日志尾部，以及分页、暂停、减少动态效果、断流 `STALE`、用户上翻不抢滚动。

当前主验证环境是 HarmonyOS 7.0.1 x86 **2in1 模拟器 `MateBook Pro`**（3120×2080、304 dpi、1 vp≈1.9 物理像素）。手机 `Mate 90 Pro` 的截图只保留为早期回退记录，不作为本轮验收环境。

数据全部是本地 mock，不连接 `TileFeed`、通政司、灵台或真实任务账本；本工程只验收交互与桌面布局，不作为业务实现。

## 验收目标

| 编号 | 场景 | 通过标准 |
| --- | --- | --- |
| A | 2×1 奏报分页 | 3 条 mock 简报每 6 秒翻一页，最多 3 页循环；页码与来源/时间同步。 |
| B | 2×2 日志尾部 | 每 2.2 秒追加一条 mock 日志，始终显示最近 3 行；`rev` 单调递增。 |
| C | 用户上翻 | 点“模拟上翻·暂停跟随”后，视图冻结、`pending` 累计；点“回到最新”恢复跟随并把 `pending` 清零。 |
| D | 暂停刷新 | 打开“暂停刷新”后分页与日志都停止，磁贴与页头显示 `PAUSED`。 |
| E | 减少动态效果 | 打开“减少动态效果”后分页与日志冻结，改为静态显示。 |
| F | 断流 | 打开“强制断流”后保留上次成功快照，显示 `STALE` 与旧时间；恢复后回到 `LIVE`。 |

## 2in1 桌面布局

`entry/src/main/ets/pages/Index.ets` 用根 `Stack` 的 `onAreaChange` 读取可用宽度：

- `width >= 760 vp` 进入宽屏：页头下用 `Row`，左列 `layoutWeight(2)` 放 2×1 奏报与 2×2 日志，右列 `layoutWeight(1)` 放交互开关，顶部对齐。
- 窄屏仍按页头 → 奏报 → 日志 → 控制的顺序纵向堆叠。
- 内容最大宽度 `1360 vp` 并水平居中；内边距为左右 20 vp、顶部 56 vp、底部 44 vp。
- 磁贴固定高度：2×1 为 `184 vp`，2×2 为 `340 vp`，避免翻页时顶动下方内容。
- 2in1 在 `EntryAbility.onWindowStageCreate` 中检测 `deviceInfo.deviceType === '2in1'`，调用 `mainWindow.maximize()` 进入全屏桌面；手机仍走原来的全屏 + 隐藏系统栏分支。

2in1 冷启动会先显示系统启动图，数秒后进入磁贴页面；这是启动窗口，不是页面白屏。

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
& $hdc -t 127.0.0.1:5555 shell aa force-stop com.cnbprd.shuyuan.tilefeed
& $hdc -t 127.0.0.1:5555 shell aa start -a EntryAbility -b com.cnbprd.shuyuan.tilefeed
```

## 2in1 模拟器启动

首次使用需先下载 `pc_all_x86` 镜像；实例目录只有 `config.ini` 时直接 `-start` 会静默退出。

```powershell
$emu='F:\whale3d\deveco\tools\emulator\Emulator.exe'
$inst='C:\Users\yangmengke\AppData\Local\Huawei\Emulator\deployed'
$img='C:\Users\yangmengke\AppData\Local\Huawei\Sdk'

& $emu -install -deviceType 2in1 -osVersion 'HarmonyOS 7.0.0(26.0.1)' -imageRoot $img

$argLine='-start "MateBook Pro" -instancePath "'+$inst+'" -imageRoot "'+$img+'" -bootMode coldboot'
Start-Process -FilePath $emu -ArgumentList $argLine
```

`-instancePath` 必须传实例父目录，`-start` 会把实例名拼到它后面。模拟器起来后直连 hdc：

```powershell
& $hdc tconn 127.0.0.1:5555
& $hdc list targets
```

2in1 锁屏时启动 Ability 会报 `10106102`。先按电源键唤醒，再点击用户头像解锁：

```powershell
& $hdc -t 127.0.0.1:5555 shell "uitest uiInput keyEvent Power"
& $hdc -t 127.0.0.1:5555 shell "uitest uiInput click 1560 1370"
```

截图：

```powershell
& $hdc -t 127.0.0.1:5555 shell "snapshot_display -f /data/local/tmp/tile-feed.jpeg"
& $hdc -t 127.0.0.1:5555 file recv /data/local/tmp/tile-feed.jpeg '.\tile-feed.jpeg'
```

## 实测记录（2026-12-11，2in1）

- 构建：`assembleHap` 成功，33 tasks，`BUILD SUCCESSFUL`；仍保留两条 ArkTS 警告，指向 `EntryAbility.ets` 的 `setWindowSystemBarEnable` / `setWindowSystemBarProperties` 对 2in1 不可用。代码已用 `deviceInfo.deviceType` 分支隔离，2in1 只走 `maximize()`，运行时不受影响。
- 2in1 冷启动：启动图结束后进入全屏，屏幕 3120×2080；内容宽度受 1360 vp 上限约束并居中，双栏布局生效。
- `LIVE`：2×1 从 1/3 翻到 2/3；2×2 日志 `rev` 从 20 持续递增到 41。
- 暂停：页头、2×1、2×2 均显示 `PAUSED`，分页与日志追加停止。
- 上翻：点“模拟上翻·暂停跟随”后停在 `#19–#21`，3 秒内累计 2 条新日志；按钮变为“回到最新”，点回后恢复“跟随中”并清零。
- 断流：打开“强制断流”后保留 21:03:51 的旧快照，页头与磁贴显示 `STALE`；关闭后恢复 `LIVE`。
- 减少动态：打开后 `rev` 保持 41，分页与追加冻结；页头仍显示 `LIVE`。当前原型把“减少动态”实现为静态快照，没有新增 `STATIC` 状态，这是与完整 `TileFeed` 语义的已知差距。
- 手机端早期记录仍可通过 `screenshots/01-live.jpeg` 至 `04-stale.jpeg` 查看，但不再作为本轮桌面验收依据。

## 截图

- `screenshots/2in1-01-live.jpeg`：2in1 全屏 `LIVE`，双栏布局，2×1 简报 2/3、2×2 日志尾部。
- `screenshots/2in1-02-up-follow.jpeg`：上翻冻结，显示“回到最新”和 2 条新日志。
- `screenshots/2in1-03-paused.jpeg`：暂停刷新，页头与磁贴 `PAUSED`。
- `screenshots/2in1-04-stale.jpeg`：强制断流，保留旧快照并显示 `STALE`。
- `screenshots/2in1-05-reduced.jpeg`：减少动态效果，静态快照。
- `screenshots/01-live.jpeg` 至 `04-stale.jpeg`：手机端早期截图，仅历史对照。

## 文件

- `entry/src/main/ets/pages/Index.ets`：两个信息磁贴、控制面板、响应式双栏布局与全部 mock 状态。
- `entry/src/main/ets/entryability/EntryAbility.ets`：2in1 最大化；手机全屏、隐藏系统栏并设置深色系统栏。
- `entry/src/main/module.json5`：`deviceTypes` 为 `phone / tablet / 2in1`。
- `entry/src/main/resources/base/media/startIcon.png`：应用启动图标，保留自工程模板。
- `entry/build/`、`.hvigor/`：构建产物，不入库。

## 边界

- 数据是 mock，未实现 `TileFeed` 的 `getSnapshot/subscribe/pause/resume/ack`，也未接入真实 Form/GenUI。
- “上翻”仍是按钮驱动的状态机，未实现真实滚动手势。
- 2in1 当前强制最大化，应用内没有“还原窗口”控件；需要窗口态时使用系统窗口管理。
- `setWindowSystemBarEnable` / `setWindowSystemBarProperties` 的 2in1 编译警告尚未通过平台条件编译彻底消除。
- 3A6000 真机上的 2in1 布局、频率预算与 GPU 路径尚未验证。
