# 信息磁贴交互原型（ArkUI / 2in1）

用于验证 `24-UIUX设计基线与冲突裁决.md` 第 3.1 节“信息磁贴”的最小交互：2×1 常驻奏报流、2×2 任务日志尾部，以及分页、暂停、减少动态效果、断流 `STALE`、用户上翻不抢滚动。当前版本增加天象、能力两块磁贴，并把 `TileFeed` 落成 ArkTS 本地 mock adapter。

主验证环境是 HarmonyOS 7.0.1 x86 **2in1 模拟器 `MateBook Pro`**（3120×2080、304 dpi、1 vp≈1.9 物理像素）。手机 `Mate 90 Pro` 的截图只保留为早期回退记录，不作为本轮验收环境。

数据全部是本地 mock；`MockTileFeed` 不连接通政司、灵台或真实任务账本。本工程只验收交互、桌面布局与 adapter 契约形状，不作为业务实现。

## 验收目标

| 编号 | 场景 | 通过标准 |
| --- | --- | --- |
| A | 2×1 奏报分页 | 3 条 mock 简报每 6 秒翻一页，最多 3 页；到 3/3 停住，不循环。 |
| B | 2×2 日志尾部 | 每 2.2 秒追加一条 mock 日志，始终显示最近 3 行；`rev` 单调递增。 |
| C | 用户上翻 | 点“模拟上翻·暂停跟随”后，视图冻结、`pending` 累计；点“回到最新”恢复跟随并把 `pending` 清零。 |
| D | 暂停刷新 | 打开“暂停刷新”后分页与日志都停止，磁贴与页头显示 `PAUSED`。 |
| E | 减少动态效果 | 打开“减少动态效果”后分页、日志与天象都冻结，页头与磁贴显示 `PAUSED`。 |
| F | 断流 | 打开“强制断流”后保留上次成功快照，显示 `STALE` 与旧时间；恢复后回到 `LIVE`。 |
| G | 天象低频 | 天象磁贴每 5 秒更新一次时间/CPU/内存，不参与滚动预算。 |
| H | 能力固定入口 | 能力磁贴为静态入口，显示“问天 / 全局搜索·意图入口 / Super”，不刷新。 |

当前 A、B、G 由 `MockTileFeed` 的 delta 驱动；H 只取一次快照。页头与三块动态磁贴共用 `LIVE / STALE / PAUSED` 显示。

## 四磁贴桌面布局

`entry/src/main/ets/pages/Index.ets` 用根 `Stack` 的 `onAreaChange` 读取可用宽度：

- `width >= 760 vp` 进入宽屏：左列 `layoutWeight(2)`，右列 `layoutWeight(1)`，顶部对齐。
- 宽屏左列顺序：2×1 奏报 → `Row(天象 + 能力)` → 2×2 任务日志；右列放交互开关。
- 窄屏按页头 → 奏报 → 天象 → 能力 → 日志 → 控制的顺序纵向堆叠。
- 内容最大宽度 `1360 vp` 并水平居中；内边距为左右 20 vp、顶部 56 vp、底部 44 vp。
- 磁贴固定高度：2×1 为 `184 vp`，2×2 为 `340 vp`，避免翻页时顶动下方内容。
- 2in1 在 `EntryAbility.onWindowStageCreate` 中检测 `deviceInfo.deviceType === '2in1'`，调用 `mainWindow.maximize()` 进入全屏桌面；手机仍走原来的全屏 + 隐藏系统栏分支。
- 滚动预算：当前同时活跃滚动的只有 2×1 奏报和 2×2 日志，即 `2 / 2`；天象为 5 秒低频，能力静态。

2in1 冷启动会先显示系统启动图，数秒后进入磁贴页面；这是启动窗口，不是页面白屏。

## TileFeed mock adapter

`entry/src/main/ets/feed/TileFeed.ets` 定义 `TileFeed` 契约与 `MockTileFeed`：

- 类型：`TileFreshness`、`TilePayload`、`TileDelta`、`TileSnapshot`、`TileFeed`。
- 方法：`getSnapshot`、`subscribe`、`setPriority`、`pause`、`resume`、`ack`。
- 一个统一的 500ms tick 多路复用四个磁贴，不为每个磁贴单独起定时器。
- 四个快照：`brief`（通政）、`task`（灵台）、`sky`（监观）、`ability`（灵枢）。
- 简报每 6 秒推进一页，最多 3 页；任务日志每 2.2 秒追加一条，保留最近 40 条；`revision` 单调递增；天象每 5 秒更新；能力保持静态。

接入范围：

