# 29 · LG110 / gsgpu 静态预研：DC 绑定、构建门槛与三条路线

> 状态：**静态预研，未编译、未上机**。日期：2026-12-11。
> 对象：`leesin872/lg110-open-gpu`（LG110/7A2000 开源 GPU 栈）与当前 `7a2000_boot_defconfig` / `vmlinux.efi` 6.6.76。
> 目的：回答“先深入 `gsgpu` 还是 `drm/loongson`”，并给出可执行的门禁，不把研究栈写成 P0 承诺。

## 1. 结论先行

**公开导出的 `gsgpu` 不是“GPU-only 模块”，而是 DC-enabled 的完整 KMS 驱动。** 它同时注册 GPU 功能（7A25）和显示控制器功能（7A36），自带 `gsgpu-dc`、KMS、framebuffer、HDMI/VGA、背光与桥接驱动。

这推翻了上一轮“保留 `lsdc` + 加一个 `gsgpu` GPU 模块”的假设。当前公开树只有 **DC-enabled（route C）** 变体；Makefile 明确说 3D-only 变体在 `runs/scratch/kernel-port-gsgpu/`，**不在本导出内**。

因此只有三条路：

| 路线 | 形态 | 优点 | 代价 |
| :--- | :--- | :--- | :--- |
| **A 全栈 gsgpu** | `gsgpu` 同时接管显示 + GPU，替换 `lsdc`/`loonggpu` | 公开树可直接构建；3D 与显示同一栈 | HDF Display 要改接 `gsgpu` KMS；与现有 `lsdc` 冲突；风险最大 |
| **B 3D-only gsgpu + lsdc** | `gsgpu` 只做 GPU，显示继续 `lsdc` | 对 OpenHarmony 架构最干净；HDF Display 不动 | 公开树没有 3D-only 变体；要拆 DC 绑定，工作量大 |
| **C 厂商 loonggpu + lsdc** | 厂商 GPU 驱动 + 现有显示 | 显示路径改动小；官方有驱动 | 驱动闭源/旧内核；6.6.76 需适配；可维护性差 |

**建议：P0 不碰；P1 先做 B 的可行性 spike（能否干净拆掉 DC）。拆不掉，再在 A 与 C 之间选，不直接把 A 塞进主线。**

## 2. 关键证据

### 2.1 公开树是 DC-enabled

`src/kernel/tree-stride2/Makefile` 头部写明：

- 基础：`cl91/linux` 分支 `gsgpu-v6.6`，commit `721757f17ff0d1cf0b2d01503825318d8b0e0b1b`；
- 目标：node kernel **6.6.52**（vendor-curated，导出 `pwm_apply_might_sleep`）；
- 变体：**DC-ENABLED (route C)**；
- 3D-only 变体在 `runs/scratch/kernel-port-gsgpu/`，**不被本树修改，也不在公开导出内**。

对象列表同时包含 3D 核心与 DC 块：

- 3D：`gsgpu_drv.o`、`gsgpu_device.o`、`gsgpu_kms.o`、`gsgpu_ttm.o`、`gsgpu_cs.o`、`gsgpu_vm.o`、`gsgpu_gfx.o` 等；
- DC：`gsgpu_dc_drv.o`、`gsgpu_dc_crtc.o`、`gsgpu_dc_hdmi.o`、`gsgpu_dc_plane.o`、`gsgpu_dc_vbios.o`、`gsgpu_backlight.o`；
- 桥接：`bridge_phy.o`、`lt6711_drv.o`、`lt9721_drv.o`、`lt8619_drv.o`、`ncs8805_drv.o`。

这不是“加一个 GPU 模块”，而是“换一套显示 + GPU 栈”。

### 2.2 PCI 设备所有权

`src/kernel/tree-stride2/gsgpu_drv.c` 注册了两个 PCI driver：

- `gsgpu_kms_pci_driver`：`PCI_VENDOR_ID_LOONGSON, LG100_DEVICE_ID`，代码注释按 **7A25** 描述；
- `loongson_vga_pci_driver`（名字 `gsgpu-dc`）：`PCI_VENDOR_ID_LOONGSON, LG100_VGA_DEVICE_ID`，代码注释按 **7A36** 描述。

初始化顺序是先注册 `gsgpu-dc`，再注册 KMS；`loongson_dc_pdev` 被导出，KMS 侧在 `gsgpu_device_fini()` 中仍会解引用 `adev->loongson_dc`。**DC 和 KMS 是耦合的，不是可选的旁路。**

这意味着：

