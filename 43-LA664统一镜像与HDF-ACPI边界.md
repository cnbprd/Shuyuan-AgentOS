# 43 · LA664 统一镜像与 HDF/ACPI 边界

> 日期：2026-12-16
>
> 性质：对“一镜像全平台（龙芯 LA664 家族）”路线的可行性裁决与阶段门禁。本文不替代 `23-7a2000-Stage1内核验证.md` 的构建记录，也不替代 `38-真机路线与优先级.md` 的 P0 执行清单。
>
> 关联：`21-3A6000板级BSP路线判断.md`、`22-loongpc路线可行性审计.md`、`23-7a2000-Stage1内核验证.md`、`25-3A6000硬件配置与刷机基线.md`、`38-真机路线与优先级.md`。

## 1. 结论先行

**内核层“一份配置覆盖 LA664 家族”这一步已经成立，但只到“同一颗内核镜像能引导”这一层。**

2026-12-16 已把 `7a2000_boot_defconfig` 复制为 `loongarch64_la664_defconfig`，加三行来源注释，解析后的 `.config` 与旧配置逐字节相同；用这份配置做增量构建，`make vmlinux.efi` 退出码 0；QEMU `virt/la464` + EDK2 启动到 `Run /init` 与 OpenHarmony init 第一阶段。

**但“一镜像全平台”在 OpenHarmony 侧还有三道硬边界：**

1. **没有“3A6000 QEMU”这回事。** 现有 QEMU 8.1.5 只有 `la464` CPU 模型和 `virt` 机器，不是 3A6000 板级模型。QEMU 只能证明内核镜像本身可引导，不能证明 7A2000 芯片组、Ti600 NVMe、UEFI 固件行为。
2. **HDF 不是 ACPI HID 匹配。** HDF 设备由 HCS 的 `deviceMatchAttr` 静态匹配，HCB 从 `/system/etc/hdfconfig` 或 `/vendor/etc/hdfconfig` 加载；当前 `ls3a5000` 的 HDF 根节点仍是 `module = "rockchip,rk3568_chip"`，并 include `rk3568_uart/watchdog/spi`。把 `rockchip_rk3568_*` 改成龙芯字符串，只是“换名字”，不是“按 ACPI 发现”。
3. **当前不是“三分板”，而是“单板硬编码”。** `device/board/loongson` 下只有 `ls3a5000`，没有 `2k3000`、`3a6000`；`loongpc` 在另一分支，不在当前 manifest。没有三份板级目录可收敛，真正要做的是把这一份 `ls3a5000` 的产品名、分区号、HDF 模板从代码里拆出来。

## 2. 四层归一化的现实版本

| 层 | 目标 | 现实做法 | 不能宣称 |
| :--- | :--- | :--- | :--- |
| 内核 | 一份 LA664 通用 defconfig | 已做：`loongarch64_la664_defconfig`；11 个启动关键项 `=y`；QEMU 引导通过 | 不能宣称 3A6000/3B6000 板级已通过 |
| HDF | 按 ACPI HID 动态绑定 | 短期：一份 `vendor.img` 内预置多套 HCS 变体，早期 init 按 ACPI OEM ID / DSDT 指纹选一套；中期再评估 HDF ACPI bus manager | 不能把“换 `deviceMatchAttr` 字符串”说成 ACPI 动态匹配 |
| 产品配置 | 一份基础形态 + 板级覆盖 | `shuyuan-la664.json` 继承 `pc.json`/`rich.json`；板级只保留固件名、分区偏移、HCS 变体选择 | 不能让“固件自动选 vendor 覆盖层”；`vendor` 分区是固定分区，选择发生在 init/HDF host |
| 启动链 | 固件自描述，GRUB 不写死硬件 | GRUB 只引导 `/vmlinux.efi` + `/ramdisk.img`；`hardware=ls3a5000`、`ohos.required_mount.*` 必须先审计再决定是否动态化 | 不能保留 `hardware=ls3a5000` 还宣称“同一镜像适配所有板” |

### 2.1 为什么 HDF 的 ACPI 匹配不是配置问题

HDF 的设备模型是“HCS 描述设备节点 → HCB 编译 → hdf_devhost 加载 → 按 `deviceMatchAttr` 找驱动”。它没有 Linux 那样的 ACPI 总线枚举：ACPI 的 `_HID`/`_CID` 不会自动变成 HDF 设备节点。

要在 HDF 侧做到 ACPI 动态匹配，至少三选一：

