# 枢元 OS 安装 U 盘制作工具（Windows · Linux · macOS · OpenHarmony）

把 `shuyuan-install-usb.img` 原样写入 U 盘整盘（**GPT + UEFI (non-CSM) + DD raw 模式**），供龙芯 3A6000（UEFI，关闭 Secure Boot 与 CSM）从 U 盘启动枢元 OS 安装器。所有平台均只枚举 USB/外接整盘、拒绝系统盘、写入前提醒、输入大写 `INSTALL` 二次确认、默认写后读回 SHA-256 校验。

四端启动警告弹窗与写入前提醒弹窗均已加入上机启动提示：**在龙芯 3A6000 主板固件中关闭 Secure Boot（安全启动）与 CSM（兼容模式），启动模式设为 UEFI only，启动菜单选择带 `UEFI:` 前缀的 U 盘**。

> **源码已加固、下载物尚未重打包（2026-12-21）**：本目录当前下载的 Windows exe 仍为 v2.0.5、三端仍为 v2.1.1。仓库源码已补齐四端 GPT 备份头/备份分区表项校验（备份 `alternateLBA == 1`、备份头与主头一致、备份分区表项 CRC32 且字节等于主表项）以及 Windows 磁盘枚举/卷锁定/写入长度与写中源哈希 fail-closed；需重新打包并发布 Release 后下载物才会带上这些修复。临时验证 exe 哈希见 `CHANGELOG.md`，不替代本目录下载物。

## 下载

| 平台 | 文件 | 版本 / 大小 | 说明 |
| :--- | :--- | :--- | :--- |
| Windows x64 | [`shuyuan-usb-maker.exe`](shuyuan-usb-maker.exe) | v2.0.5 · 68,096 B | WinForms 主程序，嵌入枢元主标图标，界面借鉴 Rufus 4.15 |
| Windows | [`run-unblocked.cmd`](run-unblocked.cmd) | — | 解除下载锁定（SmartScreen）后启动 |
| Linux | [`shuyuan-usb-maker-linux-v2.1.1.tar.gz`](shuyuan-usb-maker-linux-v2.1.1.tar.gz) | v2.1.1 · 28,592 B | Bash + zenity 图形界面 + `pkexec` 提权；含 `.desktop` 与安装脚本 |
| macOS 11+ | [`shuyuan-usb-maker-macos-v2.1.1.zip`](shuyuan-usb-maker-macos-v2.1.1.zip) | v2.1.1 · 116,105 B | `ShuyuanUsbMaker.app`（Bash + osascript + Perl 校验器），未签名未公证 |
| OpenHarmony | [`shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`](shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap) | v2.1.1 · 252,279 B | 未签名调试 HAP（DevEco 26.0.1 编译），OTG + USB Mass Storage (BOT) 写入 |

每个下载包旁均有同名 `.sha256` 校验文件：

| 文件 | SHA-256 |
| :--- | :--- |
| `shuyuan-usb-maker.exe`（v2.0.5） | `cfd8967d77e049f1cf7ea530204b88622b5110d9e941e3e3d03277b02ad5396a` |
| `shuyuan-usb-maker-linux-v2.1.1.tar.gz` | `e10c5b728c206a80e1e8ce74a43239e71c4fe4fa68a909f47bd592099352efa2` |
| `shuyuan-usb-maker-macos-v2.1.1.zip` | `3f1d32f7dc59e5883ac81f0bca055b8ae871bbf2875f1df3045c91d79a8a475d` |
| `shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap` | `ff27e80098cdf3b0fec740d4d836adf352b403052d23a7b5bbfaba36125eaa22` |

校验下载是否完整：

```powershell
# Windows PowerShell
Get-FileHash .\shuyuan-usb-maker.exe -Algorithm SHA256
```

```bash
# Linux / macOS
sha256sum -c shuyuan-usb-maker-linux-v2.1.1.tar.gz.sha256
shasum -a 256 -c shuyuan-usb-maker-macos-v2.1.1.zip.sha256
```

