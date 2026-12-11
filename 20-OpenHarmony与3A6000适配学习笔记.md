# 20 · OpenHarmony 与龙芯 3A6000 适配学习笔记

> 版本：v1.0（2026-12-07）
> 方法：先钉版本，再看架构，再拆板级，最后给路线。
> 标注：`[公开]` 来自公开资料；`[本机]` 来自本机源码/镜像核实；`[推断]` 基于前两者的判断。
> 置信度：每节末尾给出 1–10；低于 7 的结论会明确写“待验证”。

---

## 0. 先给结论

1. **3A6000 跑 OpenHarmony，不是“能不能”的问题，而是“哪条版本线 + 哪套板级 BSP”的问题。** 公开的 LoongArch 移植主线已经把 3A5000/3A6000 + 7A 系列主板纳入，产品名是 `ls3a5000@loongson`；商业侧也有 KaihongOS 5.0.1、诚迈鸿志桌面、德卡医疗终端等落地案例。`[公开]` 置信度 9/10。

2. **但公开 LoongArch 移植主线仍以 OpenHarmony 5.1 为说明基线，而 OpenHarmony 主线已经到 6.1 Release（API 23）。** 两者存在一代差距。直接把手头产品抬到 6.1，不是当前公开 BSP 能支撑的动作。`[公开]` 置信度 9/10。

3. **你现在的“5.1 前后用户态基线 + linux-6.6.76”路线是合理的。** 6.6 是龙芯 BSP 的主线方向，5.1 前后是 LoongArch 移植的公开基线；先用这条线把真机首启做实，比追 6.1 更有价值。`[推断]` 置信度 8/10。

4. **真机首启的最大变量不是内核编译，而是三件事：存储/分区与 fstab、7A2000 显示、板级 init/HDF 配置是不是真正的龙芯配置。** 6.6 内核已经把 NVMe/SATA/R8169/HDA/xHCI/lsdc 编进去，但用户态板级配置里仍有明显的非龙芯残留。`[本机]` 置信度 8/10。

5. **显示要拆成“点亮”和“加速”两条路。** `DRM_LOONGSON`（lsdc 显示控制器）负责 HDMI/VGA 点亮；`loonggpu.ko`（LG100/LG110 3D GPU）负责 OpenGL/GLES 加速。前者在内核树里，后者是外置驱动；官方 6.6 基线是 6.6.52，本项目是 6.6.76，存在版本窗口。`[公开+本机]` 置信度 8/10。

---

## 1. 先把“哪一代”钉死：三条时间线不要混

### 1.1 三个版本口径

| 口径 | 当前状态 | 对本项目的含义 |
| :--- | :--- | :--- |
| OpenHarmony 上游 | 6.1 Release（API 23，2026-03）；6.1 LTS 计划在 2026-06-30 前发布；6.0 Release（API 20，2025-09）；5.1.0（API 18，2025-05） | 应用 API、系统部件、SDK 都按这条线走；6.1 是当前主线 |
| LoongArch 移植线 | 组织首页仍写“开源鸿蒙 5.1 版本”，编译产品为 `ls3a5000@loongson`；仓库清单在 `loongarch.xml` | 这是 3A6000 公开适配的实际基线；不要假设它已经跟到 6.1 |
| 商业发行版 | 龙芯 3A6000 完成与 KaihongOS 5.0.1 适配；诚迈鸿志桌面、德卡 OpenHarmony 终端已落地 | 证明“整机可用”，但不等于上游主线完整支持所有外设 |

`[公开]` 置信度 9/10。

### 1.2 为什么不能把“HarmonyOS 6.x”直接当“OpenHarmony 6.x”

HarmonyOS 6.0.0(20)、6.1.1(24) 是华为商用发行版的 API 口径；OpenHarmony 6.0/6.1 是开源社区的版本口径。两者有对应关系，但不是同一个东西。学习时如果混用，会出现“应用 API 是 6.x，南向接口还是 5.1”的错位。`[公开]` 置信度 9/10。

### 1.3 本项目的位置

- manifest HEAD：`cb20890 2025-02-28`，不是最新 OpenHarmony 主线。`[本机]`
- 产品：`ls3a5000_min`，18 个子系统，保留枢元 8 个组件、`loongson_products`、`hdf_core`。`[本机]`
- 内核：`Linux version 6.6.76`，2026-12-03 全量构建成功。`[本机]`
- 结论：**这是“5.1 前后用户态基线 + 6.6 内核”的组合，不是 6.1 产品。** 置信度 9/10。

---

## 2. OpenHarmony 技术知识地图

### 2.1 五层架构：先知道每层改什么

