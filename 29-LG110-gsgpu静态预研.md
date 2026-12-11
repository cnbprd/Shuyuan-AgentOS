# 29 · LG110 / gsgpu 静态预研：DC 绑定、构建门槛与三条路线

> 状态：**测试内核与 `gsgpu.ko` 已编译通过（本机 WSL，6.6.76），未上机**。日期：2026-12-11；本轮补 B 路线代码级复核、HDF 接口核对、实编结果、测试内核与六模块包。
> 对象：`leesin872/lg110-open-gpu`（LG110/7A2000 开源 GPU 栈）与当前 `7a2000_boot_defconfig` / `vmlinux.efi` 6.6.76。
> 目的：回答“先深入 `gsgpu` 还是 `drm/loongson`”，并给出可执行的门禁，不把研究栈写成 P0 承诺。

## 1. 结论先行

**公开导出的 `gsgpu` 不是“GPU-only 模块”，而是 DC-enabled 的完整 KMS 驱动。** 它同时注册 GPU 功能（7A25）和显示控制器功能（7A36），自带 `gsgpu-dc`、KMS、framebuffer、HDMI/VGA、背光与桥接驱动。

这推翻了上一轮“保留 `lsdc` + 加一个 `gsgpu` GPU 模块”的假设。当前公开树只有 **DC-enabled（route C）** 变体；Makefile 明确说 3D-only 变体在 `runs/scratch/kernel-port-gsgpu/`，**不在本导出内**。

因此只有三条路：

| 路线 | 形态 | 优点 | 代价 |
| :--- | :--- | :--- | :--- |
| **A 全栈 gsgpu** | `gsgpu` 同时接管显示 + GPU，替换 `lsdc`/`loonggpu` | 公开树可直接构建；3D 与显示同一栈 | HDF Display 要改接 `gsgpu` KMS；与现有 `lsdc` 冲突；风险最大 |
| **B 3D-only gsgpu + lsdc** | `gsgpu` 只做 GPU，显示继续 `lsdc` | 对 OpenHarmony 架构最干净；HDF Display 不动 | 公开树没有 3D-only 变体；DC 耦合贯穿 init/IRQ/PM/backlight，**不是裁剪，是再端口** |
| **C 厂商 loonggpu + lsdc** | 厂商 GPU 驱动 + 现有显示 | 显示路径改动小；官方 1.0.2 已支持 6.6.52 | 用户态仍是 Linux/glibc；OpenHarmony musl 不能直接复用；可维护性差 |

**本轮修正：B 不是“限时 spike”能解决的问题。** 代码级复核显示，`gsgpu_device_init()` 在 7A25 probe 时无条件解引用 `loongson_dc_pdev`，`gsgpu_irq.c` 没有 7A36 就直接返回 `ENODEV`，`gsgpu_pm.c`/`gsgpu_backlight.c` 直接读 `adev->dc->vbios`。要摘掉 7A36，必须同时改设备初始化、芯片识别、IRQ、电源管理、背光和 KMS 对象注册；这是 2–4 周的驱动端口，不是几小时的 spike。

**建议：P0 不碰。P1 按目标二选一：**

- **如果目标只是先在真机上拿到 LG110 的 3D 帧**：走 A。公开树完整，HDF 只需把 `drmOpen("loongson")` 改成 `"gsgpu"`，结构上能对接；但要接受 Y 镜像、部分行不绘制等显示缺陷，**这不是产品 UI 路径**。
- **如果目标是产品级 UI + 3D**：B 才是正确架构，但要按“独立 port”立项，等作者的 3D-only 变体公开，或安排专职 DRM 工程师做 render-only 端口；不要把它写成 P1 的顺手任务。
- **C 只作 Linux 侧对照/回退**：它能证明硬件与厂商栈可用，但不能直接给 OpenHarmony 提供 musl 用户态。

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

### 2.3 6.6.76 的静态门槛与实编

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

这些只证明“关键符号在”，**不证明能 probe、能稳定**。但 2026-12-11 已补了一次实编：

**实编结果（本机 WSL，目标 6.6.76）**

