# 22 · `loongpc` / `7a2000` 路线可行性审计：有桌面壳，HDF 还是 RK3568 模板

> 版本：v1.0（2026-12-07）
> 目标：回答一个具体问题——**能不能直接把 `ohos-pc` 分支的 `7a2000` + `loongpc` 拉进来，编出 3A6000 桌面镜像？**
> 方法：逐文件核对板级目录、产品配置、HDF 配置、内核构建脚本，不靠目录名判断“有没有”。
> 标注：`[公开]` 公开分支；`[本机]` 本机源码/脚本实测；`[推断]` 基于前两者的判断。

---

## 0. 结论

**不能直接切。** `ohos-pc` 不是“成品 BSP”，而是“PC 桌面外壳 + 未板级化的 HDF 模板”。

三个硬阻断，按严重度排序：

1. **HDF 配置是 Rockchip RK3568 模板，不是龙芯配置。** `loongpc/hdf_config/khdf/hdf.hcs` 的 root module 是 `rockchip,rk3568_chip`；`device_info.hcs` 里 watchdog/RTC/UART/SPI 的 `deviceMatchAttr` 是 `rockchip_rk3568_*`；Wi-Fi 配置是 AP6275S / Hi3881。**这不是 `loongpc` 独有，`ls3a5000` 也是同一套模板。**
2. **`7a2000_standard_defconfig` 缺失。** `7a2000/kernel/build_kernel.sh` 明确要求 `kernel/linux/config/${KERNEL_VERSION}/arch/loongarch/configs/7a2000_standard_defconfig`；当前树只有 `ls3a5000_standard_defconfig`。已生成机械候选（见 9），但它与 `ls3a5000` 字节相同，不是厂商 7a2000 配置。
3. **`fstab.7a2000` 全文注释，`init.7a2000.cfg` 仍是 HiSilicon/Mali/ISP 模板。** fstab 非注释行为 0；init 里还有 `hisi_inno_phy`、`mali0`、`ispserver`、`mmcblk0p2`、`ttyAMA2`、`ttyS8`、`rtkbt_dev`。

`[公开+本机]` 置信度 9/10。

**判断**：路线 B 的“桌面组件”是真的，“板级适配”是假的。它比路线 A 多的是 ArkUI/Display HDI/Mesa，不是多了一套可用的龙芯 HDF。`[推断]` 置信度 8/10。

---

## 1. 资产盘点：哪些是真的，哪些是壳

### 1.1 `7a2000` 板级目录（`device_board_loongson` / `public/ohos-pc`）

| 资产 | 内容 | 判断 |
| :--- | :--- | :--- |
| `7a2000/display/` | DRM/fbdev Display HDI、composer、gralloc、drm_connector/crtc/plane | **真资产**，不是空壳；但未实编 |
| `7a2000/gpu/` | `libEGL`、`libGLESv2`、`libgbm`、`libLLVM-15`、`radeonsi_dri`、`kms_swrast_dri` | **真预编译库**；面向 Mesa/AMD 路径的痕迹明显 |
| `7a2000/kernel/` | `build_kernel.sh`、`make-kernel.sh`、`make-efi-image.sh`、`ohos_efi/` | **可复用**，但缺 defconfig |
| `7a2000/updater/` | `fstab.updater`、`init.cfg`、`init.7a2000.usb.cfg`、签名证书 | **可复用**，需按真机分区改 |
| `7a2000/bootanimation/` | 1920×1080、720×1280 开机动画 | **可复用** |
| `7a2000/cfg/` | `fstab.7a2000`、`init.7a2000.cfg`、`init.7a2000.usb.cfg` | **模板**，见 0.3 |

`[公开]` 置信度 9/10。

### 1.2 `loongpc` 产品（`vendor_loongson` / `public/ohos-pc`）

`loongpc/config.json` 是一个标准系统 PC 产品：

- `product_name: loongpc`
- `board: 7a2000`
- `device_build_path: device/board/loongson/7a2000`
- `build_selinux: true`、`build_seccomp: true`
- `api_version: 8`
- `enable_ramdisk: true`

组件覆盖：

- ArkUI：`ace_engine`、`ui_appearance`
- 图形：`graphic_2d`、`graphic_surface`、`graphic_3d`、`vulkan-loader`、`vulkan-headers`
- HDF：`drivers_peripheral_display`、`drivers_peripheral_audio`、`drivers_peripheral_codec`、`drivers_peripheral_wlan`、`drivers_interface_ril`、`hdf_core`
- 通信：`netmanager_ext`、`bluetooth_service`、`wifi`
- 多媒体：`audio_framework`
- 其他：`castplus`、`tee_client`、`usb_manager`、`hiview`

