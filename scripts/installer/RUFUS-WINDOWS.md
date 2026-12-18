# Windows 制作枢元 OS 安装 U 盘（首选 exe；备选 Rufus DD 模式）

适用：3A6000 / LoongArch64 主板，UEFI 启动，镜像为 `release/installer/shuyuan-install-usb.img`（raw GPT 镜像，非 ISO）。

## 首选：shuyuan-usb-maker.exe

1. 运行 `release/installer/windows/shuyuan-usb-maker.exe`（无需安装，Windows 自带 .NET Framework 4.x 即可）。若出现蓝色 SmartScreen“已保护你的电脑”：点“更多信息→仍要运行”，或先右键 exe → 属性 → 勾选“解除锁定”，或运行同目录 `run-unblocked.cmd` 自动解除锁定并启动（详见 `scripts/installer/windows/README.md`）。
2. 确认/选择 `shuyuan-install-usb.img`，点击 **校验镜像**（SHA-256 + GPT + p1 EF00）。
3. 插入 U 盘，点击 **刷新列表**，选中 USB 整盘（系统盘已排除）。
4. 输入 `INSTALL` 解锁，点击 **开始写入 U 盘**；按提示以管理员身份重启；再次确认目标磁盘。
5. 建议保留 **写入后读回校验 SHA-256**；完成后安全弹出并重新插拔 U 盘。
6. 详细说明与构建方法见 `scripts/installer/windows/README.md`。

## 备选：Rufus DD 模式操作卡

1. 下载并打开 **Rufus**（官方版本）。
2. **设备**：选择目标 U 盘整盘（建议 8GB 及以上；至少 4GB，容量必须大于镜像）。
3. **引导类型选择**：选择 `shuyuan-install-usb.img`。
4. **分区类型**：`GPT`。
5. **目标系统类型**：`UEFI (non-CSM)`。
6. **文件系统**：保持默认 `FAT32`（DD 模式下可能置灰，属正常）。
7. **写入模式**：必须选择 **DD 镜像模式**，不要选 ISO 模式。
8. 点击“开始”，确认清空 U 盘；提示设备将被格式化/覆盖时确认。
9. 写入完成后等待进度归零，安全弹出 U 盘。

## 3A6000 启动设置

1. 进入固件设置：关闭 **Secure Boot**、关闭 **CSM**、启动模式设为 **UEFI only**。
2. 开机按启动菜单键（常见 F8/F12，按主板实际为准），选择带 **`UEFI:` 前缀**的 U 盘。
3. 应看到安装器 GRUB 菜单并进入营室安装器；若卡在 GRUB，检查 `timeout` 或手动回车。
4. 安装器要求输入确认词 `INSTALL` 才会写目标盘。
5. **若安装报错**：安装器打印 `SY_INSTALL_FAIL reason=...` 与 `SY_LOG_SAVED dir=...`，报告包在 U 盘 ESP 的 `/SY-LOGS/<report-id>/`。装回 Windows 后必须以管理员 PowerShell 运行 `scripts\installer\windows\collect-install-log.ps1`（加 `-Upload` 直接提交推送），日志库规则见 `install-logs/README.md`。**日落条款**：该要求只在第一版正式版发布前有效，正式版发布后取消仓库入库，由 `upload-install-log.sh` 自动改走 http 归集端（`scripts/installer/log-destination.conf` 的 `ENDPOINT=`，参考接收器 `scripts/installer/log-receiver.py`）。

## 注意

- 写入会**彻底清空** U 盘数据，先备份。
- 不要用 ISO 模式；本镜像不是 ISO9660，DD 模式才能保留 GPT + ESP 引导结构。
- 当前安装镜像未签名，Secure Boot 必须关闭。
- 在 Linux 原生/Linux Live 下可用 `bash scripts/installer/make-install-usb.sh --device /dev/sdX`（默认 DD、支持 `--dry-run` 与 `--verify`）；WSL 不能直接写物理 U 盘。
- 真机 U 盘启动仍待 3A6000 点亮后验证（UEFI 串口日志、`acpidump`、HDF 枚举），本操作卡不构成“真机已支持”声明。