- 使用现成完整构建树 `/root/oh/out/kernel/OBJ-7a2000/linux-6.6`（`include/config/kernel.release` = `6.6.76`，`Module.symvers` 1.4 MB），不是只有源码的 `/root/oh/kernel/linux/linux-6.6`。
- 交叉编译器：`/root/oh/prebuilts/gcc/linux-x86/loongarch64/gcc-loongarch64-linux-gnu/bin/loongarch64-unknown-linux-gnu-gcc`（GCC 14.1.0）。
- 完整重编 `make ... modules -j4`：日志 68 行，**0 warning / 0 error**，生成 `gsgpu.ko` 36 MB（含 debug_info）。
- `vermagic=6.6.76 SMP mod_unload modversions LOONGARCH 64BIT`，与目标内核一致。
- `depends=drm_ttm_helper,gpu-sched,drm_buddy,regmap-i2c`；这四个依赖必须出现在目标 rootfs，否则 `insmod` 会先报依赖错误。（这是旧 `OBJ-7a2000` 构建；对测试内核重编后 `depends` 已增加 `ttm`，共六模块，见第 7 节。）
- `Module.symvers` 只导出一个符号：`loongson_dc_pdev`；没有 unresolved modpost 错误。

**这次实编的边界**：

- 只证明“6.6.76 能编过”，**不证明 `insmod` 能成功、不证明 probe 能过、不证明 7A2000 能出图**。
- 编译时给 WSL 的**不完整源码树**补了两个构建用文件：`fs/proc/memory_security/Kconfig` 的 stub，以及 `drivers/gpu/drm/gsgpu/include/gsgpu_trace.h`；并把 `gsgpu_drm.h`/`drm.h`/`drm_mode.h` 复制到 `OBJ-7a2000/include/drm`。这些是构建铺垫，不是产品补丁。
- 真实 3A6000 上还要过 `insmod gsgpu.ko`、`dmesg` probe、`/dev/dri/card0`、`renderD128`、`glmark2-es2`；这些一步都还没做。

**配置漂移（2026-12-11 实编后发现）**：