| 层 | 主要东西 | 3A6000 适配时你会碰什么 |
| :--- | :--- | :--- |
| 应用层 | ArkTS、ArkUI、HAP/HSP、Stage 模型 | 枢元磁贴、状态面板、Demo 应用 |
| 框架层 | Ability、窗口、分布式、Kit API | UIAbility/ExtensionAbility、窗口启动 |
| 系统服务层 | SAMgr、SA、分布式软总线、图形、多媒体、安全 | 五层 SA、RenderService、SELinux |
| 内核/驱动层 | Linux 6.6、HDF/HDI、DTS/ACPI、GPU/DRM | 7A2000 显示、NVMe/SATA、网卡、USB、HDA |
| 硬件层 | 3A6000 + 7A2000 + 板级外设 | 内存、硬盘、HDMI/VGA、网口、串口 |

`[公开]` 置信度 9/10。

### 2.2 构建体系：GN + Ninja + 产品配置

OpenHarmony 标准系统以 GN/Ninja 为基座，以“子系统 → 部件 → 模块”为粒度。产品通过 `vendor/<company>/<product>/config.json` 选择子系统/部件，命令入口是：

```bash
./build.sh --product-name <product> --ccache
```

镜像输出在：

```text
out/<device_name>/packages/phone/images/
```

`[公开]` 置信度 9/10。

3A6000 相关的两类构建命令要分清：

```bash
# 公开 LoongArch 主线：3A5000/3A6000 + 7A 系列主板
./build.sh --product-name ls3a5000@loongson --ccache \
  --gn-args ohos_extra_cppflags="-Wno-format"

# 本项目最小真机产品：只求首启 + 五层 SA，不追桌面
./build.sh --product-name ls3a5000_min --no-prebuilt-sdk \
  --load-test-config false \
  --gn-args 'linux_kernel_version="linux-6.6"'
```

`[公开+本机]` 置信度 9/10。

构建阶段最常见的四类失败，不是“代码写错”：

1. **产品配置比源码基线新**：引用了源码树没有的组件（`font_manager`、`image_framework` 等）。
2. **特性清单代差**：产品配置里的 feature 当前部件不认识（如 dsoftbus 的某些 feature）。
3. **内核 defconfig / 补丁 / 源码三者版本不一致**：补丁 hunk 对不上，或 defconfig 根本不在树里。
4. **宿主依赖缺失**：`pahole`、`hexdump`、`mkfs.vfat`/`mformat`、`mtools` 等。

`[本机]` 置信度 9/10。

### 2.3 启动链路：从 UEFI 到应用

标准系统的用户态启动链路可以记成：

```text
UEFI → vmlinux.efi → Linux 内核 → init → ueventd
     → 挂载 system/vendor → 读取 init.cfg
     → samgr → 各 SA 注册 → foundation → appspawn → 应用
```

关键点：

- `init` 是内核启动后的第一个用户态进程，读取 `init.cfg`，按 job 拉起服务。
- `ueventd` 监听内核热插拔，创建 `/dev` 节点；块设备分区也靠它出现。
- `samgr` 是 SA 的注册中心；每个 SA 启动时向它注册，分配 SA ID。
- `foundation` 负责应用生命周期管理；`appspawn` 负责孵化应用进程。

`[公开]` 置信度 9/10。

真机首启卡住时，按这条链逐段看日志，而不是先改业务代码：

| 卡点 | 先看什么 |
| :--- | :--- |
| 内核没起来 | 串口/UEFI 输出、`vmlinux.efi` 是否被正确加载、cmdline |
| 内核起来但 init 没起来 | `init=/init`、ramdisk、根文件系统、动态链接器 |
| init 起来但 system/vendor 没挂 | fstab、分区名、`ueventd` 是否创建了块设备 |
| SA 没注册 | `samgr` 日志、SELinux 域、SA profile、依赖库 |
| 应用没起来 | `foundation`/`appspawn`、窗口服务、HAP 签名 |

`[推断]` 置信度 8/10。

### 2.4 HDF/HDI：不是“另写一套驱动”

HDF（Hardware Driver Foundation）解决的是驱动加载、服务管理、用户态消息路；HDI 是对上稳定的硬件接口层。标准系统里 **Linux 原生驱动与 HDF 驱动并存**，不是二选一。

一个 HDF 驱动的核心入口是 `HdfDriverEntry`：

```c
struct HdfDriverEntry {
    int32_t moduleVersion;
    const char *moduleName;
    int32_t (*Bind)(struct HdfDeviceObject *deviceObject);
    int32_t (*Init)(struct HdfDeviceObject *deviceObject);
    void (*Release)(struct HdfDeviceObject *deviceObject);
};
```

HCS 配置里，`moduleName` 必须和驱动入口一致，`deviceMatchAttr` 必须和私有配置的 `match_attr` 一致；`policy` 决定服务是否对用户态可见。`[公开]` 置信度 9/10。

3A6000 板级要明确“每颗外设归哪边”：

