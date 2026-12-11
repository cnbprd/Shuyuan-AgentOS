# 变更记录

格式参考 Keep a Changelog，版本遵循 SemVer；预发布阶段用 `-dev` 后缀。日期为北京时间。

## [Unreleased]

### 变更

- **灵枢唤醒与奏报机制（2026-12-12）**：新增 `34-灵枢唤醒与奏报机制.md`，把“语音/玉簪/画弧/右缘唤起、知止强制、令终温和汇报、算力求助、玉簪待机”收敛为三通道状态机：用户唤起、系统奏报·温和、系统奏报·强制。关键裁决：标题“灵枢（纳言）”是混名（灵枢=人格，纳言=ASR/TTS，仲谋=引擎）；`被动/主动` 改称用户唤起/系统奏报；`枢元` 是产品名，未过误唤醒测试前不作第二唤醒词；`双眼变红` 与 `28` 的右眼红冲突，建议保留右眼；`止字印` 需按 `33` 的 A/B 印章裁决；`简书铺开` 改为灵枢气泡，简书输入不混用；算力预警只询问，不自动组网。待机玉簪限频 ≤1Hz、可静音、减少动态效果下静态，待机不常开麦克风。`README` 与 `28` 顶部同步登记；未改 ASR/TTS、未新增 SA、未上机验证。
- **太极归藏拟人化关机流程（2026-12-12）**：新增 `33-太极归藏关机流程.md`，把“灵枢唤醒→岁除清单→知止审计→太极归藏→熄屏”拆成 `IDLE/WAKE/INTENT/CHECKLIST/CONFIRM/DRAIN/SEAL/ANIMATE/POWEROFF` 状态机；明确语音只能发起、不能确认，物理落印才生效；DRAIN 默认 10s/最长 30s，超时列出未收口项，强制关机需二次物理确认。关键裁决：双印章与 `DESIGN` 8.4/9“禁止印章盖下”正面冲突，A 方案需正式解冻，B 方案改用朱批/墨批或知止结界；`岁除`（UI/`shutdown_center`）与 `知止`（9905 治理）不得混名；`灵枢记录简书`改为岁除事务/知止审计；`资源释放完毕`/`数据落盘`必须由真实回执触发。当前无 `RequestShutdown`/`shutdown_center` 代码、无关机动画播放器、3A6000 未点亮，文中均按未实现标注。新增概念稿 `assets/ui/concepts/shutdown-ritual-concepts.png`（左 A 双印章、右 B 朱批/结界），标注为 AI 概念图、非 ArkUI 实装。`README` 与 `24` 第 7 节同步登记；未改 ArkUI、未新增 SA、未上机验证。
- **纯磁贴意图流桌面实施细化（2026-12-12）**：新增 `32-纯磁贴意图流桌面.md`，把“无任务栏、全屏磁贴、边缘手势、灵枢悬浮”收敛为可执行规则：意图流是有界优先队列（1080p ≤8 块、2K ≤12 块），待审批置顶、同任务单卡、完成 8 秒收拢、瞬时奏报 5–8 秒收拢；明确“全屏是画布不是必须铺满”。裁决四个冲突：`通政控制中心` 是混名（左缘=通政司、顶部=少府）、全底边上滑不能抢九皋阁（底部中央/`Space` 才是简书）、`Live Tiles` 是 `18` 禁止的产品商标词（统一状态磁贴/任务卡/信息磁贴）、`仲谋` 不作为用户可见任务标题（用任务/灵台，诊断页才显示）。灵枢保持右下角玉簪 + 2D/2.5D，不做实时 3D；普通预警改琥珀呼吸 ≤3 次，红色只留给知止。新增概念稿 `assets/ui/concepts/pure-tile-intent-desktop.png`，标注为 AI 概念图、非 ArkUI 实装。`README` 与 `24` 顶部同步登记；未改 ArkUI 原型、未新增 SA、未上机测帧率。
- **安装与工具部署路线（2026-12-12）**：新增 `31-安装与工具部署路线.md`，把“开发者刷机 / Live ISO 图形安装 / A/B OTA”三阶段补成 **阶段 0 主机侧打包与回刷验证 → 阶段 1 真机刷写 → 阶段 2 Live 安装器 → 阶段 3 OTA/Recovery**；定义 `.syos` 部署包（tar+zstd、manifest、SHA256、ed25519 签名、partition.json、缺件显式标记），`flash_shuyuan.sh` 默认 dry-run、`--apply --erase-disk` 双确认、型号/序列号/容量三重校验、拒绝已挂载盘与分区设备；明确当前 7 分区无 Recovery/A/B、`updater.img` 未接入、3A6000 未点亮、Live GUI/输入/音频未就绪。PXE 只作可选增强，Live ISO 需独立内核/initramfs/squashfs/安装器后端，A/B 必须从现在预留分区。`README` 索引同步登记；未实现脚本、未刷机、未修改分区。
- **开机动画《太极演道》分镜与三轨裁决（2026-12-12）**：新增 `30-开机动画太极演道分镜.md`，把用户 brief 拆成 **A 48 秒 16:9 概念片 / B 48 帧 720×720 真机 `bootpic` / C ArkUI 桌面首启 overlay** 三轨；给出五阶段时间轴、日志文案、BGM 节拍、灵枢玄青鎏金女官设定与知止红眼边界。明确当前 `bootpic` 只有有限 PNG 序列、30/60fps、短边正方形、末帧保持、无文字/音频；显性太极/阴阳鱼、八卦卦象、红色古印与 `DESIGN.md 0.8` 冻结基线正面冲突，概念片可例外、生产版需 A3 抽象收束或先改基线。新增概念资产 `assets/brand/bootanimation/concept/taiji-storyboard-concept.png`、`assets/brand/assistant/lingzhu-concept-sheet.png`、`assets/brand/assistant/lingzhu-zhizhi-red-eye.png` 与 `assets/brand/assistant/README.md`，均标注为概念稿。`README` 索引与 `assets/brand/bootanimation/README.md` 顶部同步登记；未新增序列帧、未替换 `bootpic.zip`、未上机验证。
> **资料口径（2026-12-11）**：本节按时间倒序；同日早先条目中的“未编译 / 未上机 / 待核 / 五模块 / 12 项 / `afc42...` / 四个依赖 / 1 FAIL”均为当时过程快照，已被“gsgpu 测试内核与六模块重编”条取代。仓库当前口径以该条与 `29-LG110-gsgpu静态预研.md` 第 7 节为准。