- 实编用的 `OBJ-7a2000/.config` 有 `CONFIG_DRM_AMDGPU=m`，因此 `CONFIG_DRM_SCHED=m`、`CONFIG_DRM_BUDDY=m` 被带起来；`gsgpu.ko` 的 `depends` 里也正好有 `gpu-sched`、`drm_buddy`。
- P0 发布包的 `kernel.config` 是 `# CONFIG_DRM_AMDGPU is not set`，且**没有** `CONFIG_DRM_SCHED` / `CONFIG_DRM_BUDDY`；`system.img`/`vendor.img` 根下也没有 `/lib/modules`。所以**不能把这次编出的 `gsgpu.ko` 直接加载到 P0 内核**——`vermagic` 相同，不代表依赖模块存在。
- A 路线要上机，必须另做一版测试内核：关掉 `CONFIG_DRM_LOONGSON`，用 `CONFIG_DRM_AMDGPU=m` 作为 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM_HELPER` 的 select 载体（这三个是隐藏符号，不能直接写 `=m`），并保留 `CONFIG_FB_EFI=y` 作为失败回退。若不能接受 amdgpu，需要给 gsgpu 增加 Kconfig `select` 补丁。这不是 P0 发布配置，不能混入 `7a2000_boot_defconfig`。**该测试内核已于同日编出，见第 7 节；此处保留发现过程。**

### 2.4 B 路线的代码级复核：DC 不是旁路

对公开树做全量引用统计：

| 符号/前缀 | 全树命中数 | 含义 |
| :--- | ---: | :--- |
| `adev->dc` | 113 | 全树引用，含 DC 自身；3D 核心也直接使用 |
| `loongson_dc` | 47 | 全树引用，含 DC 注册/销毁；3D 核心也直接使用 |
| `gsgpu_dc_` | 404 | DC 类型、函数、寄存器与头文件 |

关键路径不是“可选调用”，而是无条件依赖：

| 文件 | 代码事实 | 对 B 的影响 |
| :--- | :--- | :--- |
| `gsgpu_drv.c` | `gsgpu_init()` 先注册 `gsgpu-dc`（7A36），再注册 KMS（7A25）；`loongson_dc_pdev` 是全局导出 | 没有 7A36，就没有 `loongson_dc_pdev` |
| `gsgpu_device.c:1263` | `adev->loongson_dc = loongson_dc_pdev;` | 7A25 probe 时无条件解引用 |
| `gsgpu_device.c:1305` | `pci_read_config_byte(adev->loongson_dc, 0x8, ...)` | 用 7A36 的 PCI revision 判断 7A2000/2K2000 |
| `gsgpu_device.c:1327-1330` | `pci_resource_start/len` + `pci_iomap` 映射 7A36 BAR0 | 3D 初始化要映射 DC 寄存器窗口 |
| `gsgpu_device.c:1352` | `vga_client_register(adev->loongson_dc, ...)` | VGA 解码注册也挂在 7A36 上 |
| `gsgpu_device.c:1500-1511` | `vga_client_unregister` + `pci_iounmap` 7A36 BAR | 销毁路径同样依赖 7A36 |
| `gsgpu_irq.c:231-245` | 取 `adev->loongson_dc->irq`；为空直接 `return ENODEV` | 没有 7A36，3D IRQ 初始化失败 |
| `gsgpu_pm.c:42,135` | `dc_get_vbios_resource(adev->dc->vbios, ...)` | GPU 频率/资源表直接读 DC VBIOS |
| `gsgpu_backlight.c:151,211` | `pwm_get(&adev->loongson_dc->dev, ...)`、`adev->dc->vbios` | 背光也依赖 7A36 |

这不是“删掉 Makefile 里的 `gsgpu_dc_*.o`”就能解决的。更现实的 B 形态是：

1. 把 `gsgpu` 改成 **render-only**：去掉 `DRIVER_MODESET`、KMS 对象、DC IP block、DC IRQ、背光；
2. 用 7A25 自身的 PCI revision 或硬编码表替代 7A36 的芯片识别；
3. 用硬编码/ACPI 资源替代 `adev->dc->vbios` 的 GPU 频率表；
4. 保留 `lsdc` 作为 card0，`gsgpu` 只暴露 `renderD128`；
5. 重新验证 3D 提交、TTM、VM、fence、reset 不依赖 DC。

这是“再端口”，不是“裁剪”。没有作者未公开的 3D-only 树，工作量应按 2–4 周估，且要有一个熟悉 DRM/KMS 的工程师全职投入。

### 2.5 HDF Display 的接口事实

本机 `/root/oh/device/soc/loongson/ls3a5000/hardware/display` 的源码给出三个硬事实：

- `src/display_device/drm/drm_device.cpp` 的 `DrmDevice::Create()` 写死 `drmOpen("loongson", nullptr)`。走 A 路线必须改成 `"gsgpu"`，否则 HDF 永远打不开 gsgpu 的 card0。
- `src/display_gralloc/drm_allocator.h` 写死 `FILE_PATH = "/dev/dri/card0"`；`display_gralloc_gbm.cpp` 也写死 `g_drmFileNode = "/dev/dri/card0"`。A 路线下 gsgpu 成为 card0，这两处不用改；B 路线下 lsdc 仍是 card0，HDF 也不受影响。
- `hdi_drm_composition.cpp` 用的是通用 `drmModeAtomicAddProperty` / `drmModeAtomicCommit`，依赖 CRTC 的 `OUT_FENCE_PTR`、Plane 的 `FB_ID`/`CRTC_ID`、Connector 的 `CRTC_ID`、CRTC 的 `ACTIVE`/`MODE_ID`。`OUT_FENCE_PTR` 是 DRM 核心在 `DRIVER_ATOMIC` 下自动挂到每个 CRTC 的属性；`gsgpu` 的 `kms_driver.driver_features` 含 `DRIVER_ATOMIC`，`gsgpu_dc_atomic_commit_tail()` 也会 `drm_send_event_locked()` 触发 vblank event。**结构上可对接，但没有跑过，不能写成“已验证”。**

另外，HDF 的 `HdiDrmComposition::SetLayers()` 目前只把 `clientLayer` 放进合成列表，不做 overlay 直出；这降低了对 gsgpu plane 数量的要求，但也意味着 UI 合成仍以 GPU/CPU 客户端合成为主。

## 3. 三条路线的可执行性

### A. 全栈 gsgpu

**做法**：关闭 `CONFIG_DRM_LOONGSON`（或确保 `lsdc` 不绑定 7A36），让 `gsgpu` 接管 7A25 + 7A36；HDF Display 的 `libdisplay_composer_vendor` 改走 `gsgpu` 的 card0/connector。

**优点**：公开树完整；已在本机 6.6.76 `OBJ-7a2000` 构建树实编通过（0 warning/0 error），3D 与显示同一驱动，少一层跨驱动耦合。HDF 侧静态上只差一处 `drmOpen("loongson")` → `"gsgpu"`，其余 `drmMode*` 原子接口、`drmPrimeFDToHandle`、`drmModeAddFB2`、`CREATE_DUMB` 都能对上。

**风险**：

- HDF Display 的 `DrmDevice::Create()` 写死 `drmOpen("loongson")`，不改就永远打不开 gsgpu；改完还要真机跑 connector/EDID/plane 属性；
- 失去 `lsdc` 这条主线显示路径（QEMU 已到 `Run /init`，真机待验）；
- `gsgpu` 的 DC 路径本身有 Y 镜像、部分行不绘制、IBO 未实现、混合负载 GPU fault 等已知缺陷；HDF 桌面会继承这些缺陷；
- 一旦 `gsgpu` probe 失败，屏幕和 GPU 一起黑，调试面更大。

**定位**：按当前公开代码，A 是**最短的 3D 验证路径**；但它是“实验室 3D 验证路径”，不是“产品 UI 路径”。

### B. 3D-only gsgpu + lsdc

**做法**：保留 `lsdc` 负责显示；把 `gsgpu` 的 DC 块（`gsgpu_dc_*`、`gsgpu-dc` PCI driver、`loongson_dc_pdev` 依赖）剥离，只保留 7A25 的 GPU/KMS render 节点。

**优点**：对 OpenHarmony 最干净；HDF Display 不动；显示继续走主线 `lsdc`（QEMU 已到 `Run /init`，真机待验）；GPU 失败不影响点亮。

**难点**：

- 公开导出没有 3D-only 变体；Makefile 明确说它在内部 `runs/scratch/`，未导出；
- `gsgpu_drv.c` 的 `gsgpu_init()` 无条件注册 `gsgpu-dc`；KMS 侧又依赖 `loongson_dc_pdev` 与 `adev->loongson_dc`；
- 不能只删 Makefile 里的 DC 对象，必须处理 probe、IRQ、vga_client、fbdev、电源管理等交叉引用；
- 这是一次真正的驱动裁剪，不是“关一个 Kconfig”。

**建议**：如果目标是产品化，B 是架构上最值得投入的；但它是**独立 port**，不是 P1 的限时 spike。启动条件只有两个：作者公开 3D-only 变体，或你能安排一个熟悉 DRM/KMS 的工程师全职做 2–4 周。两个都没有，就先走 A 拿 3D 基线，或停在 C 的 Linux 对照，不要把 B 写成“顺手改一下”。

### C. 厂商 loonggpu + lsdc

**做法**：保留 `lsdc` 显示；GPU 用厂商 `loonggpu`（或 Loongnix 的 `loonggl` 包）。

**优点**：显示路径改动最小；官方驱动有 3A5000/6000 + 7A2000 支持记录。

**风险**：

- 官方 LoongGPU 1.0.2 **lnd25.1** 页面已写支持 **6.6.52 内核 + Loongnix 25**，比早期 1.0.1 的 4.19/5.4 前进了一步；但本项目是 6.6.76，仍不是官方列出的精确版本。
- 社区资料称 `loonggpu-kernel-dkms 1.0.1-alpha-lnd25.5` 动态支持 6.6/6.12/6.13/6.14；这是社区说法，未在本项目验证。
- 用户态仍是 Linux/glibc 的 `loonggl`；OpenHarmony 的 musl/ABI 不能直接复用，且厂商用户态是否开放源码未确认。
- 许可、可维护性、长期供应链都不如开源栈。

**定位**：C 能证明 3A6000 + 7A2000 的硬件与厂商栈可用，可作为 Linux 侧对照/回退；**它不是 OpenHarmony 3D 主线**，因为用户态 ABI 不匹配。

## 4. 门禁

| 门 | 检查 | 通过条件 | 不通过就停 |
| :--- | :--- | :--- | :--- |
| **S0 静态（已完成）** | `gsgpu` Makefile/对象/PCI 绑定；当前内核符号；HDF `drmOpen` 名称 | 关键符号齐全；冲突点明确；HDF 改名为 `"gsgpu"` 的补丁点已定位；6.6.76 实编通过 | 不进入编译 |
| **S1 Linux 6.6.52** | 3A6000 + 7A2000，A 全栈；或作者公开的 3D-only | `/dev/dri/card0`、`renderD128`、`glmark2-es2` 800×600 通过 | 不进入 6.6.76 |
| **S2 1080p 稳定** | 1920×1080，30 分钟混合负载 | `GPU fault detected` 计数 0；FBO 画面正确；Y 镜像/缺行等显示缺陷单独记账 | 不进入 OpenHarmony |
| **S3 6.6.76** | 同一测试换本项目内核 | probe、1080p、30 分钟均通过（编译已完成） | 回退 C 或暂停 |
| **S4 OpenHarmony** | musl 重建 Mesa/EGL/GLES；A 改 HDF `drmOpen("gsgpu")`，B 保留 `lsdc` | `eglinfo` 能看到 `lg1xx`；RS 能出帧；8 小时 soak | 不写入产品路线 |

**S1 之前不要谈“5–6 倍 UI 提升”。** 作者的 100–206 fps 是 3A5000、800×600、`glmark2-es2`、GLSHIM surfaceless 的结果，不是 OpenHarmony 1080p UI 的帧率。

### 4.1 只读门禁（2026-12-11）

新增 `scripts/loongarch/check-gsgpu-module.sh`，检查 ELF 架构、`vermagic`、`depends` 对应的 `CONFIG_*`、`CONFIG_DRM_LOONGSON` 是否关闭、`CONFIG_FB_EFI` 回退。实跑结果：

- 对 P0 `release/7a2000-stage1-boot-20261209/kernel.config`：**3 FAIL**——`gpu-sched` 缺 `CONFIG_DRM_SCHED`、`drm_buddy` 缺 `CONFIG_DRM_BUDDY`、`CONFIG_DRM_LOONGSON=y` 仍开；`drm_ttm_helper`/`regmap-i2c`/`FB_EFI` PASS。
- 对测试配置 `kernel-gsgpu-test.config` 与重编 `gsgpu.ko`：**PASS（0 FAIL, 0 WARN）**；六个依赖全 PASS，`CONFIG_DRM_LOONGSON` 未开启，`CONFIG_FB_EFI=y`。
- 测试配置片段 `scripts/loongarch/gsgpu-test.config` 已用 P0 `kernel.config` + `olddefconfig` 实测复现 11 个关键项，说明可重放；它用 `CONFIG_DRM_AMDGPU=m` 作为三个隐藏符号的 select 载体，不用于 P0。

## 5. 风险与未验证

| 项 | 状态 | 说明 |
| :--- | :--- | :--- |
| 仓库整体许可 | **风险** | 根目录无 `LICENSE`；组件级 MIT/GPL-2.0；不能默认整仓可按 MIT 使用 |
| CP 固件 `lg100_cp.bin` | **风险** | 41,600 B，EULA 允许未修改再分发；OpenHarmony 是否落在 Linux-derived 范围需法务确认 |
| 可执行二进制 | **已补** | README 未导出二进制；本机已实编出 `gsgpu.ko`（36 MB，含 debug_info） |
| 内核版本 | **测试内核已编，未上机** | 目标 6.6.76；`#3` EFI 28,587,008 B；`vermagic` 一致；未 `insmod`、未 probe |
| 模块依赖 | **六模块已备，P0 仍阻断** | `depends=drm_ttm_helper,gpu-sched,drm_buddy,ttm,regmap-i2c`；六模块已进 `system-gsgpu-test.img`；P0 `kernel.config` 仍缺 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM`，不能直接加载 |
| 配置漂移 | **测试配置已收敛** | 测试 `.config` 的 11 个关键项与 `gsgpu-test.config` 复现结果一致；P0 发布配置仍不同，不能混用 |
| 模块打包 | **已准备，未上机** | `release/gsgpu-prep-20261211/` 六模块、`modules.load`、加载/卸载脚本、门禁、`system-gsgpu-test.img`、`efi-gsgpu-test.img`、`flash-test/` 均已备；未加 init 自动加载 |
| QEMU 引导 | **未通过/不适用** | `-kernel` 直载进 UEFI Shell；直挂 EFI 镜像因 superfloppy 无分区表停在 GRUB `no such partition`；不能作为内核失败证据 |
| 3A6000 | **未验证** | 作者 3A5000；CPU 侧应相近，但内存/PCIe/固件仍需真机验证 |
| HDF Display 兼容 | **结构核对通过，未运行** | `drmOpen` 名称是硬编码点；`OUT_FENCE_PTR` 由核心创建；connector/plane 属性未真机跑 |
| OpenHarmony ABI | **未验证** | 作者 glibc 2.36；OpenHarmony 通常是 musl，不能直接复用 `.so` |
| 官方“仅能亮机” | **UNVERIFIED** | 未找到可核原文；本机只能证明 display/gralloc/composer 骨架存在，不能证明 3D 路径 |

## 6. 下一步

1. **不碰 P0 主线**：`25` 的真机首启仍是最高优先级；图形研究不进 `7a2000_boot_defconfig` 的发布配置。
2. **A 已到“可刷机”**：测试内核 #3 与六模块已备，`system-gsgpu-test.img` 已注入六模块，`efi-gsgpu-test.img` 与 `flash-test/` 已备。下一步不是继续编，而是按 `25` 的 Live USB 流程刷入 `flash-test/`，串口执行 `sh /system/lib/modules/gsgpu/load-gsgpu.sh`；看六模块、`/dev/dri/card0`、`renderD128` 是否出现，再跑 `glmark2-es2` 800×600。**这一步不通过，A 就停。**
3. **B 单独立项**：只有作者公开 3D-only 变体，或你能安排专职 DRM 工程师时，才启动 render-only 端口；先写“要改的文件 + 验证用例”，不要直接动 `7a2000_boot_defconfig`。
4. **C 只做对照**：如需证明硬件/厂商栈，可在 Linux 上跑 `loonggpu` 1.0.2 lnd25.1；不把它当 OpenHarmony 用户态方案。
5. **HDF 改名放到上机之后**：A 路线把 `DrmDevice::Create()` 的 `"loongson"` 改为 `"gsgpu"`；B 路线保持 `lsdc`，不动 HDF。任何情况下都先用 `modetest`/`eglinfo` 验证，再改 HDF。

---

**一句话**：`gsgpu` 的公开树是“显示 + GPU 全栈”，不是“GPU 补丁”；B 也不是“裁剪 DC”，而是把 `gsgpu` 再端口成 render-only。短期拿 3D 帧走 A，产品级 UI 才值得为 B 立项，C 只做 Linux 侧对照。

## 7. 上机前测试包（内核 + 六模块）

`release/gsgpu-prep-20261211/` 是给 3A6000 + 7A2000 做首次 `gsgpu` probe 的测试包，**不是 P0 发布包**。

**内容**

- `vmlinux-gsgpu-test.efi`：测试内核 EFI，28,587,008 B，`PE32+ EFI`，`#3 SMP Fri Dec 11 14:10:24 CST 2026`；SHA256 `29e24046f1f33a2fd64839694a7b8a74c06c5c6127a5bc1a569a93d70086636c`。
- `efi-gsgpu-test.img`：P0 `efi-7a2000-nvme.img` 的副本，已用 `mcopy` 把 `/vmlinux.efi` 替换为测试内核；SHA256 `4a82033555f97c2b132e4c2a9cdd2d5efd69e0db7869bd881078af6e82331cdc`。
- `kernel-gsgpu-test.config`：测试内核完整 `.config`；`System-gsgpu-test.map`：对应 `System.map`。
- `modules/`：`gsgpu.ko`、`ttm.ko`、`drm_buddy.ko`、`gpu-sched.ko`、`drm_ttm_helper.ko`、`regmap-i2c.ko`；`gsgpu.ko` 36 MB，含 debug_info。
- `modules.load`：`ttm` → `drm_buddy` → `gpu-sched` → `drm_ttm_helper` → `regmap-i2c` → `gsgpu`。
- `load-gsgpu.sh`：设备端按序 `insmod`，已加载跳过，失败即停并打印 `dmesg` 关键行。
- `unload-gsgpu.sh`：反序 `rmmod`。
- `check-gsgpu-module.sh`：主机侧只读门禁，检查 ELF/vermagic/depends/`DRM_LOONGSON`/`FB_EFI`。
- `system-gsgpu-test.img`：P0 `system.img` 的副本，已把六个模块与两个脚本注入 `/system/lib/modules/gsgpu/`；未加 init 自动加载。
- `flash-test/`：硬链接测试刷机目录，按 P0 `flash.sh` 的 `name.img` 约定放好 `efi.img`/`ramdisk.img`/`system.img`/`vendor.img`/`userdata.img` 与测试 `vmlinux.efi`，另附刷机命令与串口检查项；硬链接不额外占空间。
- `SHA256SUMS`：17 个文件全部 `OK`（含两个镜像与测试内核）。