| 外设 | 更可能走的路径 | 备注 |
| :--- | :--- | :--- |
| 7A2000 显示控制器（lsdc） | Linux DRM `DRM_LOONGSON` + OpenHarmony Display HDI | 先点亮，再谈合成 |
| 7A2000 3D GPU（LG100/LG110） | 外置 `loonggpu.ko` + Mesa/EGL | 不在主线内核树内 |
| NVMe/SATA | Linux `nvme`/`ahci` | 标准块设备，不需要 HDF |
| USB | Linux `xhci_hcd` + HDF USB/Input（如需要） | 键盘鼠标可先走内核 input |
| 网卡 | Linux `r8169` 等 | 7A2000 内置 PHY 的板级接线要核对 |
| 音频 | Linux `snd_hda_intel` + HDF Audio/HDI | HDA 还是 I2S 取决于板级 |
| 触摸/按键 | HDF Input 或内核 input | 不要和内核驱动同时 bind 同一颗芯片 |

`[公开+推断]` 置信度 8/10。

一个容易踩的坑：**DTS 和 HCS 是两套世界**。DTS 管内核原生驱动，HCS 管 HDF 驱动；两边都声明同一颗触摸芯片，会出现 I2C NACK、坐标错乱、双 bind。板级适配时要明确“这颗芯片由谁负责”，另一边保持 `disabled` 或不再注册。`[公开]` 置信度 9/10。

### 2.5 SA/IPC：五层 SA 的机制映射

OpenHarmony 的 SA 接口继承 `IRemoteBroker`；服务端实现 `IRemoteStub` 并重写 `OnRemoteRequest`；客户端用 `IRemoteProxy` 和 `iface_cast` 调用。注册与获取：

```cpp
// 注册
auto samgr = SystemAbilityManagerClient::GetInstance().GetSystemAbilityManager();
samgr->AddSystemAbility(saId, new TestAbility());

// 获取
sptr<IRemoteObject> remoteObject = samgr->GetSystemAbility(saId);
sptr<ITestAbility> testAbility = iface_cast<ITestAbility>(remoteObject);
```

`[公开]` 置信度 9/10。

这与枢元五层 SA 的实现方式一致：灵台 9901、监观 9902、和鸣 9903、令终 9904、静止 9905，都是通过 SAMgr 注册/获取；`shuyuan_status` 就是查询这五个 SA 的状态。`[本机]` 置信度 9/10。

### 2.6 SELinux：不是“开关”，是策略工程

OpenHarmony SELinux 对文件、参数、SA、HDF 等资源提供强制访问控制。核心概念：

- 安全上下文：`u:r:type:s0`
- 主体：Native 进程、应用进程、SA 进程、HDF 进程
- 客体：文件、目录、参数、SA 服务、HDF 服务
- `AVC`：访问拒绝日志
- 模式：`permissive`（只告警） / `enforcing`（拦截）

策略文件典型路径：`/etc/selinux/targeted/policy/policy.31`；文件标签规则：`file_contexts`。`[公开]` 置信度 9/10。

本项目的 P1 已经走到“专用 `data_file` 类型 + enforcing 下落盘”这一步：`/data/shuyuan/status.log` 实写 `ts=... rc=0 present=5 ready=5`，新增类型 AVC 0。`[本机]` 置信度 9/10。

### 2.7 应用层：Stage 模型是主入口

Stage 模型提供 `UIAbility`（带 UI）和 `ExtensionAbility`（卡片、输入法、后台服务等场景），由 `AbilityStage`、`WindowStage`、`Context` 构成运行舞台。工程结构核心是：

```text
AppScope/app.json5
entry/src/main/ets/entryability/
entry/src/main/ets/pages/
entry/src/main/module.json5
```

`[公开]` 置信度 9/10。

枢元下一阶段的磁贴/状态面板，属于 ArkUI + Stage 模型；不要把它和南向 SA 混在一起。南向先把 SA 和 SELinux 做稳，北向再上 ArkUI，两条线可以并行，但验收口径要分开。`[推断]` 置信度 8/10。

### 2.8 图形与显示：RS、HWC、GPU 是三件事

OpenHarmony 标准系统的图形链路大致是：

```text
ArkUI → RenderService（RS）→ Display HDI → DRM → 显示控制器（lsdc）→ 屏幕
                              ↘ GPU（EGL/OpenGL ES）参与合成/渲染
```

- `RenderService` 负责统一合成；是否有 `HWC`（硬件合成器）取决于 SoC 的 HDI 实现。
- 7A2000 的 `lsdc` 是显示控制器，负责扫描输出、HDMI/VGA、分辨率；它不是 3D GPU。
- 3D 加速要靠 `loonggpu.ko` + Mesa/EGL；没有它，ArkUI 仍可走软件渲染或 GPU 通用路径，但性能会差。

`[公开+推断]` 置信度 8/10。

对本项目：首版 `ls3a5000_min` 不追桌面/ArkUI，先让 lsdc 点亮、串口可登录、五层 SA 起来；等首启稳定，再评估 `loonggpu.ko` 和 ArkUI 桌面。这个顺序不能反。`[推断]` 置信度 8/10。