- **信息磁贴四类扩展与 TileFeed mock（2026-12-11）**：`prototypes/tile-feed-test` 新增 `entry/src/main/ets/feed/TileFeed.ets`，落地 `TileFeed` 契约（`getSnapshot/subscribe/setPriority/pause/resume/ack`）与 `MockTileFeed`：统一 500ms tick 多路复用四个快照，简报 6 秒/页最多 3 页、任务日志 2.2 秒/条保留 40 条、天象 5 秒低频、能力静态；`revision` 单调递增。`Index.ets` 增加天象、能力两块磁贴，宽屏左列改为“2×1 奏报 → 天象+能力 → 2×2 日志”，滚动预算显式标为 2/2；**奏报、任务、天象三块均改为 `MockTileFeed` 的 `getSnapshot/subscribe` 驱动，页面不再维护分页/日志定时器**；能力磁贴按设计只取一次快照，保持静态。2×1 分页到 3/3 停住；减少动态效果统一显示 `PAUSED`；重置后三个 Toggle 改为 `$$` 双向绑定，修复“状态已重置但开关视觉仍开着”。2in1 实测：1/3→3/3 后等待 7 秒仍停住；暂停、上翻、断流（含日志 `STALE`）、减少动态、重置开关同步均通过；`assembleHap` 33 tasks 成功。README 与 `screenshots/2in1-19` 至 `25` 同步。
- **信息磁贴 2in1 桌面验证（2026-12-11）**：`prototypes/tile-feed-test` 从手机端迁到 HarmonyOS 7.0.1 x86 2in1 模拟器 `MateBook Pro`（3120×2080、304 dpi）。`Index.ets` 增加根 `Stack` 宽度监听，`>=760vp` 切双栏：左列 2:1 放 2×1/2×2 磁贴，右列 1:1 放交互开关，内容 `maxWidth 1360vp` 居中；`module.json5` 恢复 `2in1`。`EntryAbility` 在 2in1 上调用 `mainWindow.maximize()`，手机保留全屏/隐藏系统栏分支。2in1 全屏实测通过 LIVE 分页与日志追加、PAUSED、上翻冻结/回到最新、STALE 与减少动态；`assembleHap` 33 tasks 成功，仍有两条系统栏 API 的 2in1 编译警告。手机端不再是本轮验收环境，2in1 为主验证口径。README 与 `screenshots/2in1-*.jpeg` 同步。
- **信息磁贴裁决与 TileFeed 契约（2026-12-11）**：`24` 第 3 节新增 3.1：磁贴是信息窗口，但“信息窗口”只是容器隐喻，不新增第五类；任务/天象/能力/临时奏报四类语义不变；信息型内容默认分页、不跑马灯，必须有锚点/流/凭证三层，并给出 `LIVE/STALE/PAUSED/ERROR` 与 3A6000 频率预算。`18` 第 5.1 节补 `TileFeed` 契约（snapshot/subscribe/priority/pause/resume/ack），明确不新增 SA、统一多路复用、单调 revision、250–500ms 合并、离屏暂停与权限约束。新增 ArkUI 最小原型 `prototypes/tile-feed-test`：深色页同时放 2×1 常驻奏报流与 2×2 任务日志尾部，mock 分页 6 秒/页、日志 2.2 秒追加、上翻冻结与回到最新、暂停/减少动态/强制断流三开关；`assembleHap` 编译成功并在 Mate 90 Pro 模拟器安装启动。当前只为交互验收，未接 `TileFeed` 或真实通政/灵台数据。
- **gsgpu 测试内核与六模块重编（2026-12-11）**：在 `OBJ-7a2000-boot` 上以 `ARCH=loongarch` 重配并编出测试内核 `vmlinux-gsgpu-test.efi`（28,587,008 B、PE32+、`#3 SMP Fri Dec 11 14:10:24 CST 2026`、SHA256 `29e24046...636c`）：关 `CONFIG_DRM_LOONGSON`，`CONFIG_DRM_AMDGPU=m` 带起 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM_HELPER`，`CONFIG_DRM_AMDGPU_USERPTR=y` 带起 `HMM_MIRROR`，保留 `FB_EFI`。发现并修正两个构建阻断：关 `lsdc` 后 `DRM_TTM` 从 `=y` 变 `=m`，必须补 `ttm.ko`；`gsgpu_hmm.c` 在 `HMM_MIRROR` 关闭时与头文件 `static inline` 重定义冲突。`gsgpu.ko` 已对新内核重编，`depends=drm_ttm_helper,gpu-sched,drm_buddy,ttm,regmap-i2c`；门禁 PASS（0 FAIL, 0 WARN）。`scripts/loongarch/gsgpu-test.config` 已用 P0 `kernel.config` + `olddefconfig` 实测复现 11 个关键项。生成 `efi-gsgpu-test.img`（替换 `/vmlinux.efi`）与 `system-gsgpu-test.img`（注入六模块，SHA256 `eccc3864...cb04`；`e2fsck` 干净，539 inodes/84817 blocks）；`unload-gsgpu.sh` 已改为按 `modules.load` 严格反序卸载，含 `ttm`，并重新注入镜像；`SHA256SUMS` 17 项全 OK。另建 `flash-test/` 硬链接刷机目录，按 P0 `flash.sh` 的 `name.img` 约定放好 `efi.img`/`ramdisk.img`/`system.img`/`vendor.img`/`userdata.img` 与测试 `vmlinux.efi`，不额外占空间。仅完成编译/镜像/门禁，未 `insmod`、未 probe、未真机启动；QEMU `-kernel` 直载未进入内核，直挂 EFI 镜像时 GRUB 因镜像无分区表停在 `grub rescue>`（`no such partition`），均不作为引导证据。
- **gsgpu 上机前模块包（2026-12-11，过程快照）**：新增本地包 `release/gsgpu-prep-20261211/`，含 `modules/gsgpu.ko`（36 MB，debug_info）与 `drm_buddy.ko`/`gpu-sched.ko`/`drm_ttm_helper.ko`/`regmap-i2c.ko` 四个依赖，共 39 MB；`modules.load` 固定顺序 `drm_buddy → gpu-sched → drm_ttm_helper → regmap-i2c → gsgpu`；`load-gsgpu.sh` 按序 `insmod`、已加载跳过、失败即停并抓 dmesg，`unload-gsgpu.sh` 反序卸载；`check-gsgpu-module.sh` 主机门禁；`SHA256SUMS` 含包内 11 个文件与系统镜像共 12 项全 OK。用“实编 .config 复制件 + 关 DRM_LOONGSON”跑门禁为 PASS；用 mock insmod 验证实际顺序正确。未在真机 insmod/probe；P0 `kernel.config` 仍不满足，必须先用 `gsgpu-test.config` 做测试内核。
- **gsgpu 系统镜像注入（2026-12-11，过程快照）**：把 P0 `system.img` 复制为 `release/gsgpu-prep-20261211/system-gsgpu-test.img`（1.5 GB），用 `debugfs -w` 在 `/system/lib/modules/gsgpu/` 注入五个 `.ko`、`modules.load`、`load-gsgpu.sh`、`unload-gsgpu.sh`；`.ko`/`modules.load` 0644，脚本 0755；目录与文件均设 `security.selinux=u:object_r:system_lib_file:s0`。注入后 `e2fsck -fn` 干净（538 inodes、83902/393215 blocks），八个文件 dump 后哈希与包内源文件一致；新镜像 SHA256 `afc42ea502de38d881926b6bcc9329e64a5510021036e7f0586c979454d86e51`。**没有加 init 自动加载 cfg**：镜像启动不会自动 `insmod`，需串口 shell 手动执行 `sh /system/lib/modules/gsgpu/load-gsgpu.sh`；原 P0 `system.img` 未修改。该镜像只解决“模块随系统镜像到位”，P0 内核仍缺 `DRM_SCHED`/`DRM_BUDDY` 且 `DRM_LOONGSON=y`，必须配测试内核才能 probe。
- **gsgpu 模块门禁与测试配置（2026-12-11）**：新增只读门禁 `scripts/loongarch/check-gsgpu-module.sh`，检查 ELF 架构、`vermagic`、`depends` 对应的 `CONFIG_*`、`CONFIG_DRM_LOONGSON` 是否关闭、`CONFIG_FB_EFI` 回退。实跑 P0 `kernel.config` 为 **3 FAIL**（`gpu-sched` 缺 `CONFIG_DRM_SCHED`、`drm_buddy` 缺 `CONFIG_DRM_BUDDY`、`CONFIG_DRM_LOONGSON=y` 仍开），实编 O 树 `.config` 为 **1 FAIL**（依赖全过，但 `DRM_LOONGSON=y` 仍开）。新增 `scripts/loongarch/gsgpu-test.config`：关 `DRM_LOONGSON`，用 `CONFIG_DRM_AMDGPU=m` 作为 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM_HELPER` 三个隐藏符号的 select 载体，保留 `FB_EFI`，仅用于实验室测试内核，不进入 P0。
- **gsgpu 6.6.76 实编通过（2026-12-11）**：用本机 WSL 的现成完整构建树 `/root/oh/out/kernel/OBJ-7a2000/linux-6.6`（`kernel.release=6.6.76`、`Module.symvers` 1.4 MB）和 LoongArch GCC 14.1.0，对 `lg110-open-gpu/src/kernel/tree-stride2` 完整重编 `gsgpu.ko` 成功：日志 68 行，**0 warning / 0 error**，产物 36 MB（含 debug_info），`vermagic=6.6.76 SMP mod_unload modversions LOONGARCH 64BIT`，`depends=drm_ttm_helper,gpu-sched,drm_buddy,regmap-i2c`，`Module.symvers` 导出 `loongson_dc_pdev`。为补 WSL 不完整源码树，新增 `fs/proc/memory_security/Kconfig` stub、复制 `gsgpu_trace.h` 到源码树与 O 树、复制 `gsgpu_drm.h`/`drm.h`/`drm_mode.h` 到 `OBJ-7a2000/include/drm`。**但发现配置漂移**：实编 O 树有 `CONFIG_DRM_AMDGPU=m`，因此带起 `CONFIG_DRM_SCHED=m`/`CONFIG_DRM_BUDDY=m`；P0 发布 `kernel.config` 是 `# CONFIG_DRM_AMDGPU is not set`，缺这两个依赖，且 `system.img`/`vendor.img` 根下无 `/lib/modules`。所以这次产物不能直接 `insmod` 到 P0 内核；A 上机需另做测试内核（关 `CONFIG_DRM_LOONGSON`，用 AMDGPU 作 select 载体，留 `CONFIG_FB_EFI` 回退）。**只证明能编，不证明能 `insmod`/probe/出图**。
- **B 路线代码级复核（2026-12-11）**：补 `29-LG110-gsgpu静态预研.md` 第 2.4/2.5 节。全树统计 `adev->dc` 113 处、`loongson_dc` 47 处、`gsgpu_dc_` 404 处；`gsgpu_device_init()` 无条件解引用 `loongson_dc_pdev` 并用 7A36 revision 判芯片、映射 7A36 BAR0、注册 `vga_client`，`gsgpu_irq.c` 无 7A36 直接 `ENODEV`，`gsgpu_pm.c`/`gsgpu_backlight.c` 直接读 `adev->dc->vbios`。结论：B 不是“限时 spike”，而是 render-only 再端口（去掉 `DRIVER_MODESET`/KMS/DC IP/DC IRQ/背光，用 7A25 revision 与硬编码资源替代），按 2–4 周估。另核对 HDF Display：`DrmDevice::Create()` 写死 `drmOpen("loongson")`，A 路线需改 `"gsgpu"`；`DrmAllocator`/`display_gralloc_gbm` 写死 `/dev/dri/card0`；HDF 用通用 `drmMode*` 原子接口，`OUT_FENCE_PTR` 由 DRM 核心在 `DRIVER_ATOMIC` 下创建，`gsgpu_dc_atomic_commit_tail()` 会发 vblank event，结构上可对接但未运行验证。官方 LoongGPU 1.0.2 lnd25.1 已写支持 6.6.52；C 仍只作 Linux 侧对照，不作为 OpenHarmony musl 用户态主线。当轮未编译；随后完成 6.6.76 实编，见上条。
- **LG110 / gsgpu 静态预研（2026-12-11）**：新增 `29-LG110-gsgpu静态预研.md`。只读核对 `leesin872/lg110-open-gpu` 公开导出：其 `src/kernel/tree-stride2/Makefile` 明确为 **DC-enabled (route C)**，3D-only 变体在内部 `runs/scratch/` 未导出；`gsgpu_drv.c` 同时注册 7A25 GPU 的 KMS driver 与 7A36 DC 的 `gsgpu-dc` driver，`loongson_dc_pdev` 与 KMS 生命周期耦合。因此公开 `gsgpu` 不是“GPU-only 模块”，不能与当前 `CONFIG_DRM_LOONGSON=y` 的 `lsdc` 直接共存；路线重排为 A 全栈 gsgpu、B 3D-only gsgpu + lsdc、C 厂商 loonggpu + lsdc，并给出 S0–S4 门禁。只读核对当前 6.6.76 发布包：`pwm_apply_might_sleep`、`drm_aperture_remove_conflicting_pci_framebuffers`、`drm_dev_alloc`、`ttm_bo_init_validate` 均已导出，`CONFIG_DRM_TTM=y`、`CONFIG_DMA_SHARED_BUFFER=y`、`CONFIG_MODULE_SIG_FORCE` 未开；但 `CONFIG_DRM_LOONGSON=y` 与 gsgpu 的 7A36 绑定冲突，且 6.6.76 未实际编译。未修改内核配置、未编译、未上机。
- **UI 命名裁决（2026-12-11）**：`01` 新增第 5 节“产品/UI 命名分层”，写死 `通政`=底层消息总线、`通政司`=UI 通知/奏报流、`少府`=顶部下滑快捷控制、`灵枢`=人格、`纳言`=ASR/TTS/意图转译、`仲谋`=模型/Agent 引擎；`24` 同步手势地图（顶部→少府、左缘→通政司、`Super`→问天），六司设置页的“通政司”改为“少府司”，并记录“知止/敬止”“九皋/九皋阁”“太仓/太仓司”“简书/简书输入”的边界。代码与 SA 标识未改。
- **命名落地三件套（2026-12-11）**：`01` 新增第 5.3 节“四层定义表”，把 21 个产品 / UI 名的 `display_name`、`engineering`、代码落点、建议 API、日志双拼标签与实现状态一次写死，并定四条硬规则（中文不入标识、UI 不直连工程名、日志必须 `[中文/engineering]`、先登记再上线）。`24` 新增第 2.1 节“屏幕导航地图（冻结）”，以 1920×1080 SVG 冻结上/下/左/右/中心方位与十类入口；PNG 预览、源文件和重导说明落在 `assets/ui/`。新增 `28-灵枢交互与唤醒词基线.md`：冻结主唤醒词“灵枢”、首启第一句“主君，灵枢听令。今日政务（任务）与奏报（通知）已呈上。”、对话树、意图路由、十条例行验收与安全红线。`README` 文档索引同步登记。此条只落文档、视觉与交互基线，不改五层 SA 目录、进程名、SA ID、SELinux 域或已有镜像路径。
- **3A6000 首刷前系统预检（2026-12-11）**：只读核对发布包 `SHA256SUMS` 全部 OK；`check-3a6000-flash-tool.sh`、`check-3a6000-p0-image.sh`、`check-3a6000-efi-release.sh` 均 PASS，后者只 WARN 缺 `sys_prod.img`/`chip_prod.img`。把修补后的 `flash_tool/` 与 `efi-7a2000-nvme.img` 的 `efi.img` 别名补进 `release/7a2000-stage1-boot-20261209/`；两个 EFI 镜像的 `grub.cfg` 均加入 `set default=0` / `set timeout=3`，消除首启无限等待回车，并把 `efi.img` 纳入 `SHA256SUMS`。预检发现：WSL 缺 `jq`/`fdisk`/`partprobe`/`sgdisk` 且看不到主机 NVMe/USB，禁止在 WSL 刷；当前 `H:` U 盘为 KAIHONGOS_L/FAT32、脏位置位，需先 `chkdsk H: /f` 或换盘；主机有 `COM1`、未见 USB 串口适配器；主机未看到 Ti600 目标盘。未执行分区/格式化/dd/刷盘。
- **上电前最终清单（2026-12-11）**：`25` 新增 9.4 节，把物理、固件、串口、工具、镜像五道防线与上电判读顺序写死，并纠正四条过期口径：GRUB 已 `timeout=3`，不需要按回车；当前 `flash.sh` 已写 EF00，只有实测 p1 不是 EF00 才手工补；`fstab.ls3a5000` 的 p4/p5 是注释，`sys_prod`/`chip_prod` 缺失暂按可观察空分区处理，不是已证实的硬阻断；BIOS 串口重定向先用于确认固件输出，Linux 下冲突再关。明确 `vmlinux.efi` 目前只有 QEMU 到 `Run /init` 的证据，真机 UEFI/NVMe 仍未验证。
- **3A6000 刷机脚本修补（2026-12-11）**：新增 `scripts/loongarch/patch-3a6000-flash-tool.py`，幂等修补 `vendor/loongson/ls3a5000/tools/flash_tool/flash.sh` 的两个首启级缺陷：`partition_device()` 现在每建一个分区就执行 `fdisk t <num> <type>` 写入 GPT 类型码（p1 才会是 EF00 ESP），`write_images_to_device()` 改为每轮先自增 `part_num` 再算 `part_dev`，`-p` 跳过分区不再错位；`REQUIRED_TOOLS` 补 `partprobe`/`blockdev`，配置类型码增加四位十六进制校验。新增只读门禁 `scripts/loongarch/check-3a6000-flash-tool.sh`，正反样例均验证：修补后 PASS，旧脚本 4 项 FAIL。`00-prepare-env.sh` 补 `jq`/`fdisk`/`util-linux`/`parted`/`dosfstools`/`e2fsprogs`。已在 `/root/oh` 应用补丁（备份 `flash.sh.bak.shuyuan.20261211-002126`），`bash -n` 通过；未执行任何分区/格式化/刷盘。
- **3A6000 P0 镜像载荷门禁（2026-12-11）**：新增 `scripts/loongarch/check-3a6000-p0-image.sh`，只读检查 `out/ls3a5000/packages/phone/images` 的 `init`、`sa_main`、`shuyuan_status`、五层 service cfg、vendor `fstab.ls3a5000`，并解析 `shuyuan_status` 的全部 `NEEDED` 库（含 `chipset-pub-sdk`）。对现有镜像实跑 PASS：10 个依赖全部可解析，说明“5/5 ready”所需载荷在镜像里已经齐全；仍未证明真机可启动。