- `drm/loongson` 的 `lsdc` 也绑定 7A36；当前 `7a2000_boot_defconfig` 里 `CONFIG_DRM_LOONGSON=y`。两者不能同时接管 7A36。
- 厂商 `loonggpu` 绑定 GPU；`gsgpu` 也绑定 GPU；两者不能同时接管 7A25。
- 所以“`lsdc` + `gsgpu` GPU-only”不是配置问题，而是要拿到/改出 3D-only 变体。

### 2.3 当前 6.6.76 的静态门槛

已只读核对 `release/7a2000-stage1-boot-20261209`：

| 检查项 | 结果 | 说明 |
| :--- | :--- | :--- |
| `pwm_apply_might_sleep` | 已导出 | `System.map` 中有 `T pwm_apply_might_sleep` 与 `__ksymtab_` |
| `drm_aperture_remove_conflicting_pci_framebuffers` | 已导出 | `System.map` 中有符号 |
| `drm_dev_alloc` | 已导出 | `System.map` 中有符号 |
| `ttm_bo_init_validate` | 已导出 | `System.map` 中有符号 |
| `CONFIG_DRM_TTM` | `y` | TTM 可用 |
| `CONFIG_DMA_SHARED_BUFFER` | `y` | dma-buf 可用 |
| `CONFIG_MODULE_SIG_FORCE` | 未开启 | 外部模块可加载（未签名会 taint） |
| `CONFIG_DRM_AMDGPU` | 未开启 | **不必然是阻断**；`gsgpu` 自带 3D 核心，但是否复用 amdgpu 共享符号仍需编译验证 |
| `CONFIG_DRM_LOONGSON` | `y` | **与 gsgpu 的 7A36 绑定冲突**；走 A 路线必须处理 |

这些只证明“关键符号在”，**不证明 6.6.76 能编过、能 probe、能稳定**。`gsgpu` 的目标是 6.6.52，6.6.76 仍需实际编译。

## 3. 三条路线的可执行性

### A. 全栈 gsgpu

**做法**：关闭 `CONFIG_DRM_LOONGSON`（或确保 `lsdc` 不绑定 7A36），让 `gsgpu` 接管 7A25 + 7A36；HDF Display 的 `libdisplay_composer_vendor` 改走 `gsgpu` 的 card0/connector。

**优点**：公开树完整，能直接构建；3D 与显示同一驱动，少一层跨驱动耦合。

**风险**：

- HDF Display 当前是 DRM/fbdev composer 骨架，是否兼容 `gsgpu` 的 connector/EDID/plane 属性未验证；
- 失去 `lsdc` 这条已经随内核主线验证过的显示路径；
- `gsgpu` 的 DC 路径本身有 Y 镜像、部分行不绘制等已知缺陷；
- 一旦 `gsgpu` probe 失败，屏幕和 GPU 一起黑，调试面更大。

### B. 3D-only gsgpu + lsdc

**做法**：保留 `lsdc` 负责显示；把 `gsgpu` 的 DC 块（`gsgpu_dc_*`、`gsgpu-dc` PCI driver、`loongson_dc_pdev` 依赖）剥离，只保留 7A25 的 GPU/KMS render 节点。

**优点**：对 OpenHarmony 最干净；HDF Display 不动；显示继续走主线 `lsdc`（QEMU 已到 `Run /init`，真机待验）；GPU 失败不影响点亮。

**难点**：

- 公开导出没有 3D-only 变体；Makefile 明确说它在内部 `runs/scratch/`，未导出；
- `gsgpu_drv.c` 的 `gsgpu_init()` 无条件注册 `gsgpu-dc`；KMS 侧又依赖 `loongson_dc_pdev` 与 `adev->loongson_dc`；
- 不能只删 Makefile 里的 DC 对象，必须处理 probe、IRQ、vga_client、fbdev、电源管理等交叉引用；
- 这是一次真正的驱动裁剪，不是“关一个 Kconfig”。

**建议**：如果目标是产品化，B 是架构上最值得投入的；但先做一次限时 spike：**只回答“能不能在不破坏 KMS/IRQ/fbdev 的前提下，把 7A36 从 gsgpu 中摘掉”**。摘不掉就停，不要陷入无底洞。

### C. 厂商 loonggpu + lsdc

**做法**：保留 `lsdc` 显示；GPU 用厂商 `loonggpu`（或 Loongnix 的 `loonggl` 包）。

**优点**：显示路径改动最小；官方驱动有 3A5000/6000 + 7A2000 支持记录。

**风险**：

- 官方 LoongGPU 1.0.2 页面写的是 **4.19/5.4 内核、Loongnix 20/UOS 20/Kylin 10**，不覆盖 6.6.76；
- 用户态是闭源 `.so` 或厂商包，OpenHarmony 的 musl/ABI 不能直接复用；
- 许可、可维护性、长期供应链都不如开源栈。

