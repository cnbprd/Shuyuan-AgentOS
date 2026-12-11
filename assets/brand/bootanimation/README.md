# 开机动画工程规范（OpenHarmony 目标树核对版）

> **设计分镜另见**：[`30-开机动画太极演道分镜.md`](../../../30-开机动画太极演道分镜.md)。该文把《太极演道》拆成“概念片 A / 真机 bootpic B / 桌面首启 overlay C”三轨，并记录显性太极、八卦、红印与 `DESIGN.md` 冻结基线的冲突裁决；本文仍是 `bootpic` 的唯一工程约束来源。
>
> **P2 冻结（2026-12-10）**：不再为开机动画重建带 `graphic_2d` 的 QEMU 镜像，也不把 `bootpic.zip` 验证纳入 P0。本文保留为源码核对与恢复预案；等 3A6000 真机有串口/HDMI 输出、能进 shell 之后，再按第 5 节恢复。
>
> 状态：工程约束 + 恢复预案，不是已刷入资源。当前没有最终自定义序列帧、没有经过 QEMU 验证的自制 `bootpic.zip`、没有替换 QEMU 镜像；源码自带的 LFS 实体已在 2026-12-10 拉齐。
>
> 核对基线：WSL `/root/oh`（2026-12-10）。不同 OpenHarmony 版本/产品可能使用不同退出属性与资源格式，**以目标产品源码为准**。

## 0.1 为什么现在冻结

当前 P0 的真机形态是 **串口/命令行启动**，不是图形桌面。为了验证一个开机动画去重建带 `graphic_2d` 的 QEMU 产品镜像，属于本末倒置；而且当前 QEMU 最小镜像根本没有 `/system/etc/graphic`，重建成本与 P0 目标无关。

冻结期间只做两件低成本的事：

1. 保留 `make_bootpic.py` 与两帧测试包，作为将来恢复的素材；
2. 在源码同步阶段检查 `data/bootpic.zip` 不是 Git LFS 指针，避免将来把 132 字节文本打进镜像。

恢复条件：3A6000 真机已能通过串口/HDMI 看到内核日志并进入 shell；此时再决定是否构建带 `graphic_2d` 的镜像，以及是否改播放器实现“等五层就绪再退出”。

## 0. 结论先行

1. **退出信号是系统属性 `bootevent.boot.completed`**，不是 hilog，也不是 SAMgr 直接向 bootanimation 发一个 ready 信号。`BootAnimationStrategy::CheckExitAnimation()` 只读这个布尔属性。
2. **不要在五层 SA 里手动把 `bootevent.boot.completed` 写成 `true`**。这个属性由 init 的 bootevent 模块统一裁决：它统计所有登记过的 bootevent，全部触发后才写 true。手动写会绕过投票，可能让动画提前退出，掩盖尚未就绪的服务。
3. **当前 `/root/oh` 这棵树不使用 `bootanimation.zip` + 根目录 `desc.txt` + `part0/`**。它使用 `/system/etc/graphic/bootpic.zip`，包内是 `config.json` + 图片序列；`desc.txt` 的 `WIDTH HEIGHT FPS`、`p 0 0 part0`、末尾空行等经验属于 Android/AOSP 及其衍生方案，只有确认目标产品确实加载 `bootanimation.zip` 时才适用。
4. **当前 `bootpic` 播放器是一次性播放，不是死循环**：播到最后一帧就停住；`FrameRate` 只接受 30 或 60；画面被压进屏幕短边形成的正方形区域。把 1280×720 直接塞进去会被拉伸/留黑边。
5. **“动画真死循环 + 等 `bootevent.boot.completed` 再退出”在当前树上不成立，但不是无条件永久死锁**：`graphic.cfg` 把 `bootevent.bootanimation.finished` 也登记成了 bootevent，而 `finished` 只在播放线程结束后才写入；默认 `duration_=60` 秒的 `StopBootAnimation()` 会在 60 秒时硬停播放线程，随后才写 `finished`。所以真循环的后果是“最多转 60 秒后被硬停，boot complete 被推迟到 60 秒”，不是“按五层就绪退出”。如果 `duration` 被配得更大，延迟更长；只有停止任务失效/被移除时，才会退化为永久等待。
6. 因此当前可安全验证的是**有限序列 + 最后一帧保持**；要实现“持续旋转直到五层就绪”，必须改产品源码/配置，不是只改资源包。