**测试内核**

- 构建树：`/root/oh/out/kernel/OBJ-7a2000-boot/linux-6.6`；`ARCH=loongarch`、LoongArch GCC 14.1.0。
- 关 `CONFIG_DRM_LOONGSON`；`CONFIG_DRM_AMDGPU=m` 带起 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM_HELPER`；`CONFIG_DRM_AMDGPU_USERPTR=y` 带起 `HMM_MIRROR`；保留 `CONFIG_FB_EFI=y`。
- **关键副作用**：关掉 `lsdc` 后 `CONFIG_DRM_TTM` 从 `=y` 变成 `=m`，因此测试包必须多带一个 `ttm.ko`；`drm_ttm_helper.ko` 的 `depends` 里会多出 `ttm`。
- `gsgpu.ko` 已对新测试内核重编，`depends=drm_ttm_helper,gpu-sched,drm_buddy,ttm,regmap-i2c`；门禁 `PASS（0 FAIL, 0 WARN）`。

**已验证**

- 已用 mock `insmod` 跑装载脚本：实际顺序就是 `ttm.ko` → `drm_buddy.ko` → `gpu-sched.ko` → `drm_ttm_helper.ko` → `regmap-i2c.ko` → `gsgpu.ko`；mock `rmmod` 验证卸载为严格反序。
- 系统镜像注入后 `e2fsck -fn` 干净（539 inodes、84817/393215 blocks）；九个文件从镜像 `dump` 后哈希与包内源文件一致；目录/文件 `security.selinux=u:object_r:system_lib_file:s0`。
- 已用 P0 `kernel.config` 追加 `scripts/loongarch/gsgpu-test.config` 后跑 `olddefconfig`，复现出的 11 个关键项与 `kernel-gsgpu-test.config` 完全一致（含 `DRM_LOONGSON` 关、`DRM_TTM=m`、`HMM_MIRROR=y`）；说明片段不是事后描述，而是可重放的构建入口。
- 用 `mcopy` 从 `efi-gsgpu-test.img` 取回 `/vmlinux.efi`，SHA256 与 `vmlinux-gsgpu-test.efi` 完全一致（`29e24046...636c`）；`System-gsgpu-test.map` 中无 `lsdc`/`loongson_drm` 符号，符合测试内核关 `DRM_LOONGSON` 的口径。
- 没有在真机 `insmod`，没有 probe，没有 `glmark2-es2`；也没有用 QEMU 成功引导测试内核。QEMU `-kernel` 直载进入 UEFI Shell，不能当证据；直挂 `efi-gsgpu-test.img` 时 EDK2 能启动 GRUB，但该镜像是无分区表的 FAT32 superfloppy，GRUB 的 `(hd0,gpt1)` 前缀报 `no such partition`，停在 `grub rescue>`。P0 `flash.sh` 是挂载 EFI 分区后复制 `vmlinux.efi`/`ramdisk.img` 到 p1，不是整盘 dd，所以这个 QEMU 结果不能判内核失败。

**系统镜像**

- 基线：原 P0 `system.img`，SHA256 `f441a03c31a0b83a28fb0aa9bffabc68ce3056c1b329f10b937d773484cd27ff`；原文件未修改。
- 新镜像：`release/gsgpu-prep-20261211/system-gsgpu-test.img`，SHA256 `eccc3864385f4dd35b3d87e2b53c0e02ec89c71612ae38bc4ca29616e9cecb04`。
- 镜像内路径：`/system/lib/modules/gsgpu/`；`.ko` 与 `modules.load` 模式 0644，脚本 0755。
- 没有加 init 自动加载 cfg；镜像启动不会自动 `insmod`，模块在 P0 内核下保持惰性。刷入后手动执行 `sh /system/lib/modules/gsgpu/load-gsgpu.sh`。
- 这个镜像只解决“模块随系统镜像到位”，不解决 P0 内核缺 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM` 的问题；必须同时刷测试内核才能 probe。