- Windows 版 GitHub Release：<https://github.com/cnbprd/Shuyuan-AgentOS/releases/tag/usb-maker-v2.0.5>
- 跨平台三端 v2.1.1 GitHub Release：<https://github.com/cnbprd/Shuyuan-AgentOS/releases/tag/usb-maker-v2.1.1>
- 旧版本归档：`usb-maker-v2.0.4`（Windows）、`usb-maker-v2.1.0`（Linux / macOS / OpenHarmony）。

## 各平台用法

### Windows（v2.0.5）

1. 把 `shuyuan-usb-maker.exe` 放到 `shuyuan-install-usb.img` 所在目录，双击运行；首次立即弹出 UAC 管理员授权。
2. 启动警告弹窗选择“我已了解，继续使用”；若遇 SmartScreen，点“更多信息 → 仍要运行”或先运行 `run-unblocked.cmd`。
3. 工具自动校验镜像（`.sha256`、SHA-256、GPT 主/备头与 CRC32、p1 `EF00`）。
4. 插入容量 ≥ 4 GiB 且不小于镜像的 U 盘，点“刷新设备”，在设备下拉确认 USB 整盘。
5. 输入大写 `INSTALL`，点“开始”；在写入前提醒弹窗核对目标磁盘后选择 `继续写入（清空该 U 盘）`（默认焦点在“取消”）。
6. 等待写入与读回 SHA-256 校验完成，提示“制作完成 ✓ 可安全弹出 U 盘”后安全弹出。
7. 3A6000 开机进启动菜单，选带 `UEFI:` 前缀的 U 盘。

v2.0.5 更新：启动警告弹窗与写入前提醒弹窗新增上机启动提示——在龙芯 3A6000 主板固件中关闭 Secure Boot（安全启动）与 CSM（兼容模式），设为 UEFI only，启动菜单选带 `UEFI:` 前缀的 U 盘。v2.0.4：启动警告与写入前提醒均为显式选项弹窗，写入前提醒列出目标磁盘/镜像/模式/读回校验与刷新分区表选项。v2.0.3：启动图形界面即请求 UAC，点击“开始”不再重启。v2.0.2：嵌入枢元主标图标。v2.0.1：修复无盘符 U 盘写入被拒。

### Linux（v2.1.1）

```bash
sha256sum -c shuyuan-usb-maker-linux-v2.1.1.tar.gz.sha256
tar -xzf shuyuan-usb-maker-linux-v2.1.1.tar.gz
cd shuyuan-usb-maker-linux-v2.1.1
./install.sh                 # 安装到 ~/.local，不需要 root
shuyuan-usb-maker --gui      # 图形界面需要 zenity；无 zenity 自动回退终端
```

- 图形流程：启动警告弹窗（含关闭 Secure Boot 与 CSM 提示）→ 选择镜像并自动校验 → 只列 `TRAN=usb` 整盘 → 写入前提醒（摘要含上机启动提示）→ 输入 `INSTALL` → `pkexec` 提权（弹系统授权框）→ `dd bs=4M conv=fsync` + `sync` + 读回 SHA-256 校验 → “制作完成”。
- 命令行：`--list`、`--check-image --image <img>`、`--device /dev/sdX --image <img> --dry-run`、`--verify/--no-verify`、`--yes`、`--allow-non-usb`、`--log`、`--version`。
- 安全校验：整盘、拒绝 loop/ram/zram/sr/dm/md/nbd、默认仅 USB、拒绝已挂载/swap/LVM/LUKS/RAID/ZFS/BCache、排除 `/ /boot /boot/efi /home /usr /var` 根盘、容量 ≥ 4 GiB、镜像不在目标盘上；写入后 `partprobe`/`sgdisk` 检查 p1 `EF00`。
- 详见 [`scripts/installer/linux/README.md`](../../scripts/installer/linux/README.md)。

### macOS 11+（v2.1.1）