`[公开]` 置信度 9/10。

### 1.3 结论：桌面栈是真的，板级配置不是

`7a2000/display` 和 `7a2000/gpu` 的存在说明**有人认真做过 7A2000 的显示/图形用户态**；但 `loongpc/hdf_config` 和 `ls3a5000/hdf_config` 说明**内核侧 HDF 配置没有跟着板级化**。这两件事不矛盾：Display HDI 可以走 DRM 用户态，不依赖 HDF platform 节点；但音频、USB、UART、SPI、Watchdog 这些 HDF 设备会受影响。

`[推断]` 置信度 8/10。

---

## 2. 核心发现：HDF 配置是 RK3568 模板，两条产品线都一样

### 2.1 直接证据

`vendor/loongson/loongpc/hdf_config/khdf/hdf.hcs`：

```text
root {
    module = "rockchip,rk3568_chip";
}
```

`vendor/loongson/loongpc/hdf_config/khdf/device_info/device_info.hcs`：

```text
deviceMatchAttr = "rockchip_rk3568_watchdog_0";
deviceMatchAttr = "rockchip_rk3568_rtc";
deviceMatchAttr = "rockchip_rk3568_uart_0";
deviceMatchAttr = "rockchip_rk3568_uart_1";
deviceMatchAttr = "rockchip_rk3568_uart_3";
deviceMatchAttr = "rockchip_rk3568_spi_0";
...
```

`vendor/loongson/ls3a5000/hdf_config/khdf/hdf.hcs` 也是：

```text
root {
    module = "rockchip,rk3568_chip";
}
```

`[本机]` 置信度 10/10。

### 2.2 残留计数

用 `scripts/loongarch/audit-loongson-hdf-template.sh` 扫 `vendor/loongson`：

| 标记 | 命中文件数 | 含义 |
| :--- | ---: | :--- |
| `rockchip` | 6 | root module、device_info、platform 配置 |
| `rk3568` | 7 | UART/SPI/Watchdog、Wi-Fi 配置 |
| `hi3881` | 1 | HiSilicon Wi-Fi 芯片配置 |
| `ap6275` | 5 | AP6275S Wi-Fi 芯片配置 |
| `hisi` | 7 | HiSilicon 平台/测试配置 |
| `mali` | 0 | 当前 HDF 配置里没有 Mali |
| `ispserver` | 0 | HDF 配置里没有，但 `init.7a2000.cfg` 里有 |

`[本机]` 置信度 9/10（脚本只扫 `*.hcs/*.hcb/*.gn/Makefile`，计数是文件数，不是行数）。

### 2.3 这意味着什么

HDF 的 `deviceMatchAttr` 是**按字符串匹配设备节点**的。RK3568 的 `rockchip_rk3568_uart_0` 在 Loongson 上不会匹配到任何设备；HDF 不会“自动识别这是龙芯然后换驱动”。结果不是内核 panic，而是：

- HDF platform 的 UART/SPI/Watchdog/RTC 节点加载失败；
- 依赖这些节点的音频、USB、传感器、Wi-Fi 服务起不来；
- 系统可能仍能到 shell，但 `hdf_devmgr` 设备列表缺项，桌面/外设功能不可用。

`[推断]` 置信度 7/10（具体失败形态要在真机 `dmesg` / `hdf_devmgr` 看）。

### 2.4 这解释了为什么路线 A 能跑、路线 B 不能直接跑

- 路线 A 的 `ls3a5000_min` 在 QEMU 中已跑通“内核 → init → shell → 五层 SA”，不依赖 HDF 音频/Wi-Fi/USB，所以 HDF 模板问题被掩盖；这不等于真机 HDF 可用。
- 路线 B 的 `loongpc` 目标是桌面，必须依赖 HDF 音频、USB、Wi-Fi、显示；HDF 模板问题会集中暴露。

`[推断]` 置信度 8/10。

---

## 3. 其余硬缺口

### 3.1 `7a2000_standard_defconfig` 缺失

`7a2000/kernel/build_kernel.sh` 的路径是硬编码：

```bash
DEFCONFIG_PRODUCT_FILE=${HARMONY_CONFIG_PATH}/arch/loongarch/configs/${DEVICE_NAME}_standard_defconfig
```