> 2026-12-11 补：公开导出的 `gsgpu` 不是 GPU-only，而是 DC-enabled 完整 KMS（同时绑定 7A25 GPU 与 7A36 DC），不能与当前 `CONFIG_DRM_LOONGSON=y` 的 `lsdc` 直接共存；B 路线经代码级复核不是“裁剪 DC”，而是 render-only 再端口。测试内核 #3 已编出（关 `DRM_LOONGSON`，六模块含 `ttm`；EFI 28,587,008 B），`system-gsgpu-test.img` 已注入六模块，`efi-gsgpu-test.img` 与 `flash-test/` 已备；但未 `insmod`、未 probe、未真机启动，不能写成“已加速”。三条路线、HDF 接口点、门禁与测试包见 [`29-LG110-gsgpu静态预研.md`](29-LG110-gsgpu静态预研.md) 第 7 节。

### 2.9 XTS 与兼容性认证

OpenHarmony 兼容性测评围绕 PCS（产品兼容性规范）和 XTS（ACTS/HATS/DCTS 等测试套）。认证通常要求：

- 基于 OpenHarmony LTS 版本开发；
- 满足 PCS 规定的最小部件集；
- 跑通对应系统级别的 XTS；
- 提交测试报告、PCS 自检表、系统镜像等材料。

`[公开]` 置信度 8/10。

这意味着：**“能启动”不等于“能认证”。** 如果后续要走商用/兼容性标识，版本选择、部件裁剪、XTS 资源文件都要提前规划；不要等产品定型再补。`[推断]` 置信度 8/10。

---

## 3. 3A6000 / 7A2000 硬件与适配边界

### 3.1 3A6000 关键规格

| 项目 | 参数 |
| :--- | :--- |
| 微架构 | LA664，第四代龙芯微架构 |
| 物理核/逻辑核 | 4 物理核 / 8 逻辑核（SMT2） |
| 主频 | 2.0–2.5 GHz |
| 缓存 | 每核 64KB L1I + 64KB L1D、256KB L2；共享 16MB L3 |
| 内存 | 2×72-bit DDR4-3200，支持 ECC |
| 高速 I/O | 1×HyperTransport 3.0 |
| 典型功耗 | 38W @ 2.5GHz |
| 浮点峰值 | 240 GFLOPS @ 2.5GHz |
| SPEC CPU 2006 Base | 单线程定/浮点 46.1 / 57.7 |

`[公开]` 置信度 9/10。

对软件的含义：

- 3A6000 与 3A5000 软件兼容，但多了 SMT2（8 逻辑核），内核必须能识别超线程；6.6 已具备。
- 3A6000 本身不含 7A2000 的显示/PCIe/SATA/USB 控制器；这些在桥片里，板级适配的重点在 7A2000。

`[公开+推断]` 置信度 8/10。

### 3.2 7A2000 关键规格

| 项目 | 参数 |
| :--- | :--- |
| 角色 | 3A6000 配套独显桥片 |
| 处理器接口 | HT3.0 ×16 |
| GPU | 龙芯自研 GPU（公开资料常见 LG100/LG110 两种称呼，按具体芯片版本核对），OpenGL 2.1 级别 |
| 显存 | 32-bit DDR4 显存控制器，最大 16GB |
| PCIe | PCIe 3.0，32 lane |
| 存储 | 4×SATA 3.0 |
| USB | 4×USB 3.0 + 8×USB 2.0 |
| 显示 | 2×HDMI + 1×VGA |
| 网络 | 内置千兆 PHY |
| 音频 | HDA + I2S |
| 其他 | SPI、LPC、I2C×6、CAN×4、UART、GPIO |

`[公开]` 置信度 9/10。

### 3.3 6.6 内核已经覆盖了什么

本机 `arch/loongarch/configs/loongson3_defconfig` 里可以直接看到：

```text
CONFIG_DRM_LOONGSON=y
CONFIG_FB_EFI=y
CONFIG_BLK_DEV_NVME=m
CONFIG_SATA_AHCI=y
CONFIG_SATA_AHCI_PLATFORM=y
CONFIG_R8169=m
CONFIG_SND_HDA_INTEL=m
CONFIG_USB_XHCI_HCD=y
```

`[本机]` 置信度 9/10。

含义：

- **存储**：NVMe、SATA AHCI 都有；板子走 NVMe 还是 SATA，要看实际接线。
- **显示**：`DRM_LOONGSON`（lsdc）在内核树里，7A2000 的 HDMI/VGA 可以走它；`FB_EFI` 可作为早期回退。
- **网络**：Realtek `r8169` 在内核里；如果板子用的是其他 PHY/网卡，要另配。
- **音频**：HDA Intel 在内核里；7A2000 的 HDA 能否直接工作，要看板级 codec/接线。
- **USB**：xHCI 在内核里；键盘鼠标、U 盘可以先走内核原生驱动。

### 3.4 显示的两条路：lsdc 与 loonggpu

