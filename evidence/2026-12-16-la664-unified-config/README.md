# LA664 统一内核配置 Stage 1.3（2026-12-16）

## 1. 做了什么

- 在 OpenHarmony 内核配置仓库新增 `loongarch64_la664_defconfig`：
  - 来源：`7a2000_boot_defconfig`（52,993 B，`e2140476...`）
  - 新文件 53,207 B，`a1f61ff8...`，仅多三行来源/目标注释
  - 旧配置保留，不删除
- 同步到构建源码树 `out/kernel/src_tmp/linux-6.6/arch/loongarch/configs/`
- 用新配置重跑 `make vmlinux.efi`，并用 QEMU `virt/la464` + EDK2 引导

## 2. 配置等价证明

| 项 | 值 |
| :--- | :--- |
| 旧 defconfig SHA-256 | `e2140476b595976b1380c7756a6e733ed86c6cbcb83647ad678a2b4f93a5b1af` |
| 新 defconfig SHA-256 | `a1f61ff82801324eb117e989be4803c8122fc1ccf9db885c739a11f447aa31db` |
| 旧 defconfig 解析 `.config` | `890197e101ece2a68ce43c48b2e5a616c3315f8981227d14f1590bf5a7cdcaf1` |
| 新 defconfig 解析 `.config` | 同上，`cmp` 逐字节相同 |
| 实际构建 `.config` | `18f75fa6d4c0b369977ad479179a55a3fb79f0f0048429ea3ed07899cda478c12` |
| 与发布 `kernel.config` | 相同（`release/7a2000-stage1-boot-20261209/kernel.config`） |

启动关键项 11 项全部 `=y`：

```
CONFIG_ACPI=y
CONFIG_EFI=y
CONFIG_ACPI_SPCR_TABLE=y
CONFIG_NVME_CORE=y
CONFIG_BLK_DEV_NVME=y
CONFIG_SATA_AHCI=y
CONFIG_R8169=y
CONFIG_DRM_LOONGSON=y
CONFIG_FB_EFI=y
CONFIG_SND_HDA_INTEL=y
CONFIG_USB_XHCI_HCD=y
```

## 3. 构建

- 源码：`/root/oh/out/kernel/src_tmp/linux-6.6`
- 输出：`/root/oh/out/kernel/OBJ-7a2000-boot/linux-6.6`
- 工具链：`loongarch64-unknown-linux-gnu-gcc (GCC) 14.1.0`
- 目标：`vmlinux.efi`
- 结果：`make` 退出码 0，日志 70 行，最后 `OBJCOPY arch/loongarch/boot/vmlinux.efi`
- 产物：28,707,328 B，PE32+ EFI，`Linux version 6.6.76`，SHA-256 `dd297d76e5483c87ce79ac206b6330f6dcaba27d632b70eefb7406d90f5fd661`

## 4. QEMU 引导

- QEMU 8.1.5，`-machine virt -cpu la464 -m 2048`
- 固件：`/usr/share/edk2/loongarch64/QEMU_EFI.fd`
- 测试盘：`efi-7a2000-nvme.img` 的临时副本，替换为新 `vmlinux.efi`
- 为了让 GRUB 在“裸 FAT 镜像”里找到配置，仅对**临时副本**的 `bootloongarch64.efi` 做了
  `(,gpt1)/boot/grub` → `(hd0)/boot/grub` 的等长替换；发布包未改

串口关键行：

```
EFI stub: Booting Linux Kernel...
Linux version 6.6.76 ... #4 SMP Wed Dec 16 00:28:05 CST 2026
Run /init as init process
[pid=1][Init][INFO][init_firststage.c:201]Start init first stage.
[pid=1][Init][ERROR][init_firststage.c:181]Failed to exec "/bin/init", err = 2
Kernel panic - not syncing: Attempted to kill init!
```

`Failed to exec "/bin/init"` 是预期路径：QEMU 测试盘没有 `nvme0n1p2/p3/p7`，system 分区未挂载。

## 5. 硬编码审计

`scripts/loongarch/audit-unified-image.sh` 只读扫描当前树。旧版按行统计为 `HITS=11`，原始输出 `hardcode-audit.txt`：

- GRUB：`hardware=ls3a5000`，以及 `/dev/block/nvme0n1p2/p3/p7` 三个固定挂载点
- HDF：`hdf.hcs` 根节点 `module = "rockchip,rk3568_chip"`，并 include `rk3568_uart/watchdog/spi`
- 产品：`config.json` 的 `product_name`、`board`、`device_build_path` 都写死 `ls3a5000`
- 当前树只有 `device/board/loongson/ls3a5000`，没有 `2k3000`/`3a6000`；`loongpc` 不在当前 manifest

### 5.1 token 级基线与新增拦截（2026-12-16 追加）

脚本升级为 token 级签名，并引入基线白名单：