## 1. 已核实的退出链路

```text
五层 SA 各自 Publish 成功
  → 各自写入 bootevent.shuyuan.<layer>.ready=true
  → 五层 service cfg 的 bootevents 数组登记这些事件名
  → init 的 bootevent.c 逐个递减 g_bootEventNum
  → 全部触发后 SystemWriteParam("bootevent.boot.completed", "true")
  → bootanimation 的 CheckExitAnimation() 读取该属性
  → true：退出；false：继续轮询
```

源码证据（WSL `/root/oh`）：

| 事实 | 位置 |
| :--- | :--- |
| `BOOT_COMPLETED = "bootevent.boot.completed"` | `foundation/graphic/graphic_2d/frameworks/bootanimation/include/util.h:58` |
| `CheckExitAnimation()` 用 `system::GetBoolParameter(BOOT_COMPLETED, false)` 判断退出 | `.../src/boot_animation_strategy.cpp:33-52` |
| `bootevent.bootanimation.started/finished` 在 `CheckExitAnimation()` 里写入 | `.../src/boot_animation_strategy.cpp:37-40` |
| init 在全部 bootevent 触发后写 `bootevent.boot.completed=true` | `base/startup/init/services/modules/bootevent/bootevent.c:169、340、348` |
| bootanimation 服务登记了 `started` 与 `finished` 两个 bootevent | `foundation/graphic/graphic_2d/graphic.cfg:50-60` |
| 默认动画时长 `duration_=60` 秒 | `.../include/boot_animation_controller.h:34` |
| 到时 `StopBootAnimation()` 硬停播放线程 | `.../src/boot_animation_operation.cpp:60` |

### 1.1 推荐接法：让 init 统一裁决

五层各自在 `OnStart()` 的 `Publish(this)` 成功、IPC 可响应之后，写入自己的 bootevent：

```cpp
// 以灵台为例；实际头文件与链接目标以目标源码树为准
#include "parameter.h"

if (SetParameter("bootevent.shuyuan.lingtai.ready", "true") != 0) {
    // 记录失败；不要让“写不进就绪参数”静默通过
}
```

五层 service cfg 增加登记：

```json
"bootevents": [
    "bootevent.shuyuan.lingtai.ready"
]
```

参数权限：当前 `base/startup/init/services/etc/param/ohos.para.dac` 的默认规则是 `bootevent. = root:root:0775`，五层 SA 以 `system` 运行，默认写不进去。需要为五个事件增加精确权限（或目标产品支持的最长前缀规则）：

```text
bootevent.shuyuan.jingzhi.ready   = system:system:0775
bootevent.shuyuan.lingtai.ready   = system:system:0775
bootevent.shuyuan.jianguan.ready  = system:system:0775
bootevent.shuyuan.heming.ready    = system:system:0775
bootevent.shuyuan.lingzhong.ready = system:system:0775
```

启用 SELinux 的产品还要给五个服务域补 `set_prop` 规则和对应的属性类型；QEMU 首轮无策略时可先不查这一项，但真机/enforcing 必须补。

### 1.2 不推荐：五层直接写 `bootevent.boot.completed`

`bootevent.boot.completed` 不是普通“我准备好了”的标志，而是 init 对所有 bootevent 的汇总结果。五层手动写 true 会：

- 绕过 init 的 `g_bootEventNum` 计数；
- 让动画在其它已登记服务尚未就绪时提前退出；
- 让 `finished`/`started` 等 bootevent 的时序记录失真。

只有在无法修改 init、且明确接受上述风险的临时调试场景，才考虑手动写；不能把它写成正式方案。

### 1.3 版本差异

`bootevent.boot.completed` 不是所有 OpenHarmony 版本都使用。较早的源码解读使用 `persist.window.boot.inited`（注意拼写）判断退出。规范必须写“以目标产品源码为准”，不能把某一个版本的属性名当成跨版本真理。