当 `DEVICE_NAME=7a2000` 时，要求：

```text
kernel/linux/config/linux-6.6/arch/loongarch/configs/7a2000_standard_defconfig
```

当前树只有 `ls3a5000_standard_defconfig`。这不是“配置写错”，是文件不存在。`[本机]` 置信度 10/10。

### 3.2 fstab 为空

`7a2000/cfg/fstab.7a2000` 非注释行为 **0**。`base/startup/init/services/etc/init.cfg` 的 `pre-init` 会执行：

```text
mount_fstab /vendor/etc/fstab.${ohos.boot.hardware}
```

如果 `ohos.boot.hardware=7a2000`，它会读一个空 fstab，system/vendor 不会按预期挂载。`[公开+本机]` 置信度 8/10（是否必然启动失败取决于其他挂载兜底，但这是首启前必须确认的点）。

### 3.3 init 是 HiSilicon/ISP 模板

`7a2000/cfg/init.7a2000.cfg` 仍有：

```text
write /sys/kernel/debug/hisi_inno_phy/role peripheral
chmod 777 /dev/ttyAMA2
chown blue_host blue_host /dev/ttyS8
chmod 777 /dev/rtkbt_dev
chmod 666 /dev/mali0
chown update update /dev/block/mmcblk0p2
start ispserver
```

这些节点在 3A6000/7A2000 上不一定存在；`start ispserver` 会尝试拉起一个没有对应硬件的服务。`[本机]` 置信度 9/10。

### 3.4 `loongpc` 没有枢元子系统

`loongpc/config.json` 的 `subsystems` 里没有 `shuyuan`。要承载五层 SA，需要：

- 用 `scripts/loongarch/port-product-shuyuan.sh` 把八个枢元组件接进 `loongpc/config.json`；
- 确认 `loongpc` 的 `build_selinux: true` 下，枢元 `.te` / `file_contexts` 能进策略；
- 重新编 `system.img` / `vendor.img`，再验 `shuyuan_status`。

`[本机]` 置信度 9/10。

### 3.5 GPU 预编译库有潜在 GN 冲突

`7a2000/gpu/BUILD.gn` 里：

```text
ohos_prebuilt_shared_library("radeonsi_dri") {
  symlink_target_name = [ "libgallium_dri.so" ]
}
ohos_prebuilt_shared_library("kms_swrast_dri") {
  symlink_target_name = [ "libgallium_dri.so" ]
}
```

两个 target 都往同一安装路径写 `libgallium_dri.so` 符号链接，GN 可能报“multiple rules generate”。这不是已实编结论，只是静态审计发现的风险。`[推断]` 置信度 6/10。

---

## 4. 如果要做路线 B，按这个顺序，不要跳步

### Stage 0：隔离工作树（0.5 天）

不要在当前 `/root/oh` 上直接 checkout `ohos-pc`。单独建一个 worktree / 源码树：

```bash
# 只拉两个仓库的 ohos-pc 分支做审计
cd /root/oh/device/board/loongson
git worktree add /root/oh-pc-bsp/device_board_loongson public/ohos-pc

cd /root/oh/vendor/loongson
git worktree add /root/oh-pc-bsp/vendor_loongson public/ohos-pc
```

目标：先让 `7a2000` 和 `loongpc` 能被 `git show` / `grep` 访问，不污染当前可构建的 `ohos-main` 树。

### Stage 1：只编内核（1–2 天）

1. 从 `loongson3_defconfig` 生成候选 `7a2000_standard_defconfig`（已做，见 9；它是机械候选，不是厂商配置）；
2. 对比 `ls3a5000_standard_defconfig`，确认 `DRM_LOONGSON`、`FB_EFI`、`BLK_DEV_NVME`、`SATA_AHCI`、`R8169`、`SND_HDA_INTEL`、`USB_XHCI_HCD` 等关键项；
3. 只跑 `7a2000/kernel/build_kernel.sh`，目标是产出 `vmlinux.efi` 和 `efi.img`，不碰用户态。

**通过标准**：内核编过，`vmlinux.efi` 是 PE32+ EFI，`efi.img` 里有 `EFI/BOOT/bootloongarch64.efi`。这一步不证明能启动，只证明配置和补丁链能走通。

### Stage 2：最小启动到 shell（3–5 天）