- **A. 预置 HCS 变体 + 启动选择（推荐，成本最低）**：`vendor.img` 里放 `hdfconfig/la664-generic/`、`hdfconfig/3a6000/`、`hdfconfig/3b6000/` 三套 HCB；init 早期读 `/sys/firmware/acpi/tables/DSDT` 的 OEM ID/表长度/关键 `_HID`，选一套挂到 `/vendor/etc/hdfconfig`。不改 HDF 核心，但需要改 init 的挂载时序。
- **B. 用户态 ACPI bridge（中等）**：新增一个 HDF host 或 init 服务，扫 `/sys/bus/platform/devices/*/modalias`，把 ACPI 设备转成 HDF 设备节点。需要定义一套 `deviceMatchAttr` 约定，且要处理 `_CRS` 资源翻译（MMIO/IRQ）。
- **C. HDF ACPI bus manager（最大）**：在 HDF framework 内新增 ACPI 总线类型，直接解析 DSDT/SSDT，支持 `_HID`/`_CID`/`_CRS`。这是 2–4 个月级的框架改造，不适合作为首个试点。

首个试点只能是 **UART**，且验收标准是“同一份 `system.img` 在两块 ACPI 表不同的板子上，HDF 设备列表收敛到各自真实 UART，而不是加载 RK3568 虚拟节点”。没有第二块板，这个验收做不了。

### 2.2 产品配置与启动链的硬编码

当前发布包的 GRUB 配置仍包含：

```text
hardware=ls3a5000
ohos.required_mount.system=/dev/block/nvme0n1p2
ohos.required_mount.vendor=/dev/block/nvme0n1p3
ohos.required_mount.userdata=/dev/block/nvme0n1p7
```

这几行是“一镜像”的直接反证：`hardware=` 写死产品名，分区号写死 NVMe 命名。统一镜像要么让 init 从 ACPI/分区表推导，要么在 GRUB 里按板级 profile 选择 cmdline。**在它们被审计前，不能宣称“同一镜像适配 3A6000/3B6000”。**

## 2.3 硬编码盘点（2026-12-16，只读审计）

当前树里只有一个板级目录 `device/board/loongson/ls3a5000`，没有 `2k3000`、`3a6000`，也没有当前 manifest 里的 `loongpc`。所以“2K3000/3A5000/3A6000 各自独立目录”的描述不成立；真正的问题是**单板硬编码**，不是多板重复。

审计脚本：`scripts/loongarch/audit-unified-image.sh`（只读，`--strict` 时命中返回 1）。本次结果 `HITS=11`：

| 类别 | 位置 | 内容 |
| :--- | :--- | :--- |
| GRUB 产品名 | `release/7a2000-stage1-boot-20261209/grub.cfg:11` | `hardware=ls3a5000` |
| GRUB 固定分区 | 同上 | `ohos.required_mount.system=/dev/block/nvme0n1p2`、`vendor=...p3`、`userdata=...p7` |
| HDF 根节点 | `vendor/loongson/ls3a5000/hdf_config/khdf/hdf.hcs:27` | `module = "rockchip,rk3568_chip"` |
| HDF 平台模板 | 同上 `:4/:5/:8` | `rk3568_watchdog_config.hcs`、`rk3568_uart_config.hcs`、`rk3568_spi_config.hcs` |
| 产品名 | `vendor/loongson/ls3a5000/config.json:2` | `"product_name": "ls3a5000"` |
| 板名 | 同上 `:8` | `"board": "ls3a5000"` |
| 构建路径 | 同上 `:4` | `"device_build_path": "device/board/loongson/ls3a5000"` |
| 最小产品板名 | `vendor/loongson/ls3a5000_min/config.json:6` | `"board": "ls3a5000"` |
| 最小产品构建路径 | 同上 `:11` | `"device_build_path": "device/board/loongson/ls3a5000"` |

原始输出：`evidence/2026-12-16-la664-unified-config/hardcode-audit.txt`。

这 11 条就是“统一镜像”还差的具体工作项。它们不解决，改内核配置名没有意义；但它们也不需要真机才能审计，所以先做成可重复门禁。

## 3. 本轮已完成的 Stage 1.3

| 项 | 结果 |
| :--- | :--- |
| 新配置 | `loongarch64_la664_defconfig`，53,207 B，SHA-256 `a1f61ff8...`（含三行来源注释） |
| 旧配置 | `7a2000_boot_defconfig`，52,993 B，SHA-256 `e2140476...` |
| 解析一致性 | 新旧 defconfig 在同一个源码树解析出的 `.config` 均为 `890197e1...`，`cmp` 逐字节相同 |
| 构建一致性 | 实际构建 `.config` 为 `18f75fa6...`，与 `release/7a2000-stage1-boot-20261209/kernel.config` 相同 |
| 启动关键项 | `ACPI=y`、`EFI=y`、`ACPI_SPCR_TABLE=y`、`NVME_CORE=y`、`BLK_DEV_NVME=y`、`SATA_AHCI=y`、`R8169=y`、`SND_HDA_INTEL=y`、`DRM_LOONGSON=y`、`FB_EFI=y`、`USB_XHCI_HCD=y` |
| 构建 | `make vmlinux.efi` 退出码 0；`vmlinux.efi` 28,707,328 B，PE32+，6.6.76，SHA-256 `dd297d76...` |
| QEMU | `virt/la464` + EDK2：`EFI stub: Booting Linux Kernel...` → `Run /init` → `Start init first stage` |
| 预期失败 | `wait for file:/dev/block/nvme0n1p2` 超时 → `Failed to exec "/bin/init"` → panic；QEMU 没有 system 分区，这是预期路径 |