- **P0 口径切割与门禁补强（2026-12-10）**：开机动画代码级验证冻结为 **P2**，不重建带 `graphic_2d` 的 QEMU 镜像；P0 真机只认串口/HDMI 文本控制台，判据改为 `EFI stub` + `Linux version 6.6.76` + `Run /init` + NVMe 挂载 + `shuyuan_status` 输出 `5/5 ready`，不要求桌面、Logo、开机动画。新增 `scripts/loongarch/check-bootpic.sh`（拦截 132 B Git LFS 指针、校验真实 ZIP 与 `FrameRate=30/60`）并接入 `01-sync-source.sh`；新增 `scripts/loongarch/check-image-selinux.sh`（检查 `--file_context`、`mkextimage.py -S`、镜像内 `init_exec`/`samain_exec`/`vendor_etc_file`，vendor fstab 按实际文件名逐个验），`enable-image-file-contexts.sh` 同步改为只认有效参数并指向该门禁。`19` 新增第 1.1 节 P0 判据，`25` 第 9.3 节、`05` 阶段零、`06` R19、`DESIGN` 第 6 节同步。现有源码审计结论不变：`-S` 根因是 system/vendor 镜像配置漏 `--file_context`，不是 `e2fsdroid` 或策略本身。
  真实树复验（同日）：`/root/oh` 的 `bootpic.zip` 执行 `git lfs pull` 后从 132 B 指针变为 1,363,678 B 真实 ZIP（`FrameRate=30`），`check-bootpic.sh` PASS；`check-image-selinux.sh` 对 `out/qemu-loongarch64-linux` 与 `out/ls3a5000` 两套镜像实跑均 PASS，QEMU 的 vendor 实际路径是 `/etc/fstab.qemu.loongarch64.linux`，3A6000 是 `/etc/fstab.ls3a5000`。首版门禁误把 `/etc/fstab` 当固定路径，已修正为优先查硬件专用名、找不到再扫 `/etc/fstab*`。

