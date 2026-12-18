# 枢元 OS Windows 安装 U 盘制作工具（shuyuan-usb-maker.exe）

`shuyuan-usb-maker.exe` 是 Windows 图形版 raw DD 写入器，不依赖 Python、Linux 或 Rufus。源码在本目录，使用 Windows 自带的 .NET Framework 4.x `csc.exe` 编译。

## 产物

- `release/installer/windows/shuyuan-usb-maker.exe`
- `release/installer/windows/shuyuan-usb-maker.exe.sha256`
- `release/installer/windows/run-unblocked.cmd`（解除网络锁定标记并启动 exe）
- `scripts/installer/windows/collect-install-log.ps1`（收集安装失败报告包到 `install-logs/`）
- 源码：`scripts/installer/windows/ShuyuanUsbMaker.cs`
- 构建：`powershell -ExecutionPolicy Bypass -File scripts\installer\windows\build-exe.ps1`

## 安装失败日志（必须上传）

安装器（营室）在 `SY_INSTALL_FAIL` 时会把报告包写到安装 U 盘 ESP 的 `/SY-LOGS/<report-id>/`（`meta.txt`、`install.log`、`dmesg.txt`、`probe.txt`）；ESP 不可写时退回载荷分区（ext4，Windows 读不到）。

收集并入库（管理员 PowerShell，插好出错的那支 U 盘）：

```powershell
# 只收集到仓库 install-logs\<report-id>\
powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1
# 核对后直接提交并推送
powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1 -Upload
```

脚本做的事：只枚举 USB 磁盘 → 给无盘符的 FAT32 分区临时分配盘符 → 找 `SY-LOGS`（参考 `SY-INSTALL-TAG`）→ 复制到仓库 `install-logs/` → 补 `collected.json`（主机、U 盘型号/序列号、备注）→ 移除临时盘符。规则见 `install-logs/README.md`。

**日落条款**：本要求只在第一版正式版发布前有效；正式版（正式 tag）发布后 `upload-install-log.sh` 自动改走 http 归集端（把报告包 POST 到 `scripts/installer/log-destination.conf` 的 `ENDPOINT=`，参考接收器 `scripts/installer/log-receiver.py`），不再提交仓库；未配置 `ENDPOINT` 时在正式版 tag 后会拒绝（exit 3）。`-Upload` 调用的仍是同一个脚本，参数不变。

## SmartScreen 蓝色弹窗（未签名 exe）

本 exe 未做代码签名。通过浏览器或聊天工具下载后首次运行时，Windows 可能显示蓝色“Windows 已保护你的电脑（未知发布者）”。这是 Windows 对“带网络锁定标记（Zone.Identifier）的未签名程序”的 SmartScreen 拦截，不是镜像或工具校验失败。

- 仅本次运行：点 **更多信息** → **仍要运行**。
- 解除本机对该文件的后续拦截：右键 `shuyuan-usb-maker.exe` → **属性** → 勾选 **解除锁定** → 确定。
- 或直接运行同目录 `run-unblocked.cmd`：它会调用 `Unblock-File` 解除 exe 的锁定标记并启动工具（该 cmd 自身若被系统询问一次，允许运行即可）。
- 或手动执行：`powershell -NoProfile -Command "Unblock-File -LiteralPath '<exe路径>\shuyuan-usb-maker.exe'"`。
- 若从本机 `release\installer\windows\` 直接运行，且文件无 `Zone.Identifier` 流，通常不会触发该弹窗（已核查当前构建产物无此流）。
- 面向其他用户彻底消除未知发布者提示，需要 OV/EV 代码签名证书对 exe 签名；当前仓库未配置证书，不伪造签名。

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
- 写入后可选读回 SHA-256 比对；exe 未签名，若 SmartScreen 提示，按上文“SmartScreen 蓝色弹窗”处理，并以本目录 README 与 `.sha256` 核对。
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