## 2. 载体与格式：当前树 vs Android/AOSP

| 项目 | 当前 `/root/oh` | Android/AOSP 风格 |
| :--- | :--- | :--- |
| 资源路径 | `/system/etc/graphic/bootpic.zip` | 产品定义，常见 `bootanimation.zip` |
| 配置 | 包内 `config.json`，字段 `FrameRate` | 包根 `desc.txt` |
| 帧组织 | 图片条目，按文件名排序 | `part0/` 等目录 |
| 循环 | 播放器一次性播放，最后一帧保持 | `p 0 0 part0` 可无限循环 |
| 帧率 | 只接受 30 或 60 | `desc.txt` 首行任意 FPS |
| 画面适配 | 缩放到屏幕短边形成的正方形区域 | `desc.txt` 的 WIDTH/HEIGHT |

当前源码证据：

- `boot_picture_player.cpp:24`：`BOOT_PIC_ZIP = "/system/etc/graphic/bootpic.zip"`。
- `boot_picture_player.cpp:112-133`：只接受 `{60, 30}`，其它帧率回退到默认 `freq_=30`。
- `boot_picture_player.cpp:144-150`：`picCurNo_ >= imgVecSize_ - 1` 就 `Stop()`，不循环。
- `boot_picture_player.cpp:190`：绘制区域是 `pointX_, pointY_, pointX_+realWidth_, pointY_+realHeight_`；横屏时 `realWidth_=realHeight_=windowHeight_`，即正方形。
- `util.cpp:201-248`：`ReadZipFile()` 读的是 zip 条目，`config.json` 单独解析，没有 `desc.txt` 解析逻辑。

### 2.1 对 `desc.txt` 经验的处置

用户给出的这些经验本身没有错，但**只适用于确认使用 `bootanimation.zip` + `desc.txt` 的目标产品**：

- zip 根目录放 `desc.txt`，帧目录 `part0/`；
- 存储模式打包，不启用压缩；
- 首行 `WIDTH HEIGHT FPS`；
- 段行 `TYPE COUNT PAUSE PATH`，`p 0 0 part0` 表示无限循环；
- `desc.txt` 末尾保留空行；
- 8 位色深更稳。

当前 `/root/oh` 没有 `desc.txt` 解析路径，不应把上述字段写进本产品的资源包；否则会出现“包看起来对、播放器根本不读”的假实现。

### 2.2 `bootpic.zip` 的 LFS 指针风险

`/root/oh/foundation/graphic/graphic_2d/frameworks/bootanimation/data/bootpic.zip` 在 fresh clone / `repo sync` 后可能只有 132 字节，内容是 Git LFS pointer，不是真正的 zip。直接拿这棵树构建，镜像里会打进一个指针文件，bootanimation 读取失败。

2026-12-10 已在该树执行 `git lfs pull`，实际文件为 **1,363,678 字节**，`file` 识别为 Zip archive，`config.json` 为 `FrameRate=30`；`scripts/loongarch/check-bootpic.sh` 复验 PASS。但这只证明当前工作树已拉全，不证明未来同步一定拉全。

QEMU/真机验证前必须二选一：

1. 在源码树执行 `git lfs pull`，拿到真实的 `bootpic.zip`；并在同步后跑 `scripts/loongarch/check-bootpic.sh`，失败即停；
2. 用自制 `bootpic.zip` 替换该文件，或在产品层用 `cust.bootanimation.pics` 指向自制包。

## 3. 帧规格：按当前播放器修正

- **分辨率**：当前 `bootpic` 播放器把画面压进短边正方形。1280×720 横屏会被拉伸成 720×720；如果不想失真，需要：
  - 生成 720×720 的方形安全帧（16:9 内容上下留黑），或
  - 修改 `InitPicCoordinates()/OnDraw()` 保持图片宽高比并全屏绘制，或
  - 改用视频路径（需要媒体框架与视频资源）。