- **主标 A3 定稿（2026-12-10）**：在 DevEco Studio 26.0.1 + HarmonyOS 7.0.1 x86 模拟器（Mate 90 Pro，1280×2832、560 dpi）建 `prototypes/logo-size-test/` ArkUI 全屏深底页面，按 16/24/32 vp 实测 A3（128 线宽）与 A（140 线宽）。A3 24/32 vp 边缘干净、S 缝不糊；A3 16 vp 接近下限，16 vp 改用 A；24 vp 磁贴背景印记 `opacity 0.6` 不抢时间文字。正式资产落地为 `assets/brand/logo/shuyuan-logo-primary*`（主标 SVG/深底/浅底/透明底/1024/16/24/32），`shuyuan-logo-primary-optical-16.svg` 为 16 vp 光学字重；A3 为唯一主标，A 不再并列，B/C 淘汰。验收截图 `arkui-size-test-20261210.jpeg`、`arkui-tile-test-20261210.jpeg`。`DESIGN.md` 升到 `0.8`，`assets/brand/logo/README.md` 重写。单位边界：ArkUI 用 vp，16/24/32 vp 在 560 dpi 下为 56/84/112 物理像素，本次不是 16 个物理像素的极限测试。

- **3A6000 首启复核（2026-12-10）**：用 QEMU 8.1.5 + LoongArch EDK2 实际加载 `release/7a2000-stage1-boot-20261209/vmlinux.efi`，串口走到 `EFI stub`、`Linux version 6.6.76`、`Run /init` 与 OpenHarmony init 第一阶段；测试盘缺少 `nvme0n1p2/p3/p7`，init 挂载 `/usr` 失败后 `Failed to exec "/bin/init"`。结论：`vmlinux.efi` 本身可引导，当前真机风险转向 UEFI 加载、NVMe 枚举、p1 的 EF00/ESP 类型与 p2/p3/p7 写入。新增只读检查脚本 `scripts/loongarch/check-3a6000-efi-release.sh`，并在 `25-3A6000硬件配置与刷机基线.md` 第 12–14 节、`23-7a2000-Stage1内核验证.md` 第 3.1 节记录证据、`flash.sh` 的 GPT 类型码缺失与 `-p` 分区号错位、以及真机首启顺序。QEMU 原始日志归档为 `release/7a2000-stage1-boot-20261209/qemu-efi-boot-20261210.log`。

