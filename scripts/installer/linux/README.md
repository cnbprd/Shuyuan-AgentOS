# 枢元 OS 安装 U 盘制作工具 — Linux 版（v2.1.1）

把 `shuyuan-install-usb.img` 以 **GPT + UEFI (non-CSM) + DD raw** 模式写入整块 USB U 盘，供龙芯 3A6000 主板 UEFI 启动枢元安装器。界面逻辑与 Windows 版 `shuyuan-usb-maker.exe` v2.0.5 对齐，但使用 Bash + 系统自带工具实现，不依赖 .NET。

## 下载与安装

从仓库 `downloads/usb-maker/` 获取 `shuyuan-usb-maker-linux-v2.1.1.tar.gz` 和 `.sha256`：

```bash
sha256sum -c shuyuan-usb-maker-linux-v2.1.1.tar.gz.sha256
tar -xzf shuyuan-usb-maker-linux-v2.1.1.tar.gz
cd shuyuan-usb-maker-linux-v2.1.1
./install.sh                 # 安装到 ~/.local（不需要 root）
```

安装后在应用菜单搜索“枢元”，或运行 `shuyuan-usb-maker --gui`（图形界面需要 `zenity`，Ubuntu/Kylin/Deepin 可 `sudo apt install zenity`）；没有 zenity 时自动回退到终端交互。

也可以不安装，直接解压运行：

```bash
./shuyuan-usb-maker/shuyuan-usb-maker.sh --gui
```

## 图形界面（`--gui`）

1. **启动警告弹窗**：说明会彻底清空 U 盘，并提示龙芯 3A6000 上机前关闭 Secure Boot 与 CSM（设为 UEFI only，启动菜单选带 `UEFI:` 前缀的 U 盘）；默认按钮为“退出工具”。
2. **选择镜像**：文件选择器默认定位到 `release/installer/` 或当前目录，自动校验 SHA-256、GPT 主/备份头 CRC32、分区表 CRC32、p1 = EF00。
3. **选择目标 U 盘**：只列出 `TRAN=usb` 的整盘设备（显示设备、型号、容量、序列号）。
4. **写入前再次提醒**：列出目标设备、镜像、模式与上机启动提示（关闭 Secure Boot 与 CSM），默认按钮为“取消”。
5. **输入 `INSTALL` 解锁**：与 Windows 版一致的二次确认。
6. **管理员授权**：通过 `pkexec` 弹出系统授权框（不要以 root 直接启动图形界面）。
7. **写入 + 读回校验**：zenity 脉冲进度条；完成后弹窗提示“制作完成”。

## 命令行

```bash
shuyuan-usb-maker --list                              # 列出 USB 整盘
shuyuan-usb-maker --check-image --image /path/x.img   # 仅校验镜像（无需 root）
shuyuan-usb-maker --device /dev/sdb --image /path/x.img --dry-run   # 只检查不写
sudo shuyuan-usb-maker --device /dev/sdb --image /path/x.img        # 交互输入 INSTALL 后写入
sudo shuyuan-usb-maker --device /dev/sdb --image /path/x.img --yes  # 跳过交互（脚本用，仍做安全检查）
```

默认启用写后读回校验（`--verify`）；`--no-verify` 可关闭（不推荐）。`--gui` 模式同样遵守 `--no-verify`（会传给提权子进程，进度与完成提示明确显示已关闭读回校验；D677 前 GUI 子进程曾写死 `--verify` 导致该选项被忽略）。

## 安全约束（与 Windows 版对齐并加强）