| 路径 | 负责什么 | 现状 | 风险 |
| :--- | :--- | :--- | :--- |
| `DRM_LOONGSON`（lsdc） | 显示控制器、HDMI/VGA、扫描输出、分辨率 | 在 6.6 内核树内，`loongson3_defconfig` 默认开 | 7A2000 双屏/4K30、EDID、热插拔要逐项验 |
| `loonggpu.ko`（LG100/LG110） | 3D GPU、OpenGL/GLES 加速 | 龙芯官方 1.0.2 lnd25.1 支持 3A5000/6000+7A2000，内核基线 6.6.52 | 本项目 6.6.76，驱动要重新编译/适配；不是主线内核自带 |

`[公开+本机]` 置信度 8/10。

关键判断：**首版真机不要一上来就追 3D 加速。** 先把 lsdc 点亮、串口可用、系统能启动；`loonggpu.ko` 作为第二阶段单独验证。否则显示问题会把首启问题搅在一起，无法定位。`[推断]` 置信度 8/10。

### 3.5 公开适配与商业适配的边界

公开资料能确认的：

- LoongArch 组织提供 `ls3a5000@loongson`，覆盖 3A5000/3A6000 + 7A 系列主板。
- 龙芯 3A6000 完成与 KaihongOS 5.0.1 适配；3B6000M 同步展开。
- 诚迈鸿志桌面基于 3A6000，支持 OpenHarmony 原生应用 + Linux 应用兼容。
- 德卡基于 3A6000 + KaihongOS 的 OpenHarmony 原生医疗终端，使用 ArkTS + HDF 直调外设。

`[公开]` 置信度 9/10。

不能从这些事实推出的：

- 不能推出“OpenHarmony 上游主线已经完整支持 3A6000 的所有外设”。
- 不能推出“`ls3a5000` 板级目录里的配置就是 3A6000 的真实配置”。
- 不能推出“7A2000 的 3D 加速在 OpenHarmony 下已经默认可用”。

`[推断]` 置信度 7/10（这是边界判断，不是事实断言）。

---

## 4. 3A6000 适配路线：从“能编译”到“能验收”

### P0 · 版本锁定（0.5–1 周）

**目标**：明确“上游版本、BSP 版本、内核版本、图形栈、认证目标”五个变量，不再边做边换。

**动作**：

1. 固定 OpenHarmony 用户态基线（本项目 manifest HEAD 为 2025-02-28，属 5.1 前后基线）。
2. 固定内核版本（本项目 6.6.76）。
3. 固定板级产品名（`ls3a5000_min`，不是 `ls3a5000` 全量桌面）。
4. 固定图形策略：首版只要求 lsdc 点亮，不要求 3D。
5. 记录“哪些能力是首版必须，哪些是后续加分”。

**验收**：一页纸的版本矩阵，任何人都能回答“我们跑的是哪一代”。

置信度 9/10。

### P1 · 首启到 shell（1–2 周）

**目标**：串口能看到内核日志，init 起来，system/vendor 挂上，shell 可交互。

**动作**：

1. 确认启动介质：NVMe、SATA 还是 SD/eMMC；分区表与 `flash_tool/partition_config.json` 对齐。
2. 确认 fstab：`/vendor/etc/fstab.ls3a5000` 是否真的被使用；如果是全注释，首阶段能否从 cmdline 或 `fstab.required` 拿到分区表。
3. 确认串口：波特率、引脚、UEFI 输出；没有串口就先用 HDMI 控制台。
4. 确认内核 cmdline：`init=/init`、根分区、`console=`。
5. 确认 ramdisk 里的 init 与动态链接器是 LoongArch64 版本。

**验收**：

```text
uname -a                     # Linux 6.6.76 loongarch64
ls /system /vendor           # 目录存在且非空
ps -A | grep -E 'init|samgr' # init/samgr 在跑
```

置信度 8/10。

### P2 · 显示点亮（1–2 周）

**目标**：HDMI/VGA 出画面，分辨率到 1080P；先不要求 3D。

**动作**：

1. 内核确认 `DRM_LOONGSON=y`，`dmesg | grep -i drm` 看 lsdc probe。
2. 确认 `/dev/dri/card0` 存在；用 `modetest`/`kmstest` 或简单 framebuffer 测试。
3. 确认 EDID/热插拔；7A2000 两路 HDMI + VGA 的管脚映射要与板级一致。
4. 再将 OpenHarmony Display HDI 接到 DRM；确认 RenderService 能送显。
5. 最后才评估 `loonggpu.ko` + Mesa/EGL 的 3D 加速。

**验收**：

```text
dmesg | grep -i drm          # lsdc probe 成功，无致命报错
ls /dev/dri/                 # card0/renderD128 存在
cat /sys/class/drm/*/status  # connected
```

置信度 8/10。

### P3 · 外设闭环（2–3 周）

**目标**：存储、网络、USB、音频、输入至少各有一条可用路径。

**动作**：