- **首启预检补强（2026-12-10）**：检查脚本增加 `CONFIG_EFI_PARTITION`、`CONFIG_BLK_DEV_NVME`、`CONFIG_NVME_CORE`、`CONFIG_EXT4_FS`、`CONFIG_DEVTMPFS`、`CONFIG_FB_EFI`、`CONFIG_DRM_LOONGSON` 逐项核对；`25` 增补第 12.2 节与第 13.4 节，记录 `ls3a5000` 用户态在 NVMe 机器上仍会执行 SDHCI 符号链接、`mmcblk` chown 和 `ispserver` 启动，且 `fstab.ls3a5000` 挂载项全为注释，`/usr` `/vendor` `/data` 实际依赖 GRUB 的 `ohos.required_mount.*`。`06` 新增 R20/R21。真机仍未上电，以上均为镜像/源码级事实。

- 开机动画工程规范按目标 OpenHarmony 源码校正：退出信号明确为 `bootevent.boot.completed`（`CheckExitAnimation()` 读取，init 在所有 bootevent 触发后写入），删除“SAMgr 直接发 ready / 依赖 hilog 退出”的旧口径；明确不推荐五层 SA 手写 `bootevent.boot.completed`，应登记 `bootevent.shuyuan.*.ready` 交 init 裁决。同时核对出当前树使用 `/system/etc/graphic/bootpic.zip` + `config.json`，不使用 `bootanimation.zip`/`desc.txt`；当前 `bootpic` 播放器为一次性播放、仅接受 30/60fps、按屏幕短边正方形绘制；真死循环不会按五层就绪退出，默认 60 秒的 `StopBootAnimation()` 会把 boot complete 拖到硬停之后（只有停止任务失效才会永久等待）。`assets/brand/bootanimation/README.md` 重写，`DESIGN.md` 升到 `0.7`（第 6.1–6.4/10 节同步）；QEMU 静态帧验证预案与先决条件已写入，当前未执行。
- 主标二次冻结与抽象重构：太极芯片全量移至 `assets/brand/archive/logo/taiji-chip/`，取消天象磁贴、灵枢玉簪、开机终局、终端水印等所有接入；`DESIGN.md` 升到 `0.6`；新增 `assets/brand/logo/` 的 A/A3/B/C 四版几何矢量候选，A3（负空间方环，128 线宽 + 柔和 S）为主推候选，附 16/24/32px 尺寸测试、深底/浅底单色测试与 24px 天象磁贴预览。A3 在 16px 预览中仍可辨但接近下限，真实 ArkUI 光栅化未测；B（三叶结）/C（回形）不进入主标 shortlist。当前未定稿，不接 ArkUI/开机动画。
- 视觉转向：冻结中式印章方向，四张印章资产移至 `assets/brand/archive/seal/`，不再用于开机、知止、审批按钮、设置水印或桌面图标；`DESIGN.md` 升到 `0.5`，新增第 8 节“知止结界”（压暗 + 边缘收拢 + 细线框选项，默认焦点在止），把“深色单色、细线科幻、去符号化”写成约束。太极芯片标先降级为过渡标（后于同日二次冻结，见首条）；最终主标方向改为“光丝太极势”，当前未定稿。
- 方案三 16:9 母版定稿：选定 `shuyuan-holo-sphere-16x9.png` 作为最终桌面母版，理由是光丝交织深度、内部幽蓝微光和左侧负空间更适合大任务磁贴/天象磁贴；`shuyuan-holo-sphere-16x9-ui.png` 仅作 UI 压暗底图。
- 新增 `bootanimation/README.md` 与 1280×720 静态基准帧：把 `bootanimation.zip`/`desc.txt`/序列帧格式、30–60 帧、1280×720、15–20fps、五层 SA ready 信号、底部 hilog、异常兜底写成工程约束；明确当前没有序列帧、没有 zip、没有替换 QEMU，不能把基准帧写成“已替换开机动画”。`DESIGN.md` 升到 `0.4`。
- 品牌视觉补主 Logo：新增 `DESIGN.md` 第 1.1 节“太极芯片（主 Logo）”，落地 24/32/64/128/512/1024 尺寸与 24px 磁贴预览；矢量母版 `assets/brand/logo/shuyuan-logo-taiji-chip.svg`，透明底/白色线框版同步；明确 UI 必须用 SVG 渲染，禁止把 1024 栅格缩到 24px。单引脚过多的圆形稿与方形芯片稿在 24px 下识别失败，已归档到 `logo/concepts/`。（后于 2026-12-10 降级为过渡标、同日二次冻结；现位于 `assets/brand/archive/logo/taiji-chip/`。）
- 品牌视觉补权力符号：新增 `DESIGN.md` 第 8 节“中式印章（权力与规矩）”，落地方案二的四版选型稿——青玉简版、青玉精工版、朱砂印章、玄铁印章；明确只在开机定帧、知止拦截、审批回执、律历台水印四个权力时刻出现，汉字由后期授权字体排版，禁止 AI 生成伪汉字。（该方向已于 2026-12-10 冻结，见首条。）
- 新增根目录 `DESIGN.md` 与 `assets/brand/`：落地方案三“全息光丝球”品牌视觉，包含 16:9 壁纸母版、UI 压暗版、9:16 竖屏海报、1:1 方形徽记，以及无状态栏磁贴桌面的 32%–38% 黑遮罩、5% 视差、算力呼吸接口与 QEMU/开机视觉边界。
- 新增根目录 `WHITEPAPER.md`（`0.2-draft`，2026-12-10）：把“无闭环，不动作”写成白皮书核心章节，纳入五条闭环、令终任务账本、资源账本、QEMU/主机测试证据与未闭环边界；README 文档索引同步登记。该文件是对 2026-12-10 用户提出的“建议写进白皮书/设计文档的条约”的正式落稿。
- 新增 `src/foundation/shuyuan/lingzhong/closure/` P0 任务闭环状态机：`TaskState` 枚举、转移表、`expectedVersion` CAS、终态幂等/不可覆盖、`UNKNOWN` 对账截止时间与终态证据校验；主机测试 67/67 PASS。`lingzhong_service` 已接 core 代码：旧 `AttachTask/FinishTask` 通过 `Attach/CompleteLegacy` 兼容；新增 `TransitionTask`/`GetTaskVersion` IPC 6/7，方法下沉到 `LingzhongServiceStub` 以避免改变 `ILingzhongService` vtable。OHOS x86_64 与 LoongArch64 构建树均编译并链接通过；QEMU x86_64 `system_O.img` 中旧全链路 demo 与新增 raw IPC 闭环客户端均 exit 0，客户端推进到 version=6 并验证回读、CAS 冲突与幂等。该条为早期状态；WAL/TTL/对账/死信已由下条补齐。
- 令终闭环 P1：`TaskLedger` 增加追加式 WAL（FNV-1a 校验、`fsync`、失败回滚、启动重放）、`deadlineEpoch`/`SetDeadline`、`ExpireOverdue`、`ReconcileUnknown`、`ListDeadLetters`；服务打开 `/data/shuyuan/closure.wal`，启动 TTL 扫描线程，新增 IPC 8 `SET_TASK_DEADLINE` 与 typed 代理方法。主机测试 102/102。QEMU `system_Q` 同一 userdata 启动两次，demo/raw/typed 两轮均 exit 0；typed 验证 1 秒 TTL 自动 `expired`、UNKNOWN 对账自动 `failed`，固定探针任务从 WAL 读回 `version=4 / executing`。运行中发现灵台 `taskSeq_` 重启归零导致 taskId 撞 WAL，已改为时间戳+pid+序号。
- 令终闭环 P1.1（2026-12-10，`bdd1fd7`）：新增 `Closure::ResourceLedger` 与 `shuyuan_resource_ledger.{h,cpp}`，按 `taskId + resourceId` 累加登记，支持部分释放、全量释放、超量冲突和格式固定回执；`LingzhongService` 接入 `AcquireResource/ReleaseResource/GetResourceUnits`，IPC 9/10/11 与 `LingzhongClosureProxy` 暴露；任务进入终态、TTL 过期或 `UNKNOWN` 对账超时时自动 `ReleaseAll`，`OnStop` 清空进程内账本；终态后的新租约请求被拒绝。主机测试扩到 **123/123 PASS**；x86_64 与 LoongArch64 构建通过；QEMU `system_S.img` 三条测试均 exit 0，typed 客户端验证借 16 单位 `gpu-mem` 后终态余额归零、TTL 任务显式释放 4 单位 `cpu-core` 后回执非空且余额归零、持有 8 单位 `gpu-mem` 的 TTL 任务到期后余额归零。资源账本仍无 WAL，重启归零是明确边界。
- 新增 `tools/shuyuan_demo_client/closure_test_client.cpp` 与 `shuyuan_closure_client` 目标：只走 `IRemoteObject::SendRequest`，不链接新版接口库，专测令终 IPC 6/7；登记进同目录 `bundle.json` 的 `sub_component`。运行验证还确认一条部署约束：灵台/令终接口库必须与客户端同批构建、同批部署，旧 `liblingtai_interfaces.z.so` 配新 demo 会在 `GetBootStatus` 崩溃。
- 新增 `LingzhongClosureProxy`（`interfaces/innerkits/include/lingzhong_closure_proxy.h`）与 `shuyuan_closure_typed_client`：旧接口仍走 `LingzhongServiceProxy`，新 IPC 6/7 走独立类型化代理，不改变 `ILingzhongService` vtable。QEMU `system_P.img` 中 demo、raw 客户端、typed 客户端三者均 exit 0。
- 新增 `27-全链路闭环工程约束.md`：把“无闭环，不动作”写成可验收约束，定义统一任务状态机（含 `UNKNOWN` 对账）、五条闭环链路、C++ 硬约束、现状差距与 14 条验收用例；`08` 设计红线、`02` 生命周期说明与 README 索引同步引用。当前 `lingzhong` 已从内存字符串状态升级为 `TaskLedger` 状态机并跑通 QEMU，但持久化、TTL、对账器仍未落地。
- 真机内核路线从 5.10 切到 6.6：证据是 `kernel/linux/patches/linux-6.6/ls3a5000_patch/hdf.patch` 的 `hid.h` hunk 与 6.6 源码逐行一致，而 5.10 的补丁/defconfig/源码三者已漂移。新增 `scripts/loongarch/make-6.6-board-defconfig.sh`（用源码自带 `loongson3_defconfig` 生成板级配置，不是占位）。
- 新增 `scripts/loongarch/fix-6.6-source-build.sh`：修 manifest 固定 6.6 源码树自身的编译错误——`page-flags.h` 的 `PAGEFLAG_FALSE(XPM*)` 少一个参数、`mmflags.h` 用 `IF_HAVE_PG_ARCH_X` 展开只在 `CONFIG_SECURITY_XPM` 下定义的 `PG_xpm_*`、`kvm/exit.c` 的 `KVM_FEATURE_IPI` 应为 `KVM_FEATURE_PV_IPI`；另加 `make-efi-image.sh` 的 `mkfs.vfat` → `mtools/mformat` 回退。各处均改前备份。
- 6.6 板级构建环境补齐：`pahole`（dwarves）用于 BTF、`hexdump`（bsdmainutils）用于 zboot、`mtools` 的 `mformat` 用于 `efi.img`（宿主无 `mkfs.vfat`）。
- **`ls3a5000_min` 全量构建通过**（2026-12-03 09:05，`Cost Time: 0:31:52`）：产出 `system.img` 1.5 GB、`vendor.img` 256 MB、`userdata.img` 1.4 GB、`updater.img` 11 MB、`ramdisk.img` 2.7 MB、`eng_system.img` 12 MB、`vmlinux.efi` 38 MB、`efi.img` 64 MB。镜像内核对到五层 SA 库、`shuyuan_status`/`shuyuan_demo_client`、`shuyuan_boot.cfg`/`shuyuan_token_init.cfg`、SELinux `policy.31`（503,220 B）。真机刷入与启动验收尚未发生。
- P1 专用日志类型落地：新增 `shuyuan_log.te`（`shuyuan_log_dir` / `shuyuan_log_file`，挂 `file_attr, data_file_attr`），init 在 `samgr.ready` 后 `mkdir /data/shuyuan 0775 root root` + `restorecon`；`shuyuan_client` 只在该目录内创建/追加日志，`ioctl` 用 `allowxperm ... { 0x5413 }` 收敛；`file_contexts` 增两条标签。
- P1 enforcing 验收（`loong-smoke.dWboGu`）：`load_policy success`、三客户端 `exit 0`、新增类型 AVC 0；userdata 读回 `/shuyuan/status.log` 内容 `ts=1796248746 rc=0 present=5 ready=5`。总 AVC 46 条均为基线服务域既有噪声。
- `guard.log` 未生成：guard 以 UID 2000 运行，`/data/shuyuan` 为 `root:root 0775`，DAC 拒绝写；日志写失败按设计不影响退出码，P1 落盘证据由 root 身份的 `status` 提供。
- 新增 `19-3A6000真机迁移准备.md`：核对当前基线（manifest `cb20890`）只有 `ls3a5000`、没有 `3a6000` 板级目录，产品 `build_selinux=false` 且不含枢元；给出编译、刷入、首启三前提、permissive→enforcing 复测的完整步骤。
- 新增 `scripts/loongarch/port-product-shuyuan.sh`：把八个枢元组件幂等接进 `vendor/loongson/ls3a5000/config.json`，改前备份；预加载 `parts.json` 已识别 8 个 part。
- 新增 `scripts/loongarch/prune-product-component.sh`：幂等裁掉产品配置中源码树不存在的组件；据此定位并向真机产品补齐了 13 个缺失组件（`font_manager`、`image_framework`、location 五项、蓝牙/RIL、`prebuilt_hap` 等）。根因是 `loongarch.xml` remove 原仓后，`multimedia_image_framework` 的 LoongArch 替代仓在 Gitee 返回 404，产品清单与 LoongArch 基线未对齐。
- 新增 `scripts/loongarch/make-minimal-board-product.sh`：以 QEMU 最小产品为骨架生成 `ls3a5000_min`（18 个子系统，含枢元 8 组件、`loongson_products`、`hdf_core`）。GN 配置通过，枢元用户态全部编出（`shuyuan_status`、五层 `lib*_service.z.so`）。
- 新增 `scripts/loongarch/fix-ls3a5000-kernel-patch.sh`：修正板级 HDF 补丁 `hid.h` 与当前 linux-5.10 源码的上下文错位。
- 新增 `scripts/loongarch/make-placeholder-board-defconfig.sh`：板级 `ls3a5000_standard_defconfig` 缺失时，用 QEMU defconfig 生成“仅编译占位”配置，明确标注不可真机启动。
- 真机最小产品最终被内核 BSP 阻断：`nf_reject_ipv6.c` 的 `br_indev`/`ip6h` 未声明、`iwlwifi/mvm/sta.c` 符号不匹配，说明内核源码、HDF 补丁集与板级 defconfig 版本不一致；系统镜像未产出。
- 工程命名空间统一为 `shuyuan`：源码目录、C++ 命名空间、接口描述符、日志标签、参数前缀、`bundle.json` 的 `subsystem`、`destPath`、`inner_kits` 与 init/客户端目标全部同步；中文名保持「枢元智能体操作系统」，英文名保持「Shuyuan AgentOS」。
- `16-LoongArch64移植记录.md` 增补第 6 节：8 个移植文件的 SHA-256 复现校验清单，并说明当前工作树无 per-component git、无法生成上游补丁。
- `17-漏洞与Bug审计.md` 增补第 6 节：P0/P1 修复进展表、SELinux 接线的已核实前置条件（策略扫描根、产品开关、注入点、类型可达性、缺失的 `file_contexts`）与最小工作集。
- 新增 `scripts/loongarch/sync-sepolicy.sh`：把五层策略从仓库同步到 `ohos_product/shuyuan/` 扫描路径，替代手工复制。
- enforcing 对照实验（`17` 文档 6.7 / `14` 文档 11）：用 `rdump` + `e2fsdroid` 给 `system.img`、`vendor.img` 补 `security.selinux` 标签后切 enforcing，策略可加载、SAMgr 收到 `insert SA:9901`–`9905` 五条注册；同时确认基础策略禁止自定义域执行 `sh`、写 `/data`，验证客户端须改原生二进制，严格冒烟仍只在 permissive 下成立。
- `scripts/qemu-smoke-test-loongarch.sh` 新增 `SKIP_INJECT=1`：镜像已预置验证脚本时跳过临时注入（enforcing 等不允许改镜像的场景）。
- 新增 `18-磁贴交互设计边界.md`：把“借鉴交互哲学 / 不复刻视觉标识与商标名称”写成可执行规则（自有术语表、视觉禁项、ArkUI Form + GenUI 技术分工、FTO 时点）。
- 合规检查新增商标术语门禁：`check-compliance.ps1` / `.sh` 扫描 `src/`、`scripts/` 下非 Markdown 文件，命中微软磁贴商标词组或 `Metro UI` 即 FAIL（已做负向测试验证）。
- enforcing 闭环：新增 `shuyuan_client` 客户端域（`sadomain`）与 `shuyuan_client_exec` 类型、`sepolicy/file_contexts`（两个客户端二进制登记）、`scripts/loongarch/shuyuan_native.cfg`（`bootevent.samgr.ready` + `sleep 20` 拉起）。enforcing 下 `shuyuan_status_native`、`shuyuan_demo_native` 均 `exit code : 0`（证据 `loong-smoke.eiR7ex`）。
- 新增 `scripts/loongarch/relabel-images.sh`：把“`rdump` 保结构 + `e2fsdroid` 重打标签 + 可选切 enforcing/预置客户端 cfg”固化成一条命令，产物目录可直接喂给冒烟脚本；据此生成的两组镜像均复现了闭环结果。
- 修正 `shuyuan_native.cfg` 等待值：`sleep 8` 在快启动轮会让状态查询抢在五层注册之前（`exit 1`），实测 `samgr.ready` 到首个 `insert SA` 的间隔为 2.7–11s，改为 `sleep 20`。
- 根治镜像不带标签：根因是 `device/qemu/loongarch64_virt/linux/images/{system,vendor}_image_conf.txt` 漏了 `--file_context`（`mkextimage.py` 收到才给 `e2fsdroid` 加 `-S`）。新增 `scripts/loongarch/enable-image-file-contexts.sh` 幂等补配置；只重建 `build/ohos/images:{system,vendor}_image`（1090 步）后镜像自带 `samain_exec`/`init_exec`/`vendor_etc_file`，加 `--gn-args selinux_adapter_enforce=true` 即为 enforcing 镜像，起机后五层注册、两个客户端 `exit 0`（证据 `loong-smoke.gCqznQ`）。`relabel-images.sh` 降级为旧镜像回退手段。
- 时序不再靠固定 sleep：`shuyuan_status` 增加轮询重试（2s 一轮、默认 90s、`SHUYUAN_STATUS_TIMEOUT` 可覆盖），五层全就绪才返回 0；`shuyuan_native.cfg` 的等待降到 `sleep 5`。依据是 `loong-smoke.p1CvUV`——客户端 28.0s 查询时五层 30.1s 才起，单次查询必然踩空。
- 冒烟脚本新增 enforcing 判定分支：`SKIP_INJECT=1` 时只认 `load_policy success` + 两个客户端 `exit code : 0`，通过打印 `SMOKE OK (enforcing)`；`insert SA` 降为 `INFO`（`loong-smoke.ght6ji` 整轮无打点、`OL0FfT` 齐全，说明该通道不稳）。
- `shuyuan_client` 域噪声 AVC 清零：补 `persist_param:file { open read map getattr }`、`dev_unix_socket:dir search`、`dev_console_file:chr_file { read write }`；`loong-smoke.ght6ji` 中本域拒绝为 0。
- 记录策略产物坑：装机策略是 `obj/base/security/selinux_adapter/developer/policy.31`（≈503 KB），不是同目录 `policy.31`（≈478 KB）；且加 allow 不改变二进制策略体积，不能用体积比对版本。
- P0-2 强制边界第一版：敬止 `PreAuthorize` 改为服务端动词白名单（`query/summary/dispatch/finish/audit`）+ 特权 UID 判定，调用方自填 `allow:` 不再换来放行；灵台 `SubmitIntent` 记录任务属主，`UpdateTaskStatus` 与令终 `AttachTask`/`FinishTask` 只放行属主或特权身份，跨属主统一返回新增的 `SHUYUAN_ERR_PERMISSION_DENIED`（-4）；新增 `GetTaskOwner`（IPC 事务码 8）。
- 新增非特权验证模式 `shuyuan_status --guard`（uid 2000）：自填 allow、非特权合法动词、跨属主改状态/挂接/收口、原状态完整性共六项，必须全部被拒才返回 0；失败按项给出 31–37 的退出码。证据 `loong-smoke.7ezQ55`，三客户端均 `exit 0`、本域 AVC 为 0。
- 冒烟脚本 enforcing 判定扩展到三个客户端（status / demo / guard）。
- 干净全量构建验证：挪走 `out/qemu-loongarch64-linux` 后从零构建 10834 个目标（约 40 分钟，RC=0），镜像自带全部 SELinux 标签与 `SELINUX=enforcing`，策略 502,971 B——构建期打标签在全量路径上同样成立。
- demo 客户端增加 `WaitAllSAs`（2s 轮询、120s 超时，五 SA 全部可见才开跑），失败带阶段码 10；guard 的等待条件改为“任务存在且状态 `done`”，避免把 `pending` 误判为被污染。修复证据 `loong-smoke.yDyp6Z`：三客户端 `exit 0`、本域 AVC 0。
- SELinux 接线完成：QEMU LoongArch 产品启用 `build_selinux` 与 `selinux_adapter`，五层策略以 permissive 编译进 `policy.31`；启动后五层各自进入 `u:r:<层>_service:s0`，5/5 与跨 SA demo 全部通过（证据 `loong-smoke.hxOMpH`）。enforcing 未验证，前置条件见审计文档 6.6。