- 只接受整盘块设备；拒绝分区（`/dev/sdb1`）、`loop/ram/zram/sr/dm-/md/nbd` 等虚拟设备。
- 默认只允许 USB 传输类型的整盘（`--allow-non-usb` 仅供调试/测试）。
- 拒绝任何分区已挂载、swap、LVM/LUKS/RAID/ZFS、被上层 holder 占用的设备。
- 自动排除 `/`、`/boot`、`/boot/efi`、`/home`、`/usr`、`/var` 所在底层整盘。
- 拒绝容量 < 4 GiB 或小于镜像的设备。
- 拒绝镜像文件位于目标 U 盘自身（避免写入破坏源镜像）。
- 设备/镜像位置检查 fail-closed：`lsblk` 的挂载点/FSTYPE/TYPE/NAME/TRAN、`findmnt` 系统挂载来源、`df -P` 镜像所在盘与整盘回溯任一失败或输出为空即拒绝；挂载点先完整捕获再匹配，避免 `| grep -q` 的 SIGPIPE 误判；每个块设备及其分区 `/sys/class/block/<blk>/holders` 必须存在、可读且为空；btrfs 子卷后缀（如 `/dev/sdb1[/@]`）会剥离后解析。GUI 预检失败会弹出 zenity 错误框，GUI 日志权限为 `600`。
- 确认后目标盘与源镜像绑定（防 TOCTOU）：确认设备时记录稳定身份串（设备路径、内核名、`/sys/class/block/<kname>` 真实路径、`MAJ:MIN`、容量、传输类型、型号、序列号、WWN），输入 `INSTALL` 后、卸载后 `dd` 前各复核一次，任一字段变化或查询失败即中止；确认后重跑镜像校验并比对确认时的大小与 SHA-256，同大小改写或追加字节都会被拦截。GUI 经 `pkexec` 提权时把设备身份与镜像快照通过内部参数 `--expect-device-id`/`--expect-sha`/`--expect-size` 传给子进程，子进程按期望快照校验而不是只检查“当前是不是 USB”。
- 镜像校验：≥4096 B 且 512 字节整数倍、MBR 55AA、`EFI PART`、主 GPT 头 CRC32、分区表项 CRC32、p1 EFI System GUID、`alternateLBA = 总扇区-1`、备份 GPT 头 CRC32；若存在 `<image>.sha256` 必须匹配，否则仍计算 SHA-256 并警告。
- 写入命令：`dd if=镜像 of=整盘 bs=4M conv=fsync status=progress`，随后 `sync`、`blockdev --flushbufs`、`partprobe`/`blockdev --rereadpt`，并用 `sgdisk` 复核 p1 = EF00；读回用 `dd if=整盘 bs=4M iflag=count_bytes,skip_bytes count=镜像大小 | sha256sum` 与镜像 SHA-256 比对。
- 日志：`~/.local/state/shuyuan-usb-maker/usb-maker.log`（可用 `--log` 或 `SHUYUAN_USB_MAKER_LOG` 覆盖）。

## 校验说明

- 优先使用同目录的 `shuyuan-verify-image.py`（纯标准库）；系统没有 python3 时降级为 `sha256sum + dd/od + 可选 sgdisk` 校验并在日志中提示未精确校验 CRC32 的部分。
- U 盘容量大于镜像时，GPT 备份头位于镜像末尾而非设备末尾（与 Windows 版一致，多数 UEFI 固件按主 GPT 启动）；工具会给出提示。不要随意运行会改写分区的修复命令。

## 已测试范围与未实测边界

- 已在 WSL Ubuntu 22.04 上验证：脚本语法、真实 `shuyuan-install-usb.img`（2,949,661,184 B，SHA-256 `5a758bbc...a50a7`）的镜像校验、无 USB 设备时的 `--list` 文案、失败退出码。
- 2026-12-21 新增 mock `lsblk/findmnt/df/blockdev` 旧/新对比 harness `14/14 PASS`：挂载/FSTYPE/TYPE/NAME 查询失败、挂载 10 万行 SIGPIPE、findmnt/df 失败、根盘设备链失败、btrfs 镜像在目标盘等旧版放行场景现均拒绝；GUI 预检失败弹出 zenity 错误框。该结果仍是 mock，不是真实 U 盘写入证据。
- 2026-12-21 新增确认后目标盘/源镜像 TOCTOU 旧/新对比 harness `23/23 PASS`（10 组交互场景：序列号/型号/容量/devno/传输类型/WWN 变化、身份查询失败、镜像内容篡改/追加字节，旧版 `0 yes` 仍写盘、新版 `1 no` 拒绝；GUI 子进程 `--expect-*` 快照交接 7 项；另 6 项拒绝原因断言）。该结果仍是 mock，不是真实 U 盘写入证据。
- **未在真实 Linux 桌面 + 真实 U 盘上实测 GUI 与写入**；`pkexec` 授权弹窗、zenity 进度条和真实块设备读回需在目标 Linux 发行版上验证。不要拿装有数据的硬盘测试。

## 常见问题

- **提示需要 root**：写入必须管理员权限，请用 `sudo shuyuan-usb-maker ...`；GUI 下会调用 `pkexec`。
- **未发现 USB 整盘**：确认 U 盘已插入且容量 ≥ 4 GiB；某些 USB-SATA 桥接器会短暂显示为 0 B 或需要重新插拔。
- **U 盘写了但不启动**：确认主板关闭 Secure Boot 与 CSM，启动菜单选带 `UEFI:` 前缀的 U 盘项。