1. 存储：`lsblk`、`mount`、读写测试；NVMe/SATA 驱动与分区对齐。
2. 网络：`ip addr`、`ping` 网关；`r8169` 是否匹配板级 PHY。
3. USB：`lsusb`、键盘鼠标、U 盘；xHCI 与供电。
4. 音频：`aplay -l`、`tinyplay`/`pactl`；HDA codec 是否被识别。
5. 输入：`evtest` 或 HDF Input 测试；确认没有和内核驱动双 bind。

**验收**：每项一条“命令 + 预期输出 + 失败时看哪里”的记录。

置信度 8/10。

### P4 · 五层 SA 与 SELinux（1–2 周）

**目标**：真机上五层 SA 注册，`shuyuan_status` 5/5，demo `final=done`，SELinux 从 permissive 到 enforcing。

**动作**：

1. 先 permissive 起机，收集本域 AVC 基线。
2. 确认五个 SA 的进程域、SA ID、profile 路径与 QEMU 一致。
3. 切 enforcing，复跑 `shuyuan_status` / `shuyuan_demo_client`。
4. 判定口径：策略加载成功 + 三个客户端 exit 0 + 本域 AVC 0。

**验收**：

```text
/system/bin/shuyuan_status        # summary=5/5 ready
/system/bin/shuyuan_demo_client   # final=done, exit 0
dmesg | grep avc | grep shuyuan   # 本域 0 条
```

置信度 9/10（机制已在本机 QEMU 验证，真机只差环境差异）。

### P5 · 应用与认证（后续）

**目标**：ArkUI 磁贴/状态面板可运行；如需商用，启动 XTS/PCS 认证准备。

**动作**：

1. Stage 模型最小应用，验证 UIAbility、窗口、字体、输入。
2. 如果要桌面，评估窗口管理器、RenderService、字体服务、HDF Display 的完整度。
3. 如果要认证，锁定 LTS 版本，按 PCS 最小部件集和 XTS 套件准备。

置信度 7/10（依赖前四阶段结果）。

---

## 5. 对本项目的直接影响

### 5.1 已经成立的

- `ls3a5000_min` 6.6 全量构建成功，镜像产出完整。`[本机]`
- 五层 SA 在 QEMU LoongArch64 上闭环，P1 日志类型 enforcing 落盘。`[本机]`
- 6.6 内核已包含 NVMe/SATA/R8169/HDA/xHCI/lsdc 等关键驱动。`[本机]`

### 5.2 还没成立的

- 真机刷入、启动、五层 SA 真机复跑、enforcing 真机复测，都还没发生。`[本机]`
- `system.img` 不是单文件可启动镜像；需要 `efi.img` + `vmlinux.efi` + `ramdisk.img` + `system.img` + `vendor.img` + `userdata.img` 一起按分区写入。`[本机]`
- `sys_prod.img` / `chip_prod.img` 缺失，`flash_tool` 会 warn 跳过；分区表里却有这两个分区。`[本机]`

### 5.3 本机核实到的两处板级风险

这两条不是公开资料，是本机源码/镜像里直接看到的，值得在首启前处理：

**风险 A：`fstab.ls3a5000` 全文被注释。**

`vendor.img` 里的 `/etc/fstab.ls3a5000` 内容如下（节选）：

```text
# /dev/block/platform/fe310000.sdhci/by-name/system  /usr     ext4 ...
# /dev/block/platform/fe310000.sdhci/by-name/vendor  /vendor  ext4 ...
# /dev/block/platform/fe310000.sdhci/by-name/userdata /data   f2fs ...
```

如果 init 首阶段没有从 cmdline 或 `fstab.required` 拿到分区表，system/vendor 不会按这份 fstab 挂载。是否必然导致启动失败，取决于启动参数和其他 cfg；但这是首启前必须确认的第一件事。`[本机]` 置信度 8/10（内容确定，影响待真机验证）。

**风险 B：`init.ls3a5000.cfg` 仍有明显的非龙芯残留。**

同一个 `vendor.img` 的 `/etc/init.ls3a5000.cfg` 里能看到：

```text
write /sys/kernel/debug/hisi_inno_phy/role peripheral
chmod 666 /dev/mali0
start ispserver
chown update update /dev/block/mmcblk0p2
```

`hisi_inno_phy`、`mali0`、`ispserver`、`mmcblk0p2` 都不是 3A6000/7A2000 的典型节点命名。这说明板级 cfg 仍是从其他平台模板改出来的，**不能把它当作“3A6000 板级已适配”的证据**。`[本机]` 置信度 9/10。

### 5.4 下一步的三个动作

1. **做一张“首启诊断镜像”**：修 fstab、保留串口、加 init 日志、先不启桌面；目标是把“内核 → init → system/vendor → shell”跑通。
2. **单独验显示**：先用 lsdc + `modetest` 点亮，再谈 `loonggpu.ko` 和 ArkUI。
3. **准备真机清单**：主板型号、CPU 步进、7A2000 版本、硬盘接口（NVMe/SATA）、内存容量、串口引脚、显示接口、网口 PHY。这些信息决定刷入路径和驱动选择。