证据：`evidence/2026-12-16-la664-unified-config/`；本地发布包：`release/2026-12-16-la664-unified/`（`release/` 不入 git）。

## 4. 阶段门禁

| 门 | 判据 | 状态 |
| :--- | :--- | :--- |
| G1 配置 | 新 defconfig 解析结果与旧 boot 配置逐字节相同；11 项启动关键项 `=y` | **通过（2026-12-16）** |
| G2 镜像 | 同一份 `vmlinux.efi` 在 QEMU `virt/la464` 走到 init 第一阶段 | **通过（2026-12-16）** |
| G3 真机内核 | 3A6000 串口出现 6.6.76 + `Run /init`；`acpidump` 能导出 DSDT/SSDT | 未做（无真机） |
| G4 板级外设 | 同一 `vmlinux.efi` 在 3A6000 上枚举 NVMe、R8169、HDA、7A2000 显示 | 未做（无真机） |
| G5 HDF 试点 | 同一 `system.img` 在两块 ACPI 表不同的板子上，UART HDF 设备各自正确 | 未做（无第二块板） |

**G2 通过不能上调 G3/G4/G5 的置信度。** QEMU 用的是 virtio，不是 7A2000 的 PCIe/NVMe；也没有 3A6000 固件。

## 5. 下一步

1. **停止在“改名”上继续投入。** 名字已经改完，配置也证明等价；继续改文件名不会增加任何板级覆盖。
2. **把 G3 作为唯一主线。** 需要 3A6000 真机串口日志 + `acpidump` + NVMe 枚举；没有板子就停在 G2，不写“统一镜像已验证”。
3. **HDF 只做 A 方案预研。** 先设计“一份 vendor.img + 多套 HCB + init 按 ACPI 指纹选择”的目录与选择器，不碰 HDF 核心；等 G3 通过再写代码。
4. **清理启动链硬编码。** 把 `hardware=ls3a5000`、`ohos.required_mount.*` 列入下一轮审计；在统一镜像里，这些必须来自 profile，而不是写死。

## 6. 置信度

| 结论 | 置信度 |
| :--- | ---: |
| 新 defconfig 与旧 boot 配置解析等价 | 10/10（`cmp` 逐字节） |
| 新配置可编出 PE32+ `vmlinux.efi` 并在 QEMU 走到 init 第一阶段 | 10/10（构建日志 + 串口日志） |
| 同一内核镜像可覆盖 3A6000/3B6000 板级 | 3/10（无真机，QEMU 无板级模型） |
| HDF 当前不具备 ACPI HID 动态匹配 | 8/10（公开文档与当前树口径；未逐行审 HDF framework） |
| 建议的 A 方案（vendor 多 HCS + init 选择）可落地 | 7/10（架构上成立，未做原型） |

## 7. 2026-12-16 追加校正（以 44 号设计稿为准）

后续核对构建产物与 HDF 源码后，本文两处需要收窄：

1. **当前 Stage 1 镜像有 HDF 用户态框架，但没有 HCB，也没有内核态 HDF。** `vendor/bin/hdf_devmgr`、`hdf_devhost` 在镜像里；`vendor/etc/hdfconfig` 只有 `hdf_pnp.cfg`，没有 `hdf_default.hcb`；内核 `.config` 为 `# CONFIG_DRIVERS_HDF is not set`，也没有 `hdf*.ko` 或 `hdf_hcs_hex.o`。因此 §2.1 的 A 方案不是当前启动阻塞项，不能给一个没有现成 HCB 的组件先写选择器。
2. **A 方案只适用于用户态 HCB，不适用于内核态 HDF。** `khdf/Makefile` 把 `khdf/hdf.hcs` 编译成 `hdf_hcs_hex.o` 并链入内核/内核模块，运行期换 vendor 目录不能改这份设备树。只有用户态 `hdf_default.hcb` 存在 bind mount 选择的可能，且当前镜像尚未生成这份 HCB、也未验证挂载。

另外，§2.3 的 11 条是**行级**口径；token 级为 13 条。其中 `nvme0n1p2/p3/p7` 应视为“固定 GPT 的镜像 ABI”，不是板名硬编码；`init.ls3a5000.cfg` 里仍有大量 RK3568 行为（`hisi_inno_phy`、`fe310000`、`ttyAMA2`、`mali`、`ispserver`），改名不等于统一。

详细拆分、接口与 G0–G5 顺序见 `44-统一镜像硬编码收敛设计稿.md`。