- 基线：`scripts/loongarch/unified-image-hardcodes.baseline`，13 条；
- `--strict` 只对**基线之外的新增硬编码**返回 1；基线内命中单独输出 `BASELINE`，避免“审计通过”被误读成“硬编码清零”；
- 实测：`BASELINE_HITS=13`、`NEW_HITS=0`、`exit=0`（`hardcode-audit-v2.txt`）；
- 负向：在 `/tmp/audit-sim` 注入 `hardware=3a6000` 与 `nvme0n1p9`，并额外加一行注释 `# hardware=3a7000 ... nvme0n1p8`；结果仍只有 2 条 `NEW`（注释被跳过）、`exit=1`（`hardcode-audit-negative.txt`）。

token 级比行级多 2 条，原因是：GRUB 一行里的 3 个分区按 token 拆开；两个产品文件的 `board`/`device_build_path` 各算一条。

进一步核对构建产物后确认：当前 Stage 1 镜像有 HDF 用户态框架（`hdf_devmgr`/`hdf_devhost`），但 `vendor/etc/hdfconfig` 只有 `hdf_pnp.cfg`、没有 `hdf_default.hcb`；内核 `CONFIG_DRIVERS_HDF` 未启用、无 `hdf*.ko`，4 条 HDF 命中是未被加载的源码模板债。`device/board/loongson/ls3a5000/cfg/init.ls3a5000.cfg` 仍含 RK3568 行为，是审计未覆盖的行为面。拆分设计见 [`44-统一镜像硬编码收敛设计稿.md`](../../44-统一镜像硬编码收敛设计稿.md)。

### 5.2 机器可读输出与 fixture 门禁（2026-12-16 追加）

- `scripts/loongarch/audit-unified-image.sh` 新增 `--format json`：输出单对象 JSON，schema 为 `shuyuan.unified-image-hardcode-audit.v1`，字段包含 `strict`、`status`、`baseline_hits`、`new_hits`、`total_hits`、`baseline_updated` 与 `hits[]`（`class`、`scope`、`token`、`signature`、`location`）；text 输出保持原格式不变。
- 真实树复核（`/root/oh`）：text `BASELINE_HITS=13`、`NEW_HITS=0`、`exit=0`（`hardcode-audit-v3.txt`）；JSON `status=pass`、`baseline_hits=13`、`new_hits=0`、`hits` 13 条（`hardcode-audit-v3.json`）。
- 新增 fixture 测试 `scripts/loongarch/tests/test-audit-unified-image.sh` 与 `scripts/loongarch/tests/fixtures/unified-image/`（不依赖 `/root/oh`）：24 项断言 `result=PASS`，覆盖 text/json 基线、JSON 转义、`--update-baseline` 复现仓库 13 条基线、负向注入 `hardware=3a6000` 与 `nvme0n1p9`（`NEW_HITS=2`、`exit=1`）、注释行跳过、非 `--strict` 不失败、缺 `OH_ROOT`/非法 `--format`/缺参数 `exit=2`（`audit-fixture-test.txt`）。
- CI：`.github/workflows/compliance.yml` 新增 `unified-image-audit-fixtures` job，仅运行 fixture 测试；真实树 `/root/oh` 审计仍是构建机 preflight，**fixture 通过不等于真实树通过**。

## 6. 没有证明什么

- **没有 3A6000 QEMU**：QEMU 8.1.5 只有 `la464` CPU 与 `virt` 机器，不是 3A6000 板级模型。
- 没证明 3A6000/3B6000 真机 UEFI 能加载 28.7 MB 的 `vmlinux.efi`。
- 没证明 7A2000 的 PCIe/NVMe/R8169/HDA 枚举。
- 没证明 HDF 能按 ACPI 动态绑定；HDF 仍是 HCS `deviceMatchAttr`。
- 没证明 `hardware=ls3a5000`、`ohos.required_mount.*` 这些硬编码已消除。
- fixture 测试只证明审计脚本语义不退化，不证明真实 OpenHarmony 源码树通过；真实树仍需在构建机跑 preflight。

## 7. 文件

- `qemu-la664-boot.log`：QEMU 原始串口日志
- `build-vmlinux-efi.log`：增量构建日志
- `config-gate.txt`：配置哈希、等价性、11 项 `=y`、产物哈希
- `hardcode-audit.txt`：旧版行级审计输出（`HITS=11`）
- `hardcode-audit-v2.txt`：token 级 + 基线审计输出（`BASELINE_HITS=13`、`NEW_HITS=0`）
- `hardcode-baseline.txt`：本次使用的基线快照
- `hardcode-audit-negative.txt`：注入新硬编码后的负向测试（`NEW_HITS=2`、`exit=1`）
- `hardcode-audit-v3.txt`：新增 `--format json` 后的真实树 text 复核（`BASELINE_HITS=13`、`NEW_HITS=0`）
- `hardcode-audit-v3.json`：真实树 JSON 输出（schema v1）
- `audit-fixture-test.txt`：fixture 测试输出（24 项 `result=PASS`）
- `SHA256SUMS`：以上文件哈希

本地发布包：`release/2026-12-16-la664-unified/`（`vmlinux.efi`、`kernel.config`、`loongarch64_la664_defconfig`、`qemu-la664-boot.log`、`BUILD_INFO.txt`）。`release/` 不入 git。

路线裁决与 G1–G5 门禁见 [`43-LA664统一镜像与HDF-ACPI边界.md`](../../43-LA664统一镜像与HDF-ACPI边界.md)。