置信度 8/10。

---

## 6. 学习计划：10 天建立骨架，4 周能上手

| 时间 | 学什么 | 产出/验收 |
| :--- | :--- | :--- |
| Day 1–2 | OpenHarmony 架构、GN/Ninja、产品配置 | 能独立编出 QEMU LoongArch64 最小镜像 |
| Day 3–4 | 启动链路：UEFI → init → samgr | 能按日志判断卡在哪一段 |
| Day 5–6 | HDF/HDI、HCS、DTS | 能说清一颗触摸/显示外设走哪边 |
| Day 7–8 | SA/IPC、SELinux | 能读枢元五层 SA 的注册与策略 |
| Day 9–10 | 图形：lsdc、loonggpu、RS | 能区分“点亮”和“3D 加速” |
| Week 3 | 真机首启：存储、串口、fstab | 到 shell，`uname` 正确 |
| Week 4 | 显示 + 五层 SA + enforcing | 1080P 点亮；`shuyuan_status` 5/5；本域 AVC 0 |

置信度 8/10（时间按已有 QEMU 经验估算，真机硬件差异可能拉长）。

---

## 7. 资料清单

### 7.1 OpenHarmony 官方/社区

- OpenHarmony 文档仓：`https://gitee.com/openharmony/docs`
- OpenHarmony 6.1 Release 说明：`https://gitee.com/openharmony/docs/blob/master/zh-cn/release-notes/OpenHarmony-v6.1-release.md`
- 标准系统移植指南（启动链路、内核移植）：`https://gitee.com/openharmony/docs/blob/master/zh-cn/device-dev/porting/standard-system-porting-guide.md`
- SELinux 概述：`https://gitee.com/openharmony/docs/blob/master/zh-cn/device-dev/subsystems/subsys-security-selinux-overview.md`
- 编译构建 README：`https://gitee.com/openharmony/build/blob/master/README_zh.md`
- 兼容性测评入口：`https://www.openharmony.cn/certification/document/guid`

### 7.2 LoongArch 移植

- OpenHarmony-LoongArch 组织：`https://gitee.com/openharmony-loongarch`
- LoongArch manifest：`https://gitee.com/openharmony-loongarch/manifest`
- 组织首页（含 `ls3a5000@loongson` 编译命令）：`https://gitee.com/openharmony-loongarch`
- SELinux LoongArch fork：`https://m.gitee.com/openharmony-loongarch/security_selinux_adapter`

### 7.3 3A6000 / 7A2000 硬件

- 3A6000 产品页：`https://www.loongson.cn/product/show?id=26`
- 3A6000 数据手册 V1.5：`https://www.loongson.cn/uploads/images/2025093014105554649.Loongson3A6000%20data%20book_V1.5.pdf`
- 7A2000 产品页：`https://www.loongson.cn/product/show?id=16`
- 7A2000 数据手册 V1.3：`https://www.loongson.cn/uploads/images/2026072209592268606.%E9%BE%99%E8%8A%AF7A2000%E7%8B%AC%E6%98%BE%E6%A1%A5%E7%89%87%E6%95%B0%E6%8D%AE%E6%89%8B%E5%86%8C_V1.3.pdf`
- 龙芯生态平台 7A2000：`https://www.loongeco.cn/product/217`

### 7.4 GPU 与显示

- LoongGPU 1.0.2 lnd.2（4.19/5.4）：`https://www.loongnix.cn/zh/loonggpu/2026/05/18/loonggpu-1.0.2-lnd.2-released/`
- LoongGPU 1.0.2 lnd25.1（6.6.52）：`https://www.loongnix.cn/zh/loonggpu/2026/06/28/loonggpu-1.0.2-lnd25.1-released/`
- LoongGPU/LoongVPU 社区测试公告（AOSC，含 6.18 移植参考）：`https://aosc.io/news/2025-12-31-loonggpu-and-loongvpu-preview`
- lsdc 显示控制器补丁（LWN）：`https://lwn.net/Articles/927697/`

### 7.5 HDF/HDI、SA、应用开发

- HDF/HCS 实战：`https://developer.huawei.com/consumer/cn/blog/topic/03223784446355369`
- HDF 驱动框架解读：`https://developer.huawei.com/consumer/cn/blog/topic/03713165100620066`
- 触摸屏 HDF 移植：`https://developer.huawei.com/consumer/cn/blog/topic/03224567982790047`
- SA/IPC 开发指导：`https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-V2/ipc-rpc-development-guideline-0000001427744696-V2`
- Stage 模型概述：`https://developer.huawei.com/consumer/cn/arkui/arkui-stage/`
- ArkUI 简介：`https://device.harmonyos.com/cn/docs/apiref/harmonyos-guides/arkui-overview`

### 7.6 商业适配与生态