1. 用真机事实重写 `fstab.7a2000`（至少 system/vendor/data；`wait,required` 只给必须分区）；
2. 删掉 `init.7a2000.cfg` 里的 `hisi_inno_phy`、`mali0`、`ispserver`、`mmcblk0p2`、`ttyAMA2`、`ttyS8`、`rtkbt_dev`；
3. 加串口 console；
4. 用 `loongpc` 的 `system.img` + `vendor.img` + `userdata.img` 做最小启动。

**通过标准**：串口能看到内核日志，init 起来，system/vendor 挂上，能进 shell。**不要在这一步接桌面。**

### Stage 3：HDF 板级化（1–2 周，最大变量）

按下面顺序替换，不要一次全改：

| 顺序 | 文件 | 动作 |
| ---: | :--- | :--- |
| 1 | `loongpc/hdf_config/khdf/hdf.hcs` | root module 从 `rockchip,rk3568_chip` 改为龙芯模块名；具体名字以 HDF/HCS 规范为准，不猜 |
| 2 | `loongpc/hdf_config/khdf/device_info/device_info.hcs` | 删除/替换 `rockchip_rk3568_*` 的 watchdog/RTC/UART/SPI 节点 |
| 3 | `loongpc/hdf_config/khdf/platform/rk3568_*.hcs` | 换成 7A2000 的 UART/SPI/Watchdog 配置，或先禁用 |
| 4 | `loongpc/hdf_config/khdf/wifi/*` | AP6275S/Hi3881 配置与 7A2000 内置 PHY 不符；先禁用 HDF Wi-Fi，走 `wifi_feature_non_hdf_driver` |
| 5 | `loongpc/hdf_config/khdf/audio/*` | HDA codec 配置要按真机 codec 重写；不要沿用 RK3568 的 I2S/DMA 节点 |
| 6 | `loongpc/hdf_config/khdf/camera/*`、`sensor/*`、`vibrator/*` | 没有对应硬件的，先整目录裁掉，避免 HDF 加载失败 |
| 7 | `loongpc/hdf_config/uhdf/device_info.hcs` | 删除 `sample_host`，保留实际需要的 Bluetooth/USB/audio |

**通过标准**：`hdf_devmgr` 能列出预期设备；`dmesg` 无 HDF 匹配失败刷屏；音频/USB 至少一个外设可用。

### Stage 4：显示与 GPU（1–2 周）

1. 先用 `modetest` / `/sys/class/drm` 确认 lsdc 连接器和分辨率；
2. 再接 `7a2000/display` 的 Display HDI；
3. 最后接 `7a2000/gpu` 的 Mesa；先 `kms_swrast` 软渲染点亮，再试 `radeonsi`（如果确有 AMD 独显）；
4. 开机动画最后接，避免把显示问题和 bootanimation 问题混在一起。

**通过标准**：HDMI/VGA 点亮，`glxinfo -B` / `es2_info` 能出 renderer；不强求 3D 性能。

### Stage 5：枢元五层 + SELinux（3–5 天）

1. `port-product-shuyuan.sh` 接 `loongpc`；
2. `build_selinux: true` 下重编；
3. permissive 验五层注册，再 enforcing；
4. `shuyuan_status` / `shuyuan_demo_client` 真机跑通。

**通过标准**：五层 `present=5 ready=5`，跨 SA demo `final=done`，新增类型 AVC 0。

### Stage 6：桌面体验（1–2 周）

ArkUI 桌面、设置、文件管理器、浏览器；这一步才谈“能不能当桌面用”。

---

## 5. 工作量与风险

| 阶段 | 粗估 | 主要风险 |
| :--- | :--- | :--- |
| Stage 0–1 | 2–3 天 | defconfig 与 6.6 源码/补丁是否匹配 |
| Stage 2 | 3–5 天 | fstab/init 改错导致挂载失败；没有串口则难定位 |
| Stage 3 | 1–2 周 | HDF 板级化是最大变量；没有 7A2000 HCS 参考 |
| Stage 4 | 1–2 周 | Display HDI 与 5.1/6.1 接口漂移；Mesa ABI |
| Stage 5 | 3–5 天 | SELinux 策略、SA 依赖 |
| Stage 6 | 1–2 周 | 桌面组件缺件、性能 |

**总计**：到 shell 约 1 周；到“能用的桌面”约 6–10 周。`[推断]` 置信度 5/10（没有真机事实，估算只能当量级）。