1. 解压 `shuyuan-usb-maker-macos-v2.1.1.zip`，将 `ShuyuanUsbMaker.app` 拖入“应用程序”（或直接双击）。
2. 首次打开未签名应用：右键 → 打开 → 确认打开；或执行 `xattr -dr com.apple.quarantine ShuyuanUsbMaker.app`。
3. 应用流程：启动警告（含关闭 Secure Boot 与 CSM 提示）→ 选择 `.img` → 内置 Perl 校验器校验（SHA-256、GPT 主/备头 CRC32、分区表项 CRC32、p1 `EF00`）→ `diskutil list external physical` 枚举外接整盘 → 选择目标盘 → 写入前再次提醒（摘要含上机启动提示）→ 输入 `INSTALL` → 管理员授权（`osascript ... with administrator privileges`）→ `diskutil unmountDisk force` + `dd` 写 `/dev/rdiskN` → `shasum -a 256` 读回校验 → `diskutil list` 检查 `1: EFI EFI` → 成功后 `diskutil eject` 并提示“制作完成”。
4. 未签名、未公证；尚未在真实 macOS + 真 U 盘上实测 GUI 写入（已在 WSL 做脚本语法与稀疏 fixture 校验测试）。
5. 详见 [`scripts/installer/macos/README.md`](../../scripts/installer/macos/README.md)。

### OpenHarmony（v2.1.1，未签名 HAP）

1. 通过 OTG 连接 U 盘（容量 ≥ 4 GiB，建议带外接供电的底座/易驱线），把 `shuyuan-install-usb.img` 放到手机可读位置（如下载目录）。
2. 安装 HAP：开发者模式模拟器可 `hdc install -r shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`；真机需先用 DevEco 自动签名或自有证书签名。
3. 启动应用 → 启动警告弹窗（含关闭 Secure Boot 与 CSM 提示）选“我已了解，继续使用” → “选择安装镜像”并等待校验通过（可选填期望 SHA-256 比对）→ 点“刷新 USB 设备”选中目标盘 → 点“开始制作安装 U 盘” → 写入前提醒（摘要含上机启动提示）选“继续写入（清空该 U 盘）” → 输入大写 `INSTALL` → 写入 + 读回校验。
4. 只支持 USB Mass Storage (BOT) 整盘；**UASP-only 设备不支持**。已在 Mate 90 Pro 模拟器验证安装、启动、启动警告弹窗、主界面与未选镜像拦截；**真机 OTG + 真实 U 盘写入尚未验证**。
5. 详见 [`scripts/installer/openharmony/README.md`](../../scripts/installer/openharmony/README.md)。

## 通用注意

- **写入会清空整个 U 盘**（含所有分区与数据），操作前先备份。
- 本工具**不包含** `shuyuan-install-usb.img` 安装镜像；镜像需另行获取。真实镜像参考：2,949,661,184 B，SHA-256 `5a758bbc614482caf4d8350387e9a3e5924a6cd3e82196a70b44871f294a50a7`。镜像 p1 的 FAT32 根目录已内置 `.VolumeIcon.ico` + `autorun.inf`（卷标 `SHUYUAN_OS`），用新版镜像写盘后 Windows 资源管理器会显示枢元主标；旧盘需重新写入才生效。
- 写入必须保持 **GPT 分区表**、目标机 UEFI 选带 `UEFI:` 前缀的 U 盘；关闭 Secure Boot 与 CSM。镜像未签名，开启 Secure Boot 会拒绝启动。
- Windows exe 与 macOS app 均未做代码签名；Linux 为脚本包；OpenHarmony 为未签名 HAP。
- 三端 v2.1.1 的实现边界：Linux 未在真实桌面 + 真 U 盘实测 GUI/写入；macOS 未在真实 macOS 实测；OpenHarmony 未在真机 + 真 U 盘实测（模拟器无真实 USB 大容量设备）。

## 更多

- Windows 详细说明、v2.0 借鉴 Rufus 的改动清单、命令行模式（`--check-image` / `--version` / `--silent`）：[`scripts/installer/windows/README.md`](../../scripts/installer/windows/README.md)
- 跨平台共享镜像校验器：[`scripts/installer/common/shuyuan-verify-image.py`](../../scripts/installer/common/shuyuan-verify-image.py)（Python 3 纯标准库）、[`scripts/installer/common/shuyuan-verify-image.pl`](../../scripts/installer/common/shuyuan-verify-image.pl)（macOS 自带 Perl）
- 源码目录：`scripts/installer/windows/`、`scripts/installer/linux/`、`scripts/installer/macos/`、`scripts/installer/openharmony/`