- 奏报、任务、天象三块都调用 `getSnapshot`、`setPriority(...,'visible')` 和 `subscribe`，由 adapter 推送更新。
- 能力磁贴只调用 `getSnapshot('ability')`，按设计保持静态，不进入滚动预算。
- `Index.ets` 已删除页面级分页/日志定时器；简报页码、标题、来源、时间与日志 `rev`、行内容都由 adapter 的 snapshot/delta 回填。
- `resetDemo()` 会调用 `feed.reset()` 并重新取四块快照；三个 Toggle 使用 `$$` 双向绑定，重置后开关视觉与状态一致。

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
- 2in1 冷启动：启动图结束后进入全屏，屏幕 3120×2080；内容宽度受 1360 vp 上限约束并居中，双栏四磁贴布局生效。
- `LIVE`：最终适配器版启动为 1/3（19，21:49:35，rev 12）；连续运行到 3/3（20，21:49:48，rev 23），随后继续等待 7 秒仍停在 3/3（13/14 同版对照）。天象按 5 秒刷新，日志 `rev` 单调递增。
- 暂停：页头、2×1、天象、2×2 均显示 `PAUSED`；天象停在 21:50:16，日志 `rev` 停在 29（21）。
- 上翻：点“模拟上翻·暂停跟随”后停在 `#18–#20`，3 秒内累计 1 条新日志；按钮变为“回到最新”，副标题改为“视图已冻结”（22）。
- 断流：打开“强制断流”后保留 21:50:36 的旧快照，页头、奏报、天象、日志均显示 `STALE`；日志行停在 rev 37（23）。
- 减少动态：打开后页头、奏报、天象、日志均显示 `PAUSED`，分页、日志与天象全部冻结；当前把“减少动态”映射为 `PAUSED` 显示，这是本原型的简化状态（24）。
- 重置：先打开“减少动态效果”，再点“重置演示”，三个开关恢复关闭，页面回到 1/3、日志 rev 12（25）。`$$` 双向绑定修复了此前“状态已重置但 Toggle 视觉仍开着”的问题。
- 手机端早期记录仍可通过 `screenshots/01-live.jpeg` 至 `04-stale.jpeg` 查看，但不再作为本轮桌面验收依据。

## 截图

- `screenshots/2in1-19-adapter-live.jpeg`：最终适配器版全屏 `LIVE` 初始态，2×1 简报 1/3，日志 rev 12。
- `screenshots/2in1-20-adapter-p3.jpeg`：2×1 翻到 3/3 后停住，天象与日志继续更新。
- `screenshots/2in1-21-adapter-paused.jpeg`：暂停刷新，页头、奏报、天象、日志 `PAUSED`。
- `screenshots/2in1-22-adapter-up.jpeg`：上翻冻结，显示“回到最新”和 1 条新日志。
- `screenshots/2in1-23-adapter-stale.jpeg`：强制断流，保留 21:50:36 旧快照，四块均显示 `STALE`。
- `screenshots/2in1-24-adapter-reduced.jpeg`：减少动态效果，四块显示 `PAUSED`。
- `screenshots/2in1-25-reset-check.jpeg`：重置后三开关关闭、页面回到 1/3，验证 Toggle 视觉同步。
- `screenshots/2in1-13-adapter-p3.jpeg`、`2in1-14-adapter-stop.jpeg`：适配器中途版本的三页停住对照。
- `screenshots/2in1-07a` 至 `2in1-11`：本地定时器阶段历史截图，仅对照。
- `screenshots/2in1-01-live.jpeg` 至 `2in1-05-reduced.jpeg`：双磁贴阶段历史截图，仅对照。
- `screenshots/01-live.jpeg` 至 `04-stale.jpeg`：手机端早期截图，仅历史对照。

## 文件

- `entry/src/main/ets/pages/Index.ets`：四块信息磁贴、控制面板、响应式双栏布局与全部 mock 状态。
- `entry/src/main/ets/feed/TileFeed.ets`：`TileFeed` 契约与 `MockTileFeed` 本地 adapter。
- `entry/src/main/ets/entryability/EntryAbility.ets`：2in1 最大化；手机全屏、隐藏系统栏并设置深色系统栏。
- `entry/src/main/module.json5`：`deviceTypes` 为 `phone / tablet / 2in1`。
- `entry/src/main/resources/base/media/startIcon.png`：应用启动图标，保留自工程模板。
- `entry/build/`、`.hvigor/`：构建产物，不入库。

## 边界

- `MockTileFeed` 是可编译、可调用的本地 adapter；奏报、任务、天象订阅，能力仅取快照且按设计静态。它仍未连接通政司、灵台、监观或真实 Form/GenUI。
- “上翻”仍是按钮驱动的状态机，未实现真实滚动手势与 hover/触摸自动暂停。
- 2in1 当前强制最大化，应用内没有“还原窗口”控件；需要窗口态时使用系统窗口管理。
- `setWindowSystemBarEnable` / `setWindowSystemBarProperties` 的 2in1 编译警告尚未通过平台条件编译彻底消除。
- 3A6000 真机上的四磁贴布局、频率预算与 GPU 路径尚未验证。