- **帧率**：30 或 60，不能用 15–20；15–20 在当前 `CheckFrameRateValid()` 下会被判非法并回退 30。
- **帧数**：有限序列建议 30–60 帧（30fps 下 1–2 秒），最后一帧保持到 `bootevent.boot.completed`。不要把它写成“无缝循环”，当前播放器不会循环。
- **内容**：光丝缓慢呼吸/旋转；不要做快速镜头运动；首末帧相位可以接近，但不要依赖循环衔接。
- **体积**：单帧优先控制色阶与 PNG 体积；当前播放器会把所有帧读进内存，帧数越多启动内存越高。1280×720 单帧约 1.6 MB 时，30 帧就是约 48 MB，需实测 7A2000/QEMU 内存余量。

## 4. 时序：有限播放 + 最后一帧保持

当前可工作的时序：

```text
bootanimation 启动
  → 光丝球序列播放（30/60fps，有限帧）
  → 播放线程结束，最后一帧保持
  → CheckExitAnimation() 写 bootevent.bootanimation.finished=true
  → 等待 init 写 bootevent.boot.completed=true
  → 动画进程退出
  → ArkUI 桌面拉起
```

约束：

1. 当前播放器不是死循环；序列结束后是“最后一帧保持”，不是“继续旋转”。
2. 五层 SA 未就绪时，动画不会黑屏，但可能停在最后一帧；这是当前实现的真实行为。
3. `bootevent.bootanimation.finished` 被登记为 bootevent，`bootevent.boot.completed` 要等它；所以 `finished` 必须在合理时间内写入。默认 `duration_=60` 秒，`StopBootAnimation()` 会在 60 秒时硬停播放线程；如果配置把 `duration` 放大，等待也会更长。
4. `hilog` 只负责底部日志显示，不参与退出判断。显示链路和退出链路是两条独立链路。
5. `CheckExitAnimationExt()` 只在 `bootevent.boot.completed=true` 之后才被调用，它是二级确认，不是超时保护；不能用它替代 boot completed。用户提议的“自定义 `bootevent.shuyuan.lingtai.ready` + 10 秒超时”若放在这个扩展钩子里，只能在 boot completed 已经为 true 后生效；如果 boot completed 永远不为 true，扩展钩子根本不会被调用。超时必须加在更外层（init watchdog 或改过的显示策略），不能靠 `CheckExitAnimationExt()`。
6. 早期黑屏边界不变：bootanimation 只能覆盖它自己启动后的阶段，内核到首帧之间仍需 bootloader/kernel splash 兜底。

### 4.1 如果要“真循环直到五层就绪”

这不是改资源包能完成的，需要产品补丁，至少三处：

1. **`graphic.cfg`**：从 bootanimation 服务的 `bootevents` 中移除 `bootevent.bootanimation.finished`（保留 `started`），否则 init 要等一个只在播放线程结束后才出现的事件；真循环会把 boot complete 拖到 60 秒硬停之后。
2. **显示策略**：`BootIndependentDisplayStrategy::Display()` / `BootCompatibleDisplayStrategy::Display()` 当前先 `join()` 播放线程，再轮询 `CheckExitAnimation()`；真循环时 `join()` 要等 60 秒硬停才返回，轮询根本没机会按五层就绪提前退出。需要改成播放线程与退出轮询并行，退出时主动停播放器。
3. **播放器**：`BootPicturePlayer::Draw()` 到最后一帧就 `Stop()`，且 `OnDraw()` 里 `imageVector_[curNo].reset()` 会释放帧；要循环就得保留帧、回绕索引，或改用长序列/视频。

在上述补丁完成前，规范只能承诺“有限序列 + 最后一帧保持”，不能承诺“持续旋转直到就绪”。

## 5. QEMU 静态帧验证预案

### 5.1 先决条件（当前不满足）

当前 `out/qemu-x86_64-linux/packages/phone/images/system.img` 是 100 MB 最小镜像，`/system/bin` 里没有 `bootanimation`，`/system/etc/graphic` 也不存在；当前构建树是 `ls3a5000_min`，不是带 `graphic_2d` 的 QEMU 产品。要对 QEMU 验证开机动画，必须先构建一个包含 `graphic_2d`/`bootanimation` 的产品镜像。

