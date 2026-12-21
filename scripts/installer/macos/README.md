# 枢元 OS 安装 U 盘制作工具 — macOS 版（v2.1.1）

把 `shuyuan-install-usb.img` 以 **GPT + UEFI (non-CSM) + DD raw** 模式写入整块 U 盘，供龙芯 3A6000 主板 UEFI 启动枢元安装器。应用形态为原生 `ShuyuanUsbMaker.app`（bash + AppleScript 弹窗 + `diskutil` + `dd`），与 Windows v2.0.5 的交互流程对齐。

## 下载与首次打开

从仓库 `downloads/usb-maker/` 获取：

- `shuyuan-usb-maker-macos-v2.1.1.zip`
- `shuyuan-usb-maker-macos-v2.1.1.zip.sha256`

校验（macOS 自带 `shasum`）：

```bash
shasum -a 256 -c shuyuan-usb-maker-macos-v2.1.1.zip.sha256
```

解压后把 `ShuyuanUsbMaker.app` 拖到“应用程序”（或任意目录）。本应用**未做 Apple 开发者签名和公证**，首次打开时 Gatekeeper 可能提示“无法验证开发者”：

- 方法 A：访达中右键点击 `ShuyuanUsbMaker.app` → 打开 → 弹窗再点“打开”；
- 方法 B：终端执行 `xattr -dr com.apple.quarantine /Applications/ShuyuanUsbMaker.app`；
- 可选：本机自签 `codesign --force --deep --sign - /Applications/ShuyuanUsbMaker.app`（仅消除本机部分提示，仍非公证）。

## 使用流程

1. **启动警告弹窗**：说明 DD 写入会彻底清空整块 U 盘，并提示龙芯 3A6000 上机前关闭 Secure Boot 与 CSM（设为 UEFI only，启动菜单选带 `UEFI:` 前缀的 U 盘）；默认按钮为“取消”。
2. **选择镜像**：`choose file` 选择 `shuyuan-install-usb.img`（默认定位 `~/Downloads`、`~/Desktop`，若从仓库运行则定位 `release/installer/`）。
3. **镜像校验**：调用内置 `Contents/Resources/shuyuan-verify-image.pl`（macOS 自带 `/usr/bin/perl`，纯核心模块）校验：
   - 大小 ≥ 4096 B 且为 512 整数倍；
   - 若存在 `.sha256` 必须匹配 SHA-256（否则计算 SHA-256 并提示无旁路比对）；
   - MBR 55AA、GPT `EFI PART` 签名；
   - 主 GPT 头 CRC32、分区表项 CRC32、p1 = EFI System GUID (`C12A7328-F81F-11D2-BA4B-00A0C93EC93B`)；
   - `alternateLBA = 总扇区 - 1`，末尾备份 GPT 头存在且 CRC32 正确。
4. **选择目标盘**：`diskutil list external physical` 只枚举外接物理整盘（不列出内置盘与分区），显示设备、型号与容量。
5. **写入前再次提醒**：列出目标盘、镜像、模式、读回校验策略与上机启动提示（关闭 Secure Boot 与 CSM），默认按钮为“取消”。
6. **输入 `INSTALL` 解锁**：与 Windows/Linux 版一致。
7. **管理员授权**：通过 `osascript ... with administrator privileges` 弹出系统授权窗口；提权子进程再次校验镜像/磁盘，然后：
   - `diskutil unmountDisk force /dev/diskN`；
   - `dd if=镜像 of=/dev/rdiskN bs=1048576`（raw 字符设备整盘，DD 模式）；
   - `sync`；
   - `head -c <镜像字节数> /dev/rdiskN | shasum -a 256` 读回对比镜像 SHA-256；
   - `diskutil list /dev/diskN` 复核 p1 为 `EFI EFI` 分区。
8. **完成**：`diskutil eject` 弹出 U 盘并提示“制作完成”。

## 安全约束