C 是备胎，不是首选。

## 4. 门禁

| 门 | 检查 | 通过条件 | 不通过就停 |
| :--- | :--- | :--- | :--- |
| **S0 静态** | `gsgpu` Makefile/对象/PCI 绑定；当前内核符号 | 关键符号齐全；冲突点明确 | 不进入编译 |
| **S1 Linux 6.6.52** | 3A6000 + 7A2000，`gsgpu` 全栈或 3D-only | `/dev/dri/card0`、`renderD128`、`glmark2-es2` 800×600 通过 | 不进入 6.6.76 |
| **S2 1080p 稳定** | 1920×1080，30 分钟混合负载 | `GPU fault detected` 计数 0；FBO 画面正确 | 不进入 OpenHarmony |
| **S3 6.6.76** | 同一测试换本项目内核 | 编译、probe、1080p、30 分钟均通过 | 回退 C 或暂停 |
| **S4 OpenHarmony** | musl 重建 Mesa/EGL/GLES；HDF Display 接 `gsgpu` 或 `lsdc` | `eglinfo` 能看到 `lg1xx`；RS 能出帧；8 小时 soak | 不写入产品路线 |

**S1 之前不要谈“5–6 倍 UI 提升”。** 作者的 100–206 fps 是 3A5000、800×600、`glmark2-es2`、GLSHIM surfaceless 的结果，不是 OpenHarmony 1080p UI 的帧率。

## 5. 风险与未验证

| 项 | 状态 | 说明 |
| :--- | :--- | :--- |
| 仓库整体许可 | **风险** | 根目录无 `LICENSE`；组件级 MIT/GPL-2.0；不能默认整仓可按 MIT 使用 |
| CP 固件 `lg100_cp.bin` | **风险** | 41,600 B，EULA 允许未修改再分发；OpenHarmony 是否落在 Linux-derived 范围需法务确认 |
| 可执行二进制 | **缺失** | README 明确“不含任何可执行二进制”；`build/env` 16GB 未导出 |
| 内核版本 | **未验证** | 作者 6.6.52；本项目 6.6.76，未编译 |
| 3A6000 | **未验证** | 作者 3A5000；CPU 侧应相近，但内存/PCIe/固件仍需真机验证 |
| HDF Display 兼容 | **未验证** | `gsgpu` 的 connector/plane 属性是否满足 `libdisplay_composer_vendor` 未测 |
| OpenHarmony ABI | **未验证** | 作者 glibc 2.36；OpenHarmony 通常是 musl，不能直接复用 `.so` |
| 官方“仅能亮机” | **UNVERIFIED** | 未找到可核原文；本机只能证明 display/gralloc/composer 骨架存在，不能证明 3D 路径 |

## 6. 下一步

1. **不碰 P0 主线**：`25` 的真机首启仍是最高优先级；图形研究不进 `7a2000_boot_defconfig` 的发布配置。
2. **做 B 的限时 spike**：在临时分支里尝试从 `gsgpu` 摘除 7A36/`gsgpu-dc`，只保留 7A25 GPU + render node；记录改动的文件和失败点。
3. **同时做 A 的编译预检**：不合并，只确认 `gsgpu` 全栈在 6.6.76 能否 `make -C <kernel> M=<tree>` 通过；如果编译都不过，B 也不用谈。
4. **只有 S1/S2 通过后**，才评估 Mesa `lg1xx` 的 OpenHarmony musl 重建；否则不要动 HDF Display。

---

**一句话**：`gsgpu` 的公开树是“显示 + GPU 全栈”，不是“GPU 补丁”。这既是它的价值，也是它不能直接塞进现有 `lsdc` 路线的原因。先决定要不要为 B 做驱动裁剪；不做，就在 A 和 C 之间选，不要把三者混成一个“加个模块”的工程。

## 7. 来源

- `leesin872/lg110-open-gpu`：<https://github.com/leesin872/lg110-open-gpu>
- `KNOWN-ISSUES.md`：<https://raw.githubusercontent.com/leesin872/lg110-open-gpu/main/KNOWN-ISSUES.md>
- 龙芯 LoongGPU 1.0.2 lnd.2 发布页：<https://www.loongnix.cn/zh/loonggpu/2026/05/18/loonggpu-1.0.2-lnd.2-released/>
- 龙芯 7A2000 产品页：<https://www.loongeco.cn/product/217>
- 本机源码：`/root/oh/device/soc/loongson/ls3a5000/hardware/display/BUILD.gn`
- 本机发布包：`release/7a2000-stage1-boot-20261209/7a2000_boot_defconfig`、`kernel.config`、`System.map`