### 5.2 第一阶段：只验退出链路（推荐先做）

目标：不碰五层 SA，只验证“静态帧能显示、`bootevent.boot.completed` 到位后动画能退出、桌面能拉起”。

1. 用 2–3 张相同 PNG 生成真实 `bootpic.zip`，`config.json` 写 `{"FrameRate":30}`；不要用单帧（当前 `Draw()` 在 `imgVecSize_-1` 处停止，单帧可能一帧都不画）。仓库已带 `make_bootpic.py` 和两帧测试包 `shuyuan-bootpic-test.zip`：

   ```bash
   python3 make_bootpic.py \
     --frame shuyuan-holo-sphere-1280x720.png \
     --out shuyuan-bootpic-test.zip \
     --count 2 --fps 30
   ```

   测试包只验证“能解码、能显示、能退出”，1280×720 会被当前播放器压成正方形；视觉验收前必须处理宽高比。
2. 把 zip 放到镜像的 `/system/etc/graphic/bootpic.zip`；或通过 `bootanimation_custom_config.json` 的 `cust.bootanimation.pics` 指向自定义路径。
3. 启动 QEMU，串口日志确认：
   - `bootevent.bootanimation.started=true`
   - `bootevent.bootanimation.finished=true`
   - `bootevent.boot.completed=true`
4. 用 QMP `screendump` 或 VNC 在 1s/5s/10s 抓图，确认首帧出现、最后一帧保持、桌面拉起后动画退出。
5. 记录首帧延迟、内存占用、退出耗时。不要在这一阶段声称“五层 SA 就绪门禁已实现”。

### 5.3 第二阶段：五层 SA bootevent 门禁

1. 五层写入 `bootevent.shuyuan.<layer>.ready=true`；
2. 五层 cfg 登记对应 `bootevents`；
3. 补 `ohos.para.dac` 精确权限与 SELinux `set_prop`；
4. 重新构建，串口确认五个事件依次触发，最后才出现 `bootevent.boot.completed=true`；
5. 再做一次静态帧/有限序列启动，确认动画退出时间点晚于五层就绪。

## 6. 验收清单

- [ ] 目标产品实际加载的是 `bootpic.zip` 还是 `bootanimation.zip`，已用源码/镜像确认；
- [ ] 若用 `bootpic.zip`，包内是真实 zip，不是 Git LFS 指针；
- [ ] `config.json` 的 `FrameRate` 为 30 或 60，不是 15–20；
- [ ] 至少 2 帧；有限序列播完后最后一帧保持，不黑屏；
- [ ] 横屏 16:9 的拉伸/黑边问题已处理（方形安全帧、补丁或视频路径）；
- [ ] 五层 SA 的 `bootevent.shuyuan.*.ready` 能写入，且 init 最后才写 `bootevent.boot.completed=true`；
- [ ] `bootevent.bootanimation.started/finished` 与 `bootevent.boot.completed` 的时序有串口日志；
- [ ] hilog 只出现在底部日志带，不被误当成退出信号；
- [ ] QEMU 首帧延迟、内存、退出耗时已记录；
- [ ] 未把“静态基准帧”或“设计稿”写成“已替换开机动画”。

## 7. 当前边界

- 只有 16:9 母版和 1280×720 静态基准帧，以及两帧 `shuyuan-bootpic-test.zip`；
- 另有《太极演道》概念气氛板 `concept/taiji-storyboard-concept.png` 与灵枢概念设定图 `../assistant/lingzhu-concept-sheet.png`，均为概念稿，不是 `bootpic` 序列帧，也不是已实装资产；
- 没有最终 30–60 帧序列；测试包未在带 bootanimation 的 QEMU 产品镜像上验证；
- 没有五层 `bootevent.shuyuan.*.ready` 写入与 cfg 登记；
- 没有 `desc.txt` 解析路径（当前树不读它）；
- 没有 QEMU 带 bootanimation 的产品镜像；
- 没有真机/QEMU 替换记录。
