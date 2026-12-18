# 枢元 OS 安装 U 盘制作工具（Windows · v2.0.4）

把 `shuyuan-install-usb.img` 原样写入 U 盘整盘（raw DD 模式），供龙芯 3A6000（UEFI，关闭 Secure Boot 与 CSM）从 U 盘启动枢元 OS 安装器。界面与交互借鉴 Rufus 4.15，仅借鉴公开界面/行为，未复制其 GPLv3 代码。

## 下载

| 文件 | 用途 |
| :--- | :--- |
| [`shuyuan-usb-maker.exe`](shuyuan-usb-maker.exe) | 主程序（Windows x64，67,584 字节，嵌入枢元主标图标） |
| [`shuyuan-usb-maker.exe.sha256`](shuyuan-usb-maker.exe.sha256) | SHA-256 校验文件 |
| [`run-unblocked.cmd`](run-unblocked.cmd) | 解除下载锁定（SmartScreen）后启动主程序 |

- 当前版本：**v2.0.4**（`--version` 输出 `shuyuan-usb-maker 2.0.4`）
- SHA-256：`aa579c1cf8d253ae27bc648bbce105480cc7e4d77681b3f191cf8b25b0ee34a7`
- GitHub Release：<https://github.com/cnbprd/Shuyuan-AgentOS/releases/tag/usb-maker-v2.0.4>（附件同名，可直接下载）

> v2.0.4 更新：**警告改为启动弹窗**（明确列出“彻底清空整块 U 盘、不可恢复”，选项：`我已了解，继续使用` / `退出工具`），主界面不再显示红色警告文字；**点击“开始”后弹出写入前提醒弹窗**，列出目标磁盘型号/容量/盘符、镜像路径/大小、写入模式、读回校验与刷新分区表选项，按钮为 `继续写入（清空该 U 盘）` / `取消`（默认焦点在“取消”，按 Enter/Esc 都会取消）。v2.0.3 更新：启动图形界面时立即请求管理员权限（UAC 一次完成），点击“开始”不再关闭重启。v2.0.2 更新：exe 嵌入枢元主标应用图标。v2.0.1 修复无盘符 U 盘写入被拒。

校验下载是否完整（PowerShell）：

```powershell
Get-FileHash .\shuyuan-usb-maker.exe -Algorithm SHA256
# 应为 AA579C1CF8D253AE27BC648BBCE105480CC7E4D77681B3F191CF8B25B0EE34A7
```

## 快速使用

1. 下载 `shuyuan-usb-maker.exe`（可选连同 `.sha256`、`run-unblocked.cmd`）到**安装镜像 `shuyuan-install-usb.img` 所在目录**，或放在 `release/installer/windows/`（工具会自动向上找镜像）。
2. 双击运行；首次立即弹出 UAC 管理员授权（点“是”），随后弹出启动警告弹窗，阅读“写入会彻底清空整块 U 盘、不可恢复”后选择“我已了解，继续使用”或“退出工具”；若弹出 SmartScreen 蓝色“Windows 已保护你的电脑”，点“更多信息 → 仍要运行”，或先运行 `run-unblocked.cmd`。
3. 工具自动校验镜像（`.sha256`、SHA-256、GPT 主/备头与 CRC32、p1 `EF00`）。
4. 插入容量 ≥ 4 GiB 且不小于镜像的 U 盘，点“刷新设备”，在设备下拉中确认 USB 整盘型号/容量/盘符（系统盘已排除）。
5. 在“输入 INSTALL 解锁写入”框中原样输入大写的 `INSTALL`，右下角“开始”变亮后点击；会弹出“写入前再次提醒”弹窗，核对目标磁盘后选择 `继续写入（清空该 U 盘）` 或 `取消`（默认焦点在“取消”，按 Enter/Esc 即取消）。
6. 等待写入与读回 SHA-256 校验完成，提示“制作完成 ✓ 可安全弹出 U 盘”后安全弹出。
7. 3A6000 开机进启动菜单，选带 `UEFI:` 前缀的 U 盘。

## 注意

- **写入会清空整个 U 盘**（含所有分区与数据），操作前先备份。
- 启动图形界面时会请求管理员权限（UAC）；取消 UAC 则工具退出。`--version` / `--check-image` 命令行校验不需要管理员权限。
- 本 exe 未做代码签名，SmartScreen 提示属未签名程序常规拦截，不代表校验失败；彻底消除需代码签名证书。
- 本工具只内置 U 盘制作，**不包含** `shuyuan-install-usb.img` 安装镜像；镜像需另行获取并放在 exe 同目录。
- 已在 aigo U312 58.59 GiB U 盘上实测整盘写入 2.75 GiB 镜像并读回 SHA-256 校验通过（2026-12-18，v2.0.1 写入逻辑与 v2.0.3 相同）；其他 U 盘与 3A6000 真机启动尚未验证，首次使用请先核对目标磁盘。
- 需要 Windows 10/11 x64（自带 .NET Framework 4.x 即可运行，无需安装 Python 或 Rufus）。

## 更多

- 详细说明、v2.0 借鉴 Rufus 的改动清单、命令行模式（`--check-image` / `--version` / `--silent`）：[`scripts/installer/windows/README.md`](../../scripts/installer/windows/README.md)
- 源码：[`scripts/installer/windows/ShuyuanUsbMaker.cs`](../../scripts/installer/windows/ShuyuanUsbMaker.cs)
- 构建脚本：[`scripts/installer/windows/build-exe.ps1`](../../scripts/installer/windows/build-exe.ps1)