**最大风险不是代码，是“没有 7A2000 的 HDF 参考配置”。** 公开仓库里 `ls3a5000` 和 `loongpc` 用的是同一套 RK3568 模板，说明厂商也没有把 7A2000 HDF 配置放出来。要自己写，必须有真机寄存器/引脚/ACPI 事实，否则就是猜。

---

## 6. 现在能做的三件事

1. **跑板级事实采集**：`scripts/loongarch/collect-3a6000-board-facts.sh`，拿回 `board-facts-*.tar.gz`。
2. **跑 HDF 模板审计**：`scripts/loongarch/audit-loongson-hdf-template.sh vendor/loongson`，先确认当前树到底有多少 RK3568 残留。
3. **做 Stage 1 的内核 spike**：只生成 `7a2000_standard_defconfig` 候选，只编内核，不碰用户态。通过后再决定要不要进 Stage 2。

---

## 7. 置信度

| 判断 | 置信度 | 说明 |
| :--- | :--- | :--- |
| `loongpc` 有完整桌面组件 | 9/10 | `config.json` 与目录均已核实 |
| `loongpc` HDF 配置是 RK3568 模板 | 10/10 | `hdf.hcs` 与 `device_info.hcs` 直接可见 |
| `ls3a5000` 也是同一套 HDF 模板 | 10/10 | 本机 `vendor/loongson/ls3a5000` 直接可见 |
| HDF 模板会导致外设不可用 | 7/10 | 匹配失败是确定的；具体失败形态需真机 |
| `loongpc` 不能直接编 | 9/10 | 缺 defconfig、fstab 空、HDF 模板 |
| 路线 B 到桌面 6–10 周 | 5/10 | 无真机事实，只能给量级 |

---

## 8. 一句话

**`loongpc` 不是“3A6000 的成品 BSP”，而是“RK3568 HDF 模板 + 龙芯显示/GPU 用户态 + 一套 PC 产品配置”。它能证明社区做过桌面，但不能证明这套桌面在 3A6000 上跑通过。**

---

## 9. Stage 1.1 实测：`7a2000_standard_defconfig` 是机械候选

### 9.1 已生成

用改造后的 `scripts/loongarch/make-6.6-board-defconfig.sh /root/oh 7a2000` 生成：

```text
/root/oh/kernel/linux/config/linux-6.6/arch/loongarch/configs/7a2000_standard_defconfig
```

结果：

```text
2202 行
sha256 915521e14efba6e3324d8ccfa421b44dee10dc8720e914556d46b9aee21d901e
与 ls3a5000_standard_defconfig 字节相同（cmp -s 通过）
```

`[本机]` 置信度 10/10。

### 9.2 这说明什么

- **defconfig 缺件是机械问题，不是配置难题。** 公开树里没有独立的 7A2000 内核配置；`loongson3_defconfig`、`ls3a5000_standard_defconfig`、本次 `7a2000_standard_defconfig` 是同一份 2202 行配置。
- **它只移除“文件不存在”这一层阻断。** 它不证明 7A2000 的显示/GPU/音频/网卡全部覆盖；这些仍要靠真机事实裁剪。
- **真正的风险仍在 HDF/fstab/init**，不在内核 config 入口。

### 9.3 一个构建顺序坑

直接跑 `make ARCH=loongarch O=/tmp/... 7a2000_linux_defconfig` 会失败：

```text
fs/Kconfig:54: can't open file "fs/proc/memory_security/Kconfig"
fs/Kconfig:132: can't open file "fs/code_sign/Kconfig"
```

这不是 defconfig 内容错误，而是因为 `build_kernel.sh` 在配置前会先跑 `apply_hideaddr.sh`、`apply_code_sign.sh` 等模块脚本，把 `memory_security`、`code_sign` 等目录以符号链接方式挂进内核源码。**裸 `make defconfig` 不会做这一步，所以不要用它来判断配置是否有效。**

正确顺序是：

1. 跑 `7a2000/kernel/build_kernel.sh`（它会先 `patch_hdf.sh`，再 apply 各模块，再复制 defconfig）；
2. 或者手工按 `build_kernel.sh` 的顺序 apply 模块脚本，再跑 `make defconfig`。

`[本机]` 置信度 9/10。

### 9.4 结论

Stage 1 的“配置入口”已经打通到“有候选文件”这一步；下一步是**在隔离 worktree 里用 `build_kernel.sh` 真正编一次内核**，而不是继续在配置文件名上打转。HDF 板级化仍然是路线 B 的主战场。