- 仅接受 `diskutil list external physical` 中的 `/dev/diskN` 整盘；拒绝分区、内置盘、容量 < 4 GiB 或小于镜像的盘。
- 拒绝镜像文件位于目标 U 盘自身（比较 `df -P` 源设备经 `diskutil info` 解析出的 `Part of Whole`；`diskutil info` 失败时用 `sed -E` 将 `/dev/diskNs...` 归一为 `/dev/diskN`，仍无法解析即拒绝）。
- 拒绝当前 macOS 启动根盘：GUI 选盘后与提权写盘前均用 `df -P /` 解析根盘整盘标识并与目标比较，`df` 失败/输出为空/整盘解析失败一律拒绝写入；镜像所在盘 `df -P` 失败或为空同样 fail-closed。
- 确认后目标盘身份绑定（防 TOCTOU）：确认设备时由一次 `diskutil info` 生成身份串（`Device Node`、`Device / Media Name`、`Disk Size` 字节数、`Protocol`、`Whole`、`Internal`、可选 `Disk / Partition UUID`），要求 `Whole=Yes`、`Internal=No`；`osascript` 提权写入必须同时收到 `--device-id`/`--sha`/`--size` 三份确认阶段快照，缺少设备身份或镜像快照直接拒绝；卸载前与卸载后 `dd` 前各复算一次身份并与快照比对，提权密码窗口内换盘即中止。
- 启动警告、写入前提醒、`INSTALL` 二次确认三层确认，危险弹窗默认按钮均为取消。
- 日志写入 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`；提权阶段通过 `--log` 写同一文件。

## 从源码重建下载包

仓库源码位于 `scripts/installer/macos/ShuyuanUsbMaker.app/`，校验器原件在 `scripts/installer/common/shuyuan-verify-image.pl`。任意平台（需 Python 3 + Pillow）运行：

```bash
python3 scripts/installer/macos/build-macos-package.py
# 输出 downloads/usb-maker/shuyuan-usb-maker-macos-v2.1.1.zip 及 .sha256
```

脚本会从品牌 Logo 生成 `.icns`、同步内置校验器，并在 zip 中保留 `Contents/MacOS/shuyuan-usb-maker` 的可执行位。

## 已测试范围与未实测边界

- 已在 Linux/WSL 上验证：`bash -n` 语法、`--check-image` 校验逻辑（调用内置 Perl 校验器，真实镜像 SHA-256 与 GPT 校验通过）、`--version`；`shuyuan-verify-image.pl` 与 Python 版校验结果一致。
- 2026-12-21 新增 WSL mock `diskutil/df` 函数级旧/新对比 harness `11/11 PASS`：`df -P` 镜像/根盘失败或为空、`diskutil` 失败时镜像在目标盘/根盘用 `/dev/diskN` 回退解析、目标即当前根盘等旧版放行场景现均拒绝；镜像在目标盘与 APFS 快照源仍拦截。该结果不是真实 macOS 运行证据。
- 2026-12-21 新增提权写入设备身份快照旧/新对比 WSL mock harness `16/16 PASS`：型号/容量/UUID/协议变化、缺 `--device-id`、缺镜像快照、三份快照全缺时旧版仍 `dd`（`0 yes`）、新版拒绝（`1 no`）；卸载失败与镜像在目标盘回归仍拒绝；另 6 项拒绝原因断言。该结果不是真实 macOS 运行证据。
- **未在真实 macOS 上运行/实测 GUI、AppleScript 弹窗、`diskutil` 枚举、`osascript` 提权与真实 U 盘写入**（当前构建环境为 Windows）。首次在 Mac 上使用前，请先在“磁盘工具”确认目标外接盘型号并备份数据；不要在装有数据的硬盘上测试。
- 应用未签名/未公证；不包含 Apple 私有框架，全部调用系统自带命令（/bin/bash 3.2 兼容、osascript、diskutil、dd、shasum、perl、head、tail、awk、sed）。

## 常见问题

- **双击后提示“无法打开，因为无法验证开发者”**：见上方“首次打开”的方法 A/B。
- **提示“未发现外接 U 盘”**：确认是外接物理盘，而非内置硬盘/DMG/网络卷；部分 USB-C 扩展坞需要重新插拔。
- **输入管理员密码后失败**：弹窗会显示最近 20 行日志与完整日志路径 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`。
- **写完后盘变空/出现 EFI 分区**：DD 镜像写法会把整盘变成镜像的分区布局（p1 EFI System），这是正常现象。