### 新增

- LoongArch64 `qemu-loongarch64-linux-min` 全量镜像实测通过：五层 SA `Publish result:0`、`shuyuan_status` 5/5 ready、跨 SA demo `final=done`。
- 新增 `16-LoongArch64移植记录.md`：记录 QEMU 8.1.5、LoongArch EFI、Rust 工具链、盘序、Rust std 哈希库与移植补丁。
- 新增 `scripts/qemu-smoke-test-loongarch.sh` / `.ps1`、`scripts/loongarch/shuyuan_verify.cfg`、`shuyuan_verify.sh`：可重复的 LoongArch 严格冒烟。
- 新增 `17-漏洞与Bug审计.md`：P0/P1 缺陷、证据路径与阶段门禁建议。
- 社区健康文件：`CONTRIBUTING.md`、`CODE_OF_CONDUCT.md`、`SECURITY.md`、`DCO`、Issue/PR 模板。
- 合规检查脚本：`scripts/check-compliance.sh` / `scripts/check-compliance.ps1`，并接入 GitHub Actions。
- `CITATION.cff`、`AUTHORS`、`CHANGELOG.md`。

### 修复

- 五层 SA profile 由 XML 改为 JSON（`990X.json`），同步 cfg/rc、`sa_profile/BUILD.gn`、接口注释与 03/07/10/12 文档。
- 五层 `bundle.json` 的 `inner_kits` 由字符串改为带 `header`/`name` 的对象；`*_interfaces` 改为带 Proxy 实现与 `public_configs` 的共享库。
- Proxy 头与实现从 `services/` 移到 `interfaces/innerkits/`，客户端显式包含 Proxy 头并链接 `*_interfaces`，修复 `iface_cast` 无 creator 的根因。
- 五层 `OnStop` 补 `ready_ = false`；灵台增加 `UpdateTaskStatus`，令终保存 result、提供 `GetTaskResult` 并在收口后回写灵台状态。
- 敬止改为显式前缀 + 默认拒绝，审计队列与单条记录加容量上限；接口注释明确当前不构成安全边界。
- 跨 SA 验收改为强断言：demo 在授权拒绝、派发失败、灵台通知失败时返回非 0；`FinishTask` 通知失败返回错误；`shuyuan_status` 校验 `IsReady` 返回码。
- LoongArch 冒烟清除旧日志，校验每层 `ret=0`、`status_rc`、`demo_rc`、授权、派发、收口与任务状态；验证命令移入脚本，规避 init 参数长度上限。
- `lingzhong_service.te` 补 `sa_lingtai` 的 `samgr_class get` 与 `lingtai_service` binder call；策略尚未接入产品构建，见审计文档。