**上机前置**

1. 用 `vmlinux-gsgpu-test.efi` 替换 EFI 分区的 `/vmlinux.efi`，或直接用 `efi-gsgpu-test.img`；P0 的 `kernel.config` 不满足。
2. 模块传输有三条：刷入 `system-gsgpu-test.img` 后走 `/system/lib/modules/gsgpu/`；或把包放到 `/data/gsgpu-modules/`（保留 `modules/` 子目录）；或重打包进 `vendor.img` 的 `/vendor/lib/modules/`。
3. 串口/root shell 执行 `/system/lib/modules/gsgpu/load-gsgpu.sh`（若用 `/data` 则换成对应路径）；若 `insmod` 报 `avc: denied`，先定位是 `shell` 还是 `init` 域，实验室可临时 `setenforce 0`，但不进发布镜像。
4. 只有 `lsmod` 出现六个模块、`/dev/dri/card0` 与 `renderD128` 出现，才谈 `glmark2-es2`。

**不能做**：不要把本包直接塞进 P0 `vendor.img` 就上电。P0 内核没有 `DRM_SCHED`/`DRM_BUDDY`/`DRM_TTM` 模块，且 `lsdc` 会先绑定 7A2000；`vermagic` 相同不等于能加载。

## 8. 来源

- `leesin872/lg110-open-gpu`：<https://github.com/leesin872/lg110-open-gpu>
- `KNOWN-ISSUES.md`：<https://raw.githubusercontent.com/leesin872/lg110-open-gpu/main/KNOWN-ISSUES.md>
- 龙芯 LoongGPU 1.0.2 lnd25.1 发布页（6.6.52）：<https://www.loongnix.cn/zh/loonggpu/2026/06/28/loonggpu-1.0.2-lnd25.1-released/>
- 龙芯 LoongGPU 1.0.1 lnd.4 发布页（4.19/5.4）：<https://www.loongnix.cn/zh/loonggpu/2025/02/11/loonggpu-1.0.1-lnd.4-released/>
- 社区 DKMS 说明（6.6/6.12/6.13/6.14）：<https://lauosc.cn/d/538>
- 龙芯 7A2000 产品页：<https://www.loongeco.cn/product/217>
- 本机 HDF Display：`/root/oh/device/soc/loongson/ls3a5000/hardware/display/src/display_device/drm/drm_device.cpp`、`src/display_device/drm/hdi_drm_composition.cpp`、`src/display_gralloc/drm_allocator.h`、`src/display_gralloc/display_gralloc_gbm.cpp`
- 本机发布包：`release/7a2000-stage1-boot-20261209/7a2000_boot_defconfig`、`kernel.config`、`System.map`