- 龙芯 + KaihongOS 进展：`https://www.loongson.cn/news/show?id=795`
- 诚迈 3A6000 鸿志桌面：`https://www.loongson.cn/news/show?id=784`
- 德卡 3A6000 OpenHarmony 医疗终端：`https://www.loongson.cn/news/show?id=848`

---

## 8. 不确定项与置信度

| 判断 | 置信度 | 为什么不是更高 | 怎么验证 |
| :--- | :--- | :--- | :--- |
| OpenHarmony 6.1 已有官方 LoongArch 主线支持 | 2/10 | 组织首页仍以 5.1 为说明基线，未看到 6.1 的 `ls3a5000` 产品命令 | 查 LoongArch manifest 分支、`loongarch.xml`、产品目录 |
| 6.6.76 可直接加载官方 6.6.52 的 `loonggpu.ko` | 6/10 | 内核版本窗口存在，API 可能兼容但不保证 | 单独编译 `loonggpu.ko`，`insmod` + `dmesg` + `glxinfo/es2_info` |
| `ls3a5000` 板级完整覆盖 3A6000 所有外设 | 4/10 | 板级 cfg 有非龙芯残留，fstab 全注释；公开资料只说产品名，不说外设完整度 | 真机逐项验 NVMe/SATA、HDMI/VGA、网口、USB、HDA |
| `fstab.ls3a5000` 全注释会导致首启失败 | 7/10 | 内容确定，但是否被使用取决于 cmdline/其他 cfg | 首启抓 init 日志，看 system/vendor 是否挂载 |
| lsdc 能让 7A2000 HDMI/VGA 点亮 1080P | 8/10 | 内核有 `DRM_LOONGSON`，但板级 EDID/管脚未验 | `dmesg \| grep drm`、`modetest`、`/sys/class/drm` |
| 5.1 前后用户态 + 6.6 内核能稳定首启 | 7/10 | 构建成功不等于启动成功；fstab/init 仍有风险 | 首启诊断镜像 + 串口日志 |
| 商业侧 3A6000 + KaihongOS 5.0.1 已落地 | 9/10 | 龙芯官方新闻明确 | 官方新闻与产品页 |

---

## 9. 本机核实记录（2026-12-07）

- `kernel/linux/linux-6.6/arch/loongarch/configs/loongson3_defconfig`：`DRM_LOONGSON=y`、`FB_EFI=y`、`BLK_DEV_NVME=m`、`SATA_AHCI=y`、`R8169=m`、`SND_HDA_INTEL=m`、`USB_XHCI_HCD=y`。
- `out/ls3a5000/packages/phone/images/vendor.img`：`/etc/fstab.ls3a5000` 全文注释；`/etc/init.ls3a5000.cfg` 含 `hisi_inno_phy`、`mali0`、`ispserver`、`mmcblk0p2`。
- `ls3a5000_min` 构建成功日志：`2026-12-03 09:05:05 ls3a5000_min build success Cost Time: 0:31:52`。
- 镜像：`system.img` 1.5GB、`vendor.img` 256MB、`userdata.img` 1.4GB、`vmlinux.efi` 38MB、`efi.img` 64MB。
- 内核：`Linux version 6.6.76`。
- SELinux：`policy.31` 503,220 B；`/data/shuyuan/status.log` 实测写入 `rc=0 present=5 ready=5`。

---

## 10. 一句话总结

**3A6000 的 OpenHarmony 适配，难点不在 CPU 指令集，而在 7A2000 的外设与板级用户态配置。先把“5.1 前后 + 6.6”的首启闭环做实，再谈 6.1 和桌面；先把 lsdc 点亮，再谈 loonggpu 和 ArkUI。**

---

## 11. 补记（2026-12-07）：`ohos-pc` 分支的 `7a2000` / `loongpc`

本文写作时只审计了 `ohos-main` 基线，因此“没有 3A6000 独立板级目录”的结论只对 `ohos-main` 成立。随后发现 `device_board_loongson` 与 `vendor_loongson` 的 `public/ohos-pc` 分支包含：

- `7a2000` 板级目录（Display HDI、Mesa/EGL/GLES、bootanimation、kernel 脚本）；
- `loongpc` PC 产品（ArkUI、graphic、audio、Wi-Fi/蓝牙、USB、TEE，`build_selinux: true`）。

但该分支不在当前 `loongarch.xml` manifest，`fstab.7a2000` 仍是全文注释，`7a2000_standard_defconfig` 仍缺失；更关键的是 `loongpc` 与 `ls3a5000` 的 `hdf_config` 都是 **RK3568 模板**（root module `rockchip,rk3568_chip`、`deviceMatchAttr=rockchip_rk3568_*`、Wi-Fi AP6275S/Hi3881），HDF 并未板级化。三条路线的取舍见 [`21-3A6000板级BSP路线判断.md`](21-3A6000板级BSP路线判断.md)，HDF 逐文件审计见 [`22-loongpc路线可行性审计.md`](22-loongpc路线可行性审计.md)。