### 已知问题

- 当前 QEMU 产品与 `ls3a5000` 产品均未真正构建 SELinux 策略；`src/foundation/shuyuan/sepolicy` 尚未进入实际扫描路径。
- 敬止授权仍是客户端自证前缀，没有调用方身份/令牌；和鸣、令终、灵台的状态更新缺少任务归属校验。
- LoongArch 移植补丁、Rust 工具链替换与 `libstd` 哈希符号链接仍只在 WSL 源码树中，尚未封装为可复现 patch。


## [0.1.0-dev] - 2026-11-27

### 新增

- 开源声明：`NOTICE`、`THIRD_PARTY_NOTICES.md`，README 重写许可与自研边界。
- 67 个源码、脚本、策略与 rc 文件补 `SPDX-License-Identifier: Apache-2.0` 头。
- 开发板到货前的 QEMU 验证线文档 `12-QEMU验证线.md`，含产品登记与 12 项进树核对。

### 修复

- 五层 `cfg` / `rc` 中 `sa_main` 的 profile 路径由 `/system/profile/<进程名>.xml` 统一为 `/system/profile/990X.xml`（该版仍为 XML；Unreleased 已改为 JSON）。

### 文档

- `07-阶段一自研手册.md` 核实 profile 安装命名，`10-进树核对清单.md` A5 打勾并补产品登记项。

## 初始阶段 - 2026-11

- 七层命名体系与架构文档 01–09。
- 五层 SA 骨架（灵台 9901、监观 9902、和鸣 9903、令终 9904、敬止 9905），每层 14 文件。
- SELinux 策略骨架按 `security_selinux` 实证重写。
- WSL 环境迁入项目 `wsl/`，准备重启后导入与拉取源码树。
