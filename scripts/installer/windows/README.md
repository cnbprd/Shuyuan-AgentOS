# 枢元 OS Windows 安装 U 盘制作工具（shuyuan-usb-maker.exe）

`shuyuan-usb-maker.exe` 是 Windows 图形版 raw DD 写入器，不依赖 Python、Linux 或 Rufus。源码在本目录，使用 Windows 自带的 .NET Framework 4.x `csc.exe` 编译。

## 产物

- `release/installer/windows/shuyuan-usb-maker.exe`
- `release/installer/windows/shuyuan-usb-maker.exe.sha256`
- 源码：`scripts/installer/windows/ShuyuanUsbMaker.cs`
- 构建：`powershell -ExecutionPolicy Bypass -File scripts\installer\windows\build-exe.ps1`

## 使用步骤

1. 将 `shuyuan-usb-maker.exe` 放在安装镜像同目录，或放在 `release/installer/windows/`（工具会自动向上找 `shuyuan-install-usb.img`）。
2. 双击运行，点击 **校验镜像**（校验 `.sha256`、SHA-256、MBR/GPT 签名、p1 EF00）。
3. 插入 U 盘（至少 4 GiB 且大于镜像），点击 **刷新列表**，确认目标为 USB 整盘（系统盘已排除）。
4. 在确认框输入 `INSTALL`，点击 **开始写入 U 盘**。
5. 如当前不是管理员，工具会提示以管理员身份重新启动；写入前还会再次确认目标磁盘型号/容量（默认按钮为“否”）。
6. 默认勾选 **写入后读回校验 SHA-256**；完成后安全弹出并重新插拔 U 盘。
7. 3A6000 上关闭 Secure Boot 与 CSM，启动菜单选择带 `UEFI:` 前缀的 U 盘。

## 安全设计

- 只枚举 `Win32_DiskDrive.InterfaceType = USB` 的磁盘，并排除系统盘所在磁盘。
- 写入前校验镜像与旁路 `.sha256`，并要求输入 `INSTALL`、二次确认磁盘信息。
- 写入使用 `\\.\PhysicalDriveN` 整盘 raw 写入（DD 语义），先锁定/卸载目标盘卷；不操作分区号。
- 写入后可选读回 SHA-256 比对；exe 未签名，若 SmartScreen 提示，请以本目录 README 与 `.sha256` 核对。
- 若 U 盘容量大于镜像，GPT 备份头位于镜像末尾；多数 UEFI 固件按主 GPT 启动，工具不自动扩展 GPT。

## 命令行校验（可选）

```powershell
.\shuyuan-usb-maker.exe --check-image "F:\ShuyuanAgent OS\release\installer\shuyuan-install-usb.img" --silent
echo $LASTEXITCODE   # 0=校验通过，1=校验失败
```

## 已知边界

- 本工具在构建环境中完成了编译、`--check-image` 正/负例与 GUI 启动验证；**物理 U 盘写入/读回路径未在真实 U 盘上实测**，首次使用请先核对目标磁盘再写入。
- exe 内部通过 Win32 `CreateFileW` + `DeviceIoControl` 锁定卷；若被杀毒/安全软件拦截，请允许后重试或改用 Rufus DD 模式操作卡（`scripts/installer/RUFUS-WINDOWS.md`）。
- 仅支持 GPT + UEFI 安装盘；未签名镜像要求 Secure Boot 关闭；真机 3A6000 启动仍待验证。