# 枢元 OS Windows 安装 U 盘制作工具（shuyuan-usb-maker.exe）

`shuyuan-usb-maker.exe` 是 Windows 图形版 raw DD 写入器，不依赖 Python、Linux 或 Rufus。源码在本目录，使用 Windows 自带的 .NET Framework 4.x `csc.exe` 编译。当前下载版本 **v2.3.1（2026-12-26）**：默认进入「铸简台」四幕小白向导（`--classic` 回原表单），v2.1.0 引入“选择 U 盘 → 选择安装镜像 → 开始制作 → 制作完成”四幕、v2.1.1 加制作中太极微动/失败页【保存诊断】/真实窗口冒烟；更早的 v2.0.5 在启动警告弹窗与写入前提醒弹窗新增龙芯 3A6000 上机启动提示（关闭 Secure Boot 与 CSM，设为 UEFI only，启动菜单选带 `UEFI:` 前缀的 U 盘）；v2.0.4 将启动警告与点击“开始”后的写入前提醒改为显式选项弹窗；启动图形界面时立即请求管理员权限（UAC 一次完成），点击“开始”不再关闭重启；界面结构与若干工程做法借鉴 Rufus 4.15（仅借鉴公开界面/行为，未复制其 GPLv3 代码）；v2.0.2 嵌入枢元主标应用图标；v2.0.1 修复无盘符卷未锁定的写入被拒问题。另有 2026-12-21 源码加固（GPT 备份头/备份分区表项校验、磁盘枚举与整盘写入 fail-closed），已随 v2.0.6 起重打包进下载 exe（现行下载版本 v2.3.1：铸简台界面口径对齐 Linux / macOS，见下文「v2.3.1」节）。

2026-12-21 D662 再加固（仍未重打包）：`Write` 在触碰卷之前重新枚举 USB 磁盘，并要求目标盘的索引、容量、PNPDeviceID 与序列号全部与确认时保存的快照一致（任一不符/枚举失败/目标消失/不再是 USB/容量 <4 GiB 或小于镜像均拒绝写入），避免确认后拔插导致系统把同一 `PhysicalDriveN` 分配给另一块盘；`MainForm.PathsEqual` 将输入路径与校验返回路径都 `GetFullPath` 归一，修复 `--image` 相对路径校验通过后 UI 仍判“未校验”并锁死开始按钮；校验期间禁用浏览并忽略拖放；`collect-install-log.ps1` 冲突改名截断原名到 `128 - len("-N")` 再拼 `-N`，避免长报告 ID 生成 129/130 字符目录被上传/接收端拒收。验证见 `CHANGELOG.md` 与 `SECURITY_MODEL.md` INV-32；临时 csc 编译与 harness `22/22`、收集器旧/新 `8/8`，未在管理员真实 U 盘上拔插复测。

2026-12-21 D664 收集器加固：`collect-install-log.ps1` 新增 `Test-SafeDirectory`，要求 `SY-LOGS` 根目录本身是真实目录且非 reparse point（`-FromPath` 指向 junction/符号链接直接报错，磁盘扫描跳过，处理前再次复检）；旧实现只 `Test-Path`，会跟随 junction 把宿主目录文件当报告收走。旧/新对比 `4/4 PASS`（见 `SECURITY_MODEL.md` INV-33）。

2026-12-21 D666 收集器再加固：新增 `Test-ReparsePointInPath`，`-FromPath` 转绝对路径后从盘符根逐级检查每个路径组件（父目录 junction/符号链接、叶子、带尾斜杠均拒绝）；新增 `Get-ReportBytes` 按普通文件字节总和统计 staging 体积，补写 `collected.json` 后再复核 ≤20 MiB（20971520 字节），防止源恰为 20 MiB 时落盘即超限。旧/新对比 `16/16 PASS`，Linux 收集器/上传器 `24/24 PASS`（见 `SECURITY_MODEL.md` INV-35）。

2026-12-21 D674 源码加固（仍未重打包 exe）：`run-unblocked.cmd` 不再把 `%EXE%` 拼入 PowerShell 单引号，改经 `SY_UNBLOCK_TARGET` 环境变量传 `-LiteralPath $env:SY_UNBLOCK_TARGET`，路径含单引号（如 `O'Brien`）也能解除 `Zone.Identifier`；`downloads/usb-maker/run-unblocked.cmd` 同步为同一内容；`collect-install-log.ps1` 新增 Win32 `GetFileInformationByHandle` 硬链接计数检查，报告内任意普通文件 `NumberOfLinks > 1` 即按 `contains hardlink` 跳过（与 Linux 收集器/上传器 `-links +1` 对齐），查询失败 fail-closed。旧/新对比：run-unblocked `5/5 PASS`、收集器 `12/12 PASS`（见 `SECURITY_MODEL.md` INV-40）；未用真实下载 exe 重新打包，未在真实 FAT32/exFAT U 盘或管理员卷锁定场景复测。

2026-12-25 D1058 安全加固（已重打包，CR-031）：`MainForm.Log()` 不再裸 `File.AppendAllText` 写 exe 同目录 `shuyuan-usb-maker.log`——新增 `LogFile.AppendLineSafe`：先 `HasReparsePointInChain` 逐级拒绝 junction/符号链接，再 `CreateFileW(…, OPEN_ALWAYS, FILE_FLAG_OPEN_REPARSE_POINT + FILE_FLAG_BACKUP_SEMANTICS)` 在句柄上复核重解析点/目录与 `NumberOfLinks == 1`（拒硬链接），同一句柄 `Seek(End)+Write`；被做手脚时静默放弃本次日志，正常首次运行仍创建日志文件。exe 102,912 B / sha256 `7c93d1d8c63b5b10f3e676e34a8d402ddd6084f1d591c53279e44626821e6018`。

2026-12-25 D1064 安全加固（已重打包，CR-037，收口 D952）：自提权不再以 `Verb=runas` 按自身路径重开 exe（用户可写目录里的 exe 在 UAC 框挂着时会被改名替换，点「是」提升的是替换体）。`Program.Main()` 改为：`HashSelfImageLocked` 以 `FileShare.Read`（不共享 Delete/Write）打开自身 exe、句柄存静态字段持有到进程退出并算出 SHA-256 → `BuildElevateStartInfo` 以 `runas` 启动 `%SystemDirectory%\WindowsPowerShell\v1.0\powershell.exe`（`-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand <UTF-16LE Base64 固定脚本>`）→ 脚本在 `%ProgramFiles%\ShuyuanUsbMaker\elev\run-<guid>\`（`SetAccessRuleProtection($true,$false)`，仅 `S-1-5-18`/`S-1-5-32-544` 完全控制）复制 exe → 复核副本 SHA-256 == `$want` → 才从快照启动副本（`WorkingDirectory` = 原 exe 目录，`--classic`/`--image` 经 `$argB64` 原样转交）；不符就删快照目录并弹「无法以管理员身份启动：…」。测试钩子 `--elevate-plan <文件> [--elevate-plan-wait <毫秒>]` 只写启动计划、不弹 UAC。exe 109,568 B / sha256 `930a5ff4bee6f1c5ba9ba6d84464d0f241a040fb071b3fbfb3f516f061c7ed23`；`release/installer/windows/` 同步同字节。
2026-12-25 D1066 安全加固（CR-039，收口 D870 第 6 项）：`collect-install-log.ps1` 复制不再按字符串路径 `[System.IO.File]::Copy($f.FullName, $outFile, $true)`（`Get-ReportPlan` 检查 junction/硬链接之后、复制之前把已检查目录换成指向目录外的 NTFS junction 即被解引用，目录外文件被当普通文件复制进 `install-logs/<id>/`，`-Upload` 会随报告上传）。新增 C# 类 `SySafeCopy`（`CreateFileW` + `FILE_FLAG_OPEN_REPARSE_POINT` 打开源文件，同一句柄 `GetFileInformationByHandle` 复核 `ATTR_REPARSE` / `ATTR_DIRECTORY` / `NumberOfLinks != 1`，`GetFinalPathNameByHandleW` 取最终路径并与计划路径比对，不符抛 `source path resolved elsewhere`；句柄大小与读循环受剩余 20 MiB 预算限制；从同一句柄写到 `FileMode.CreateNew` 新文件并 `Flush(true)`）；复制循环改用 `$copiedBytes` / `$maxReportBytes = [int64](20 * 1024 * 1024)` / `$remain` + `[SySafeCopy]::CopyRegularFile($f.FullName, $outFile, $f.FullName, $remain)`，被换报告整份 `skipped during copy` 并继续下一份。脚本 477 → 643 行 / 21,577 → 28,826 B，sha256 `5a031897e7c6ae0c7551c277b1f400ba6760b2663c6618c233af34e7a82a5576`。验证 `d1066_verify.ps1` 12 PASS / 0 FAIL / 0 SKIP（连跑 3 次）：旧版同竞态 `rc=0 leaked=OUTSIDE_SECRET_D1066`，新版两次 `rc=1 watcher_rc=0 leaked=[]` 且日志 `source path resolved elsewhere: …\outside\a.txt`；正常路径 pwsh 7 与 Windows PowerShell 5.1 均 `rc=0`；硬链接、`-FromPath` junction 仍拒。边界：非管理员、无文件符号链接权限（只用目录 junction 竞态，最终组件 file symlink 由 `ATTR_REPARSE` 句柄属性检查覆盖）；未实测 `-Upload` 链路、未在管理员会话 / 真实 U 盘卷复测；**源码已加固，下载物 `downloads/usb-maker/` 内 exe 不包含本脚本，无需重打包**。


仓库内下载副本：`downloads/usb-maker/` ——四端 U 盘制作工具下载物都集中在这一个目录（Windows `shuyuan-usb-maker.exe` + `.sha256`、`run-unblocked.cmd`、Linux tar.gz、macOS zip、OpenHarmony HAP 及各自 `.sha256`、汇总清单 `SHA256SUMS`、`README.md`；GitHub Release `usb-maker-v2.0.5` 同步提供旧版附件）。`release/installer/windows/` 是本地构建产物目录，不入库。

## 产物

- `release/installer/windows/shuyuan-usb-maker.exe`
- `release/installer/windows/shuyuan-usb-maker.exe.sha256`
- `release/installer/windows/run-unblocked.cmd`（解除网络锁定标记并启动 exe）
- `scripts/installer/windows/collect-install-log.ps1`（收集安装失败报告包到 `install-logs/`）
- 源码：`scripts/installer/windows/ShuyuanUsbMaker.cs`
- 应用图标：`scripts/installer/windows/shuyuan-usb-maker.ico`（由 `scripts/installer/windows/make-icon.py` 从 `assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png` 生成，含 16/24/32/48/64/128/256 px 帧）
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
2. 双击运行：图形界面启动时立即弹出 UAC 管理员授权（点“是”），随后弹出**启动警告弹窗**（写入会彻底清空整块 U 盘、不可恢复；并提示 3A6000 上机前关闭 Secure Boot 与 CSM；选项 `我已了解，继续使用` / `退出工具`）；选“继续使用”后，选中/拖入镜像后**自动校验**（也可手动点 **校验镜像**）；校验 `.sha256`、SHA-256、MBR/GPT 签名、GPT 主/备头 CRC32、备份 GPT 头、p1 EF00。
3. 插入 U 盘（至少 4 GiB 且大于镜像），点击 **刷新设备**，确认目标为 USB 整盘（下拉里显示型号、容量、盘符；系统盘已排除）。
4. 在确认框输入 `INSTALL`，点击右下角 **开始**（就绪后状态横幅变绿）；会弹出**“写入前再次提醒”弹窗**，列出目标磁盘型号/容量/盘符、镜像路径/大小、写入模式、读回校验、刷新分区表设置与上机启动提示（关闭 Secure Boot 与 CSM），选择 `继续写入（清空该 U 盘）` 或 `取消`（红色危险按钮为继续写入；默认焦点在“取消”，Enter/Esc 即取消）。
5. 启动时已通过 UAC 获得管理员权限；点击“开始”不会关闭重启窗口，也不需要重新输入 `INSTALL`。写入前提醒弹窗确认后才会执行写入。
6. 默认勾选 **写入后读回校验 SHA-256** 与 **写入后刷新 Windows 分区表**；进度区显示速度与剩余时间，日志面板可复制/保存。完成后安全弹出并重新插拔 U 盘。
7. 3A6000 上关闭 Secure Boot 与 CSM，启动菜单选择带 `UEFI:` 前缀的 U 盘。

## 安全设计

- 只枚举 `Win32_DiskDrive.InterfaceType = USB` 的磁盘，并排除系统盘所在磁盘；系统盘索引查询失败或 WMI 枚举异常时不再返回 `-1`/空列表蒙混过关，而是向界面报“USB 设备枚举失败，已禁止写入”并禁用写入按钮。
- 写入前校验镜像与旁路 `.sha256`，镜像校验除主 GPT 头/主分区表项 CRC32/`p1 EF00`/`alternateLBA` 外，还校验备份头 `alternateLBA == 1`、备份可用区/分区项数量与大小/`entriesCrc` 与主头一致，以及备份分区表项数组自身 CRC32 和逐字节等于主表项；并要求输入 `INSTALL`、二次确认磁盘信息。
- 写入使用 `\\.\PhysicalDriveN` 整盘 raw 写入（DD 语义），先枚举并锁定/卸载目标盘上的全部卷（含无盘符的 EFI 系统分区/恢复分区，按 `IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS` 匹配磁盘号）；不操作分区号。卷枚举/范围查询异常、目标卷打开失败、`FSCTL_LOCK_VOLUME` 重试 5 次仍失败或 `FSCTL_DISMOUNT_VOLUME` 失败均中止写入（仅空读卡器 `NOT_READY`/`NO_MEDIA` 跳过）。
- 写入前要求源文件长度精确等于已校验的镜像大小，写入按剩余字节封顶，未写满报“镜像写入不完整”，边写边算源文件 SHA-256 并在 `Flush(true)` 前要求与校验值一致；写后另行读回 SHA-256 比对；exe 未签名，若 SmartScreen 提示，按上文“SmartScreen 蓝色弹窗”处理，并以本目录 README 与 `.sha256` 核对。
- 若 U 盘容量大于镜像，GPT 备份头位于镜像末尾；多数 UEFI 固件按主 GPT 启动，工具不自动扩展 GPT。
- 日志（`shuyuan-usb-maker.log`）追加走 `LogFile.AppendLineSafe`（D1058 / CR-031）：路径链拒绝重解析点，`CreateFileW` 带 `FILE_FLAG_OPEN_REPARSE_POINT` 后在句柄上复核非重解析点/非目录/`NumberOfLinks == 1`，再经同一句柄追加 → 以管理员身份运行也不会被 junction/硬链接带写到别的文件。

## v2.0：借鉴 Rufus 4.15 的改动（2026-12-18）

对照 `rufus-4.15.exe`（Rufus 4.15.2396，GPLv3）的界面与公开行为，本工具做了以下借鉴（**只借鉴设计与交互，未复制任何 Rufus 代码，不改变本仓库 Apache-2.0 许可**）：

| Rufus 的做法 | 本工具 v2.0 的落地 |
|---|---|
| 顶部分区：设备 / 引导选择 / 选项 / 状态 | 窗口重排为“设备 → 镜像文件 → 写入设置 → 状态 → 日志”五段，固定展示 `GPT / UEFI (non-CSM) / DD 镜像模式 / FAT32` 选项 |
| 设备下拉显示容量与盘符（如 `(F:) [8 GB]`） | 设备下拉显示 `PhysicalDriveN | 型号 | 容量 GiB | 盘符 | USB`；底部显示“发现 N 个 USB 设备” |
| 绿色 READY 状态条 | 大号状态横幅：灰=待机、黄=待解锁、绿=就绪/完成、红=失败 |
| 选择镜像即校验、校验和显示 | 选文件 / 拖放 `.img` 进窗口即自动校验；校验项在原有 SHA-256/`.sha256`/MBR/GPT/p1 EF00 基础上，增加 **GPT 主头 CRC32、分区表项 CRC32、备份 GPT 头存在与 CRC32、alternateLBA 与镜像大小一致** |
| 活动日志（可查看/复制） | 日志面板（时间戳）+ **复制日志** + **保存日志…**；并自动追加到 exe 同目录 `shuyuan-usb-maker.log`（不可写则忽略） |
| 写入进度更细 | 进度区显示 已写/总量 MiB、MiB/s、剩余时间；状态横幅同步 写入 % / 读回校验 % |
| 写后让系统重新识别设备 | 勾选“写入后刷新 Windows 分区表”时调用 `IOCTL_DISK_UPDATE_PROPERTIES`，无需重插即可看到新分区 |
| 拖放镜像文件到窗口 | 支持把 `.img` 拖入窗口直接校验 |
| 版本/命令行信息 | 新增 `--version`；位置参数直接给镜像路径等同于 `--image` |

未借鉴/不适用项：ISO 模式与文件系统格式化（本镜像必须 DD 原样写入）、持久化分区、坏块多遍扫描、Windows To Go、下载 ISO（均与枢元安装盘无关或超出当前范围）。

## v2.0.5：弹窗加入关闭 Secure Boot 与 CSM 提示（2026-12-20）

- **启动警告弹窗**：在“写入会彻底清空 U 盘”之后新增“上机启动前请确认（龙芯 3A6000 主板固件）”：关闭 Secure Boot（安全启动，当前安装镜像未签名）、关闭 CSM（兼容模式）并将启动模式设为 UEFI only、启动菜单选择带 `UEFI:` 前缀的 U 盘。
- **写入前再次提醒弹窗**：在刷新分区表设置之后新增“上机启动提示：在 3A6000 主板固件中关闭 Secure Boot 与 CSM（UEFI only），启动菜单选带 UEFI: 前缀的 U 盘。”
- **版本与产物**：2.0.4 → 2.0.5；exe 68,096 B，SHA-256 `cfd8967d77e049f1cf7ea530204b88622b5110d9e941e3e3d03277b02ad5396a`。
- **实测**：`build-exe.ps1` 编译通过；`--version --silent` → `shuyuan-usb-maker 2.0.5`（rc=0）；二进制包含新增弹窗文案（UTF-16 检索命中）；`--check-image --silent` 对真实镜像 rc=0。GUI 弹窗未重新截图验收。
- **边界**：写入逻辑/图标/提权逻辑不变；未重新执行物理 U 盘写入。

## v2.1.0：新增「铸简台」四幕小白向导（`--zhuojian`，2026-12-25）

- **模式开关**：`shuyuan-usb-maker.exe --zhuojian [--image <img>]` 进入自绘四幕向导——选玉（选择 U 盘）→ 验卷（选择安装镜像）→ 铭刻（开始制作）→ 封验（制作完成）；不带 `--zhuojian` 仍是原 WinForms 表单（Rufus 风格，行为不变）。`Program.Main` 的 UAC 提权重启会透传 `--zhuojian` 与 `--image`。
- **界面**（`YingshiForm`，980×660 固定窗，`DrawScene` 全自绘、无常驻定时器/动画，低配友好；玄青底 + 鎏金线 + 朱砂警示 + 玉牌/印章按钮）：
  - **选玉**：WMI 枚举可移动 U 盘卡片（型号 / 约 X GB / 盘符）；单个可用盘自动选中，多盘必须点选；容量 < 4 GiB 或小于已选镜像的 U 盘灰置为“容量不足 · 不可选”；新增 `DiskEnumerator.GetLockedDisks(out error)` 把系统盘（`DiskInfo.IsSystemDisk=true`）与非 USB 盘作为灰置锁定卡片展示（“系统盘 · 已锁定不可选 / 非 U 盘 · 不可选”），**绝不进入可写列表**，也没有任何“强制选系统盘”的入口。
  - **验卷**：默认依次在 exe 同目录 / 当前目录 / `release\installer` / 上溯 3 层父目录 / `Downloads` 查找 `shuyuan-install-usb.img`，可点【选择其他镜像…】；后台仍走 `ImageValidator.Validate`（SHA-256、MBR/GPT、主/备头 CRC32、p1 EF00），只显示“镜像正常 / 镜像损坏 · 请重新下载安装包”，不向小白展示哈希与工程术语；损坏或校验中【下一步】置灰。
  - **铭刻**：朱砂警示卷轴“将清空该 U 盘所有数据，是否继续？”；默认焦点【止 · 取消】（键盘回车 / Esc 均等同【止】，不会误触清空），必须鼠标点击【准 · 开始制作】；写入强制 `VerifyAfter=true`（写后读回 SHA-256）并复用既有 `UsbWriter.Write`（卷锁定/卸载、写中源哈希、fail-closed）；写入中显示进度条与“正在写入… / 正在读回校验…”（0–100 / 100–200），进度只前进不倒退，写入中禁止关窗。
  - **封验**：成功显示“制作完成 · 启动盘已就绪”（“请拔出 U 盘，在目标设备上从 U 盘启动（需关闭安全启动与兼容模式）；真机启动以目标设备实测为准”）；失败显示白话原因 + 诊断码（E01 管理员 / E02 占用 / E03 容量 / E04 枚举 / E05 镜像或读回 / E09 其它）+【重试】【换个 U 盘】【安全退出】。
- **版本与产物**：2.0.6 → 2.1.0（`AssemblyVersion/FileVersion 2.1.0.0`，窗口标题 / 启动日志 / `--version` 同步）；`build-exe.ps1 -OutDir downloads\usb-maker` → exe 97,792 B，SHA-256 `3ff31adf5fd413785223d873fc5b667d4de77ee900f443a106e2f466237e6381`；已同步 `release/installer/windows/`。
- **实测**：`--version --silent` → `shuyuan-usb-maker 2.1.0`；GPT fixture `--check-image --silent`：合法镜像 rc=0、坏备份头 rc=1（`Start-Process -Wait` 取退出码；注意 PowerShell 直接 `&` 不会等待 GUI 子系统进程，`$LASTEXITCODE` 会是旧值）。新增 `--zhuojian-preview <dir>`（离屏渲染，不提权、不弹窗）导出 7 张 980×660 PNG 到 `release/installer/zhuojian-preview/`：01 选盘（2 个可用盘 + 系统盘/非 U 盘锁定卡片）、02 验卷正常、03 验卷损坏、04 朱砂确认、05 写入 62%、06 完成、07 失败。
- **边界**：`--zhuojian` 的**真实窗口交互流程**（WMI 卡片回填、UAC、鼠标命中与 hover、后台线程、真实物理 U 盘写入）**未做交互式实测**——本机无物理 U 盘且无法自动点 UAC；预览图与真实界面走同一 `DrawScene` 绘制路径，但数据是伪造的离屏渲染，不等于交互验证。默认启动仍是原表单，旧流程不受影响。

## v2.3.1（D1083）：Linux / macOS 同步升 v2.3.1 + 下载物换 v2.3.1 包 + 文档占位符修复（2026-12-26）

- **背景**：D1082 把 Windows 升到 v2.3.1 后 Linux / macOS 仍 v2.3.0（三端版本口径再次不一致）；另 D1082 文档更新脚本在 3 份文档残留 16 处未替换模板占位符（CS_SHA / SM_SHA / EXE_SHA / SUMS_SHA / PASS_N），且本文件「命令行校验」处 `--version` 注释仍写 2.3.0。
- **Linux / macOS 升 v2.3.1**（功能同 v2.3.0，仅版本口径与重打包）：Linux `VERSION="2.3.0"` → `"2.3.1"`（头注释 + 打包脚本 `VERSION` + 测试 T8 / T9 断言）；macOS `VERSION` 与头注释、`Info.plist` 两处、`build-macos-package.py`（`VERSION` / 输出名 / `使用说明.txt` 首行）、`test-zhuojian-flow.sh` T9 / T10 断言。无头流程测试：Linux **129 PASS / 0 FAIL**、macOS **133 PASS / 0 FAIL**（mock zenity / mock osascript，未真实桌面 / 真实 macOS 实测）。
- **重打包**：`shuyuan-usb-maker-linux-v2.3.1.tar.gz` 56,224 B / sha256 `3e71d1a93574735807d23d56b84850f289b617d2893955ae18242231140d55eb`；`shuyuan-usb-maker-macos-v2.3.1.zip` 131,015 B / sha256 `b72fe6e325ed4827c46b79797cbc58d260301580af957f42893b26b15ebf9011`（9 条目、解包脚本与工作树逐字节一致、`--version` → `shuyuan-usb-maker (macOS) 2.3.1`、`使用说明.txt` 首行 v2.3.1）；`downloads/usb-maker/` 移除 v2.3.0 两包（旧包在 `release/installer/{linux,macos}/` 归档），`SHA256SUMS` 重建（493 B / 5 行 / `ecadb81e442016a71e148bd0172438cb0511b589b5f0820107654875f2af3def`）。Windows exe、OpenHarmony HAP 未重建（HAP 仍 v2.1.1）。
- **文档**：本文件「命令行校验」处 `--version` 注释 2.3.0 → 2.3.1；CHANGELOG / 31 号 / 45 号占位符按 D1082 实测值回填；`downloads/usb-maker/README.md` 重打包（二十）+ 表与 sha 表换 v2.3.1；`scripts/installer/linux/README.md`、`scripts/installer/macos/README.md`、`scripts/README.md` 同步升 v2.3.1。

## v2.3.1（D1082）：铸简台界面口径对齐 Linux/macOS + 四端下载物集中（2026-12-26）

- **背景**：用户反馈「Windows 版本界面怎么没有和其他版本一致」。对照 Linux（`scripts/installer/linux/shuyuan-usb-maker.sh`，zenity）/ macOS（`ShuyuanUsbMaker.app`，osascript）的「铸简台」：四幕标题有「第一步 · 选择 U 盘（选玉）」等古典副标，Windows 只有「选择 U 盘」；Windows 选盘卡片显示盘符并把系统盘 / 非 U 盘画成锁定灰卡，而 Linux / macOS 只列 USB 整盘、系统盘不显示；Windows 验卷幕有【上一步】、通过后按钮叫【下一步】而非【用这个镜像】、坏镜像文案不同；完成幕、失败页（【换个 U 盘】vs【换一个 U 盘】、【保存诊断】位置）与诊断码 E10 也对不上。本轮**只改 Windows 去对齐 Linux / macOS**（Linux / macOS 源码与 mock 测试一行未动）。
- **界面改动**（`YingshiForm`；`ShuyuanUsbMaker.cs` 3464 行 / 170,348 B / `4889e734…d2725` → **3486 行 / 173,870 B / `6774f134d261f18ee9637362d22b93bc3c516f54d4cf80d15783ddd73e31cbfa`**，+24/−2）：
  - 页头主标题 `枢元启动盘制作 · 铸简台`（副标仍 `为枢元营室铸造一枚启动玉简`）；四幕标题与副文对齐 Linux：`第一步 · 选择 U 盘（选玉）` / `第二步 · 选择安装镜像（验卷）` / `第三步 · 开始制作（铭刻）` / `第四步 · 制作完成（封验）`；
  - **选盘幕**：只列 USB 整盘卡片（`型号` / `约 X GB · 序列号 <SerialNumber>`），去掉盘符与 `GetLockedDisks` 锁定灰卡（函数保留，v2.3.1 起铸简台不再展示）；过小 USB 盘仍灰置「容量不足 · 不可选」；单盘预选、多盘必须点选（预览多盘默认不预选）；鼠标命中改用 `cardDiskIds`（按 `DiskInfo.Index`，修原 `cardRects[i]` 与 `disks[i]` 下标错位的隐患）；按钮【安全退出】【刷新】【下一步 · 选好了】（未选盘置灰）；
  - **验卷幕**：通过 `已找到安装镜像：` + `文件名（约 X）` + `镜像检查通过，可以用于制作启动盘。`；坏镜像副文 `这个安装镜像不完整或已损坏。`、卡内 `（文件：<name>）` + `请重新下载安装包，或选择另一个镜像文件。`；不再显示完整路径；按钮【安全退出】【选择其他镜像…】【用这个镜像】（仅校验通过且不在校验中才可点）；去掉【上一步】；
  - **确认幕**：朱砂卡 `将清空这只 U 盘的全部数据，而且无法恢复：` + `  U 盘：<model>（约 X）` / `  镜像：<file>（约 X）` + `点【止 · 取消】不会写入任何数据。确定开始制作吗？`；默认焦点【止 · 取消】，另附两行 Windows 专属键盘说明（`默认选中【止 · 取消】；回车或 Esc 等同【止 · 取消】，不会因为误触而清空 U 盘。` / `要开始制作，请用鼠标点击【准 · 开始制作】。`）；按钮【止 · 取消】【准 · 开始制作】；
  - **制作中**：副文 `铭刻 · 正在写入并校验，通常需要几分钟。` + `请勿拔出 U 盘，也不要关闭本窗口……` + `写完后会自动读回校验，请耐心等待。`；
  - **完成幕**：`启动盘已就绪，请拔出 U 盘。` + 居中准印 + `下一步：把 U 盘插到 3A6000 上，开机时选择从 U 盘启动，就能进入枢元安装程序。` + `（若主板设置里开着“安全启动”，请先把它关掉。）`；按钮【再做一个】【完成】；
  - **失败页**：`诊断码：Exx（可交客服查看）`；按钮【安全退出】【换一个 U 盘】【保存诊断】【重试】（默认焦点【安全退出】）；`TranslateWriteError` / `ClassifyDiag` 最前新增 `E10`（`工具文件` / `位置不安全` / `完整性无法确认` / `摘要不符`）；
  - **键盘**：Esc 在选盘 / 验卷幕 = 安全退出、确认幕 = 回验卷、失败页 = 安全退出；Enter 在选盘 = 【下一步 · 选好了】、验卷 = 【用这个镜像】、确认幕 = 【止 · 取消】、完成 = 【完成】、失败页 = 【安全退出】；去掉 `B_BACK` 常量与 `lockedDisks` 字段；
  - **版本**：`2.3.0` → **`2.3.1`**（头注释、`AssemblyVersion/FileVersion 2.3.1.0`、`MainForm` 标题/标签/启动日志 3 处、`Program.AppVersion`）。
- **平台承载差异（保留，不改）**：Windows 为自绘常驻单窗，Linux / macOS 为一次性 native 弹窗；Windows 独有【刷新】按钮（WMI 热插拔重扫）、实时进度条「铭刻」幕、确认幕两行键盘说明。
- **真实窗体冒烟脚本重写**（`zhuojian-live-smoke.ps1`，144 行 / 7,654 B / sha256 `9238512f0243facedb079423847057444fe7b9b18542fcdd07287ab5201ecdfb`）：旧脚本用 `PostMessage WM_LBUTTONDOWN/UP (861,619)` 点击——本会话下对 git HEAD 导出的旧 v2.3.0 exe 同样无效（`SetCursorPos + mouse_event` 也不生效），判定为会话 / 桌面环境问题而非本次回归；改走 `WM_KEYDOWN VK_RETURN`（经 `ProcessCmdKey`）推进，旧点击先试、未生效再 Enter（`via=click|enter`）；`--image` 传参加引号防含空格路径被拆断；流程：抓 `live-01-window.png` → Enter 进验卷幕抓 `live-02-image-view.png` → Enter=【用这个镜像】进朱砂确认幕抓 `live-03-confirm.png`（不点【准 · 开始制作】，不写盘）→ 确认幕 Enter=【止 · 取消】回验卷幕抓 `live-04-back-to-image.png`（与 live-02 逐字节相同才算 `enter_on_confirm_is_cancel=True`）→ Esc 安全退出；成功判据 `advanced && confirmShown && backSame && (escaped || viaClose)` → exit 0。
- **下载物集中**：`downloads/usb-maker/` 现集中四端全部下载物（exe、`run-unblocked.cmd`、Linux tar.gz、macOS zip、OpenHarmony HAP + 各自 `.sha256` + `README.md`）；新增 `SHA256SUMS`（493 B / 5 行：`f3630cfc…798e  shuyuan-usb-maker.exe` / `d7f1cb8d…f0c5  run-unblocked.cmd` / `828234b6…07c9  shuyuan-usb-maker-macos-v2.3.0.zip` / `f3e51acb…46bd  shuyuan-usb-maker-linux-v2.3.0.tar.gz` / `ff27e800…aa22  shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`，`sha256sum -c` 5 条全 OK）；`.gitignore` 末尾加 `!downloads/usb-maker/*.tar.gz` 例外让 Linux 包入库；清掉目录下两个 `.sy-backup-*` 残留。
- **D1097（2026-12-26）**：Windows 版新增**版本化文件名** `shuyuan-usb-maker-windows-v2.3.1.exe`（与 `shuyuan-usb-maker.exe` 逐字节相同，112,128 B / `f3630cfc…798e`）+ 同名 `.sha256`（103 B，`<sha>  <文件名>`）；`shuyuan-usb-maker.exe` 保留为稳定别名（`run-unblocked.cmd` 仍按它启动）；`SHA256SUMS` 重建为 6 条（596 B / `535cb6b3…7414`）；发布 GitHub Release `usb-maker-v2.3.1`（Latest，Windows / Linux / macOS，8 附件）+ annotated tag `usb-maker-v2.3.1`；新增只读发布一致性校验器 `scripts/installer/check-usb-maker-release.sh`（离线 36 项 + `--online` 11 项）。详见 45 号 §7.95。
- **验证**：`build-exe.ps1 -OutDir downloads\usb-maker` → exe **112,128 B**，sha256 `f3630cfc69354d2607d504cecdde6a451a81ebd65752fdba1dc3580b0618798e`（`.sha256` 66 B / CRLF 与 `release/installer/windows/` 同步）；`--version --silent` → `shuyuan-usb-maker 2.3.1`；合法 GPT fixture `--check-image --silent` rc=0；`--zhuojian-preview` 8 张 980×660 PNG 重出（选盘幕两盘均「点击选择」、带序列号、无锁定卡）；`zhuojian-live-smoke.ps1` exit=0（窗口标题 `枢元启动盘制作 · 铸简台` 986×689；真机一只 aigo U312 约 62.9 GB · 序列号 0B9C95DD9070 自动选中；确认幕 `U 盘：aigo U312 USB Device（约 62.9 GB）` / `镜像：00-base.img（约 1 MB）`；`enter_on_confirm_is_cancel=True`；`esc_closed=True`）；`d1082_verify.sh` **132 PASS / 0 FAIL** ×3 逐字节一致。
- **边界**：不是真实 U 盘写入；未自动点 UAC；未上 3A6000 真机；本机鼠标消息注入在当前会话对旧版 exe 也不生效，真实窗体冒烟改走键盘（Enter / Esc）推进，未验证鼠标点击链路（`OnMouseClick` 命中逻辑改动只在离屏预览与代码审读层面）；Linux / macOS 仍 v2.3.0，OpenHarmony 仍 v2.1.1。

## v2.3.0 重打包（D1081）：ImageValidator 与共享校验器同口径（2026-12-25）

- **背景**：共享校验器文档写着「核心校验项与 Windows 版 ImageValidator 对齐，并额外执行……」，反读即 Windows 少了共享校验器（`scripts/installer/common/shuyuan-verify-image.py` / `.pl`）的若干硬性检查——构造过的镜像可以在 Windows 显示「镜像正常」而在 Linux/macOS 被拒。本轮把 Windows 补齐到同一口径，并新建五端一致性回归固化（`scripts/installer/tests/`）。
- **补齐的 7 类检查**（`ShuyuanUsbMaker.cs` 3282 行 / 161,470 B / sha256 `55e4b442…fa73` → **3464 行 / 170,348 B / sha256 `4889e7341d74790e7a18b879c6c9e820754a12154d54d9cf4883af8ecd4d2725`**，+182 行；版本号保持 v2.3.0）：
  1. **MBR 0xEE**：55AA 之后检查 4 个槽位任一 `type==0xEE`（`镜像 MBR 缺少 0xEE 保护分区表项`）；
  2. **GPT 主头**：`revision`（offset 8）必须 `0x00010000`（`GPT 头 revision 异常: 0x%08x`）、保留字段 offset 20..23 全零（`GPT 头保留字段非零`）；
  3. **分区表项语义**：新私有 `ValidatePartitions(entries, numEntries, entrySize, firstUsable, lastUsable)`——非空项唯一 GUID 全零 / 重复、`first>last` 倒置、`first<first_usable || last>last_usable` 越界、按 `first,last,序号` 排序判 `first<=prev_last` 重叠、无有效项报 `GPT 没有有效分区项`；文案逐字对齐 py `_validate_partitions`；
  4. **备份头**：`bRevision==0x00010000`、备份保留字段全零、磁盘 GUID（offset 56..71）与主头逐字节一致（`GPT 备份头磁盘 GUID 与主头不一致`）；
  5. **符号链接 / 重解析点**：镜像与 `.sha256` 先 `File.GetAttributes & ReparsePoint`（新私有 `IsReparsePoint`，只判最终组件，与 lstat 语义一致）→ 拒（`镜像文件不能是符号链接: …` / `校验文件不能是符号链接: …`）；判定在 `File.Exists` 之前；
  6. **sidecar 首行**：改读最多 4098 字节取首行，首行（不含换行）>4096 字节报 `校验文件首行过长（上限 4096 字节）`（与 py `readline(MAX_SIDECAR_LINE+2)` 同口径）；空文件仍报 `校验文件为空`；
  7. **弱化替换检测**：校验结束前复核镜像仍存在且长度未变（`镜像文件在校验期间发生变化（长度改变或已被移除）`）；py 是 fstat 身份 + 路径 inode 复核，Windows 这条是弱化版，代码注释已写明边界。
- **未改**：`UsbWriter` 写入引擎、铸简台界面、自提权、版本号（仍 v2.3.0）、`--check-image` 返回值语义（0 通过 / 1 失败）。
- **五端一致性回归（新增）**：`scripts/installer/tests/gen-gpt-fixtures.py`（498f34443828…，37 个 1 MiB GPT fixture：4 accept［合法基线、sidecar 匹配、0xEE 放第 2 槽位、硬链接］/ 33 reject［11–13、17–23、25–39 结构变异 + 40 镜像符号链接、41 sidecar 符号链接、42 sidecar 首行 5065 字节］，自动重算 CRC，确定性）；`scripts/installer/tests/cross-validator-parity.sh <fixture-dir> <win-exe>`（74b5bb69e231…，WSL 下驱动五端：Windows exe 经 interop 用 `wslpath -w` 目录拼 Windows 路径 + `--check-image … --silent` 取退出码；Python；Perl `LC_ALL=C`；Linux 铸简台 `--check-image --image`；macOS 铸简台 `--check-image`；逐 fixture 比退出码并输出 TSV）。
- **实测**：旧 exe（`68f3490f…c93e`）在 37 例上 **24 OK / 13 DIVERGE**（11-mbr-no-ee、12-gpt-revision、13-gpt-reserved、17-unique-zero、18-unique-dup、19-lba-inverted、20-lba-outside-usable、21-overlap、31-backup-disk-guid、32-backup-revision、33-backup-reserved、39-p1-first-below-usable、42-sidecar-long-line 全部 win=0 放行而 py/pl/linux/macos=1）→ 新 exe **`SUMMARY total=37 ok=37 diverge=0`**（37/37 全一致；37×5 = 185 个退出码全部等于期望）；新 exe 校验正式镜像 `release/installer/shuyuan-install-usb.img` rc=0、d1080 旧 fixture rc=0、43 硬链接 rc=0；`--version --silent` 仍 `shuyuan-usb-maker 2.3.0`。
- **顺带修 Linux 端同类口径差**：`scripts/installer/linux/shuyuan-usb-maker.sh`（69,228 B / 1472 行 / `02305e17…4546`）的 `verify_image()` 在 `readlink -f` 之前加 `if [[ -L "${IMAGE}" ]]` 拒绝符号链接镜像（34 例基线里 `40-symlink-valid` 五端仅 linux=0 放行）；`test-zhuojian-flow.sh` 126 → **129 PASS / 0 FAIL**（T8 新增 3 条：符号链接 rc=1、提示原因、父目录是链接 rc=0）。
- **产物**：`build-exe.ps1 -OutDir downloads\usb-maker` → exe 109,568 → **112,128 B**，sha256 `68f3490f03636bd4d0aa62c885a73acc465e93a4afbd2b39662a9e014658c93e` → **`90640399da2b6318d0310f4adf396ddf364fd15a89cae9df72f80a02c8f1d1bd`**（`.sha256` 与 `release/installer/windows/` 同步）；Linux 包 54,732 → **56,030 B** / sha256 `f3e51acb6b6dfd6146c4cda1b63e1397445916c53ac7a8cbd1783fa0182a46bd`（`release/installer/linux/` 同步，`.sha256` 更新）；macOS zip、OpenHarmony HAP 未重建。`d1081_verify.sh` **77 PASS / 0 FAIL** ×3 逐字节一致。
- **边界**：本机无创建 NT 符号链接权限（`New-Item -ItemType SymbolicLink` 需管理员）——链接分支用 WSL 符号链接（NTFS 重解析点 `IO_REPARSE_TAG_LX_SYMLINK`）验证，真实 NT 符号链接 / junction 形态未独立实测；Windows 替换检测只做长度 / 存在性复核（非 py 的 fstat 身份）；未真实 U 盘写入、未跑真实窗体交互冒烟（界面代码未改）。

## v2.3.0：版本号与 Linux/macOS 对齐（2026-12-25）

- **背景**：Windows exe 已随 D1064（CR-037，13:21）重打包（109,568 B / SHA-256 `930a5ff4…ed23`），铸简台四幕默认入口、太极微动、失败页【保存诊断】与 CR-029 / CR-031 / CR-037 加固都在，功能并不落后；但版本号停在 2.1.1（`AssemblyVersion` 2.1.1.0、窗口标题、启动日志、`Program.AppVersion`），而 Linux / macOS 已升到 v2.3.0 → 下载页三端版本号不一致。本轮把 Windows 版本号对齐到 **v2.3.0**，三端同一版本口径。
- **改动（只动版本号，7 处）**：`ShuyuanUsbMaker.cs` 3281 行 / 161,323 B / sha256 `b3a97d74…b9355f` → **3282 行 / 161,470 B / sha256 `55e4b442846b0e39771d4bcfa8ca1f4ff5337eb9db851624d51f986135d9fa73`**（+8/−7）：第 3 行头注释、第 4 行新增对齐说明、第 31/32 行 `AssemblyVersion("2.3.0.0")` / `AssemblyFileVersion("2.3.0.0")`、第 1121 / 1133 行窗口标题与内标题、第 1380 行启动日志、第 3053 行 `AppVersion = "2.3.0"`；`2.3.0` 出现 9 次 / 8 行，`2.1.1` 只在第 4 行说明「功能同 v2.1.1」1 处。写入引擎（`UsbWriter.Write`）、镜像校验（`ImageValidator`）、铸简台界面与自提权逻辑一行未改。
- **版本与产物**：`build-exe.ps1 -OutDir downloads\usb-maker` → exe **109,568 B**（大小不变），SHA-256 `68f3490f03636bd4d0aa62c885a73acc465e93a4afbd2b39662a9e014658c93e`（`FileVersion` / `ProductVersion` 2.3.0.0）；`downloads/usb-maker/` 与 `release/installer/windows/` 的 exe + `.sha256` 同步。
- **实测**：`--version --silent` → `shuyuan-usb-maker 2.3.0`（rc=0）；真实镜像 `--check-image … --silent` rc=0（约 21.6 s）；GPT fixture 合法 rc=0、坏备份头 rc=1、截断 1 MiB rc=1、不存在路径 rc=1；`--zhuojian-preview` 8 张 980×660 PNG + `preview.txt`；`zhuojian-live-smoke.ps1` 真实窗口 `exit=0`（窗口标题「枢元启动盘制作 · 铸简台」986×689，Esc 关窗）；`d1080_verify.ps1` **61 PASS / 0 FAIL** ×3 一致。
- **边界**：只改版本号与文档，不宣称重测写入路径——未真实 U 盘写入、未自动点 UAC、未上 3A6000 真机；Linux / macOS 仍 v2.3.0，OpenHarmony 仍 v2.1.1；GitHub Release 未发 v2.1.1 / v2.3.0。

## v2.1.1：铸简台设为默认入口 + 太极微动 + 失败页【保存诊断】+ 真实窗口冒烟（2026-12-25 深夜）

- **默认入口切换**：`shuyuan-usb-maker.exe` 双击/无参数启动即进入「铸简台」四幕向导（`--zhuojian` 仍接受，保留兼容）；`--classic` 回原 WinForms 表单（Rufus 风格，行为不变）。UAC 提权重启按 `--classic`/`--image` 透传；`--version`/`--check-image`/`--zhuojian-preview` 仍不需要管理员。
- **视觉**：制作中“铭刻”幕新增自绘太极微动（`DrawTaiji`，`System.Windows.Forms.Timer` 120 ms 只在 `VIEW_MAKING` 推进 15°/次，其余幕空转；离屏预览用静态 24° 帧）。
- **失败页【保存诊断】**：新增 `B_SAVE` 按钮（失败页按钮变为【安全退出】【换个 U 盘】【保存诊断】【重试】），点击后把诊断摘要写到 `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\zhuojian-<yyyyMMdd-HHmmss>.txt`（程序版本/诊断码/白话原因/所选 U 盘/镜像路径与 sha256/写入进度；只写本地、不上传），并在页面显示保存路径；保存失败显示“保存失败：…”。重试/换盘/再做一个时清空保存路径。
- **`--no-elevate`（仅界面冒烟用）**：跳过启动自提权，便于在无法自动点 UAC 的环境验证真实窗体；真正写入前 `StartWrite()` 仍检查 `Program.IsAdministrator()`，非管理员直接 `Fail(..., "E01")`，不绕过提权写盘。
- **版本与产物**：2.1.0 → 2.1.1（`AssemblyVersion/FileVersion 2.1.1.0`，窗口标题 / 启动日志 / `--version`）；`build-exe.ps1 -OutDir downloads\usb-maker` → exe **100,864 B**，SHA-256 `8bdcee9aad80676d8b17fbc91e757a7efebdc8ae510451ba752a954e992cdce0`；`downloads/usb-maker/` 与 `release/installer/windows/` 的 exe+`.sha256` 同步。
- **实测**：`--version --silent` → `shuyuan-usb-maker 2.1.1`（rc=0）；GPT fixture：合法 `usb-fixture.img` rc=0、坏备份头 `bad-backup.img` rc=1；`--zhuojian-preview` 出 8 张图到 `release/installer/zhuojian-preview/`（新增 `08-failed-diag-saved.png`：E05 读回校验失败 + 已保存诊断路径；`05-making.png` 带太极；`07-failed.png` 四个按钮）。新增 `scripts/installer/windows/zhuojian-live-smoke.ps1`：以 `--no-elevate --zhuojian --image <fixture>` 启动**真实窗体**（标题“枢元启动盘制作 · 铸简台”，986×689 含边框），等 3.5 s 后 `PrintWindow` 抓 `release/installer/zhuojian-live/live-01-window.png`——真机 WMI 枚举到 **aigo U312 USB Device（约 62.9 GB）自动选中**，系统盘 WDC WDS100T2B0C 显示“系统盘 · 已锁定不可选”，三块非 USB 硬盘显示“非 U 盘 · 不可选”；向客户区 (861,619) 发 WM_LBUTTONDOWN/UP 点击【下一步 · 选好了】进入“选择安装镜像”幕并等校验完成，抓 `live-02-image-view.png`（`usb-fixture.img`、`镜像正常 · 大小约 6 MB`、按钮【上一步】【选择其他镜像…】【下一步】）；连发两次 Esc（镜像幕→选盘幕→关窗）`esc_closed=True exit=0`，未进入确认/写入幕、未写任何块设备。
- **边界**：真实窗口冒烟**未点**到朱砂确认幕与写入（不触碰真实 U 盘）；UAC 自提权路径（不带 `--no-elevate`）未自动点击；管理员下真实写盘沿用 v2.0.1/v2.1.0 的 `UsbWriter.Write`（本轮未重跑）；Linux/macOS 仍 v2.1.2、OpenHarmony 仍 v2.1.1；GitHub Release 未发 v2.1.1。

## v2.0.6：重打包 2026-12-21 加固源码（2026-12-25）

- **重打包**：`build-exe.ps1 -OutDir downloads\usb-maker` 重新编译 v2.0.6，exe 73,728 B，SHA-256 `4073e698ab90066ec3ef0069ef266389a1c23c98330535ced40f883c2c45ed75`；`--version --silent` → `shuyuan-usb-maker 2.0.6`（rc=0）；已同步 `release/installer/windows/`、`downloads/usb-maker/` 与 `downloads/usb-maker/README.md`。GUI 弹窗与管理员卷锁定/真实 U 盘写入未重跑。
- **四端一致的 GPT 备份校验**：`ImageValidator` 与 Python/Perl/OpenHarmony 校验器同步补齐——主分区表位于主头可用区前；`2 <= firstUsableLBA <= lastUsableLBA < altLBA`；备份头 CRC 通过后要求 `b_alt_lba == 1`、备份可用区/分区项数量/大小/`entriesCrc` 与主头一致、备份分区表项位于备份可用区之后且不越过 `alt_lba`；再读备份分区表项校验 CRC32 等于 `b_entries_crc` 且字节等于主分区表项。
- **磁盘枚举 fail-closed**：`DiskEnumerator.GetSystemDiskIndex` 不再返回 `-1`（旧实现会让系统盘保护失效）；查询失败抛异常，`GetUsbDisks(out error)` 返回错误并在界面显示“USB 设备枚举失败，已禁止写入”。`UsbWriter.GetVolumesOnDisk` 对卷枚举/卷打开/`IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS` 失败抛 `IOException`（仅 `ERROR_NOT_READY(21)`/`ERROR_NO_MEDIA_IN_DEVICE(1112)` 空读卡器跳过），并校验返回长度与 `count`。
- **写入完整性**：`UsbWriter.Write` 对目标卷打开失败、5 次 `FSCTL_LOCK_VOLUME` 失败、`FSCTL_DISMOUNT_VOLUME` 失败直接抛错；写前要求源长度等于 `ImageSize`，按剩余长度封顶写入，`done != ImageSize` 报错，边写边算源 SHA-256 并要求与 `ExpectedSha256` 一致后才 `Flush(true)`。
- **实测**：GPT fixture 12 例（合法 + 11 负例）Python/Perl/C# harness 全 `12/12 PASS`；临时目录编译 exe 71,680 B（SHA-256 `e07a55810f830641b27535d6d50be7607e07fa380f0f1f3b54aa3bf6157b90a0`），`--check-image --silent` 合法 fixture/真实镜像 rc=0、坏备份头 `alternateLBA` 负例 rc=1，`--disks` 输出 `systemDisk=4 usbCount=1 error=<null>`；非管理员下卷打开返回错误 5 并 fail-closed（预期，正常 GUI 启动即 UAC 提权）。**边界（2026-12-21 当时，下载物尚未重打包）**：下载物当时仍为 v2.0.5；管理员卷锁定/卸载与真实物理 U 盘写入未重跑；未在界面截图验收新错误提示。

## v2.0.4：警告弹窗化与写入前显式选项弹窗（2026-12-18）

- **启动警告弹窗**：移除设备区红色内嵌警告文字（`lblDiskWarn`），窗口整体上移收紧布局（`ClientSize` 900×768）；主窗口 `Shown` 时弹出自定义 `ChoiceDialog`「重要警告」，说明 DD 写入会彻底清空整块 U 盘且不可恢复，并给出 `我已了解，继续使用` / `退出工具` 两个显式选项；选择退出则关闭程序。事件写入日志（`显示启动警告弹窗` / `用户已确认启动警告` / `用户在启动警告弹窗选择退出`）。
- **点击“开始”后的提醒弹窗**：`ChoiceDialog` 替换原 `MessageBox Yes/No`，标题「写入前再次提醒」，列出 PhysicalDrive 编号、型号、容量、盘符、镜像路径与大小、写入模式、读回校验、刷新分区表；按钮为红色危险按钮 `继续写入（清空该 U 盘）` 与 `取消`，默认焦点与 Enter/Esc 均为“取消”，避免误触；取消时日志记录 `用户在写入前提醒弹窗选择取消`。
- **版本与产物**：2.0.3 → 2.0.4；exe 67,584 B，SHA-256 `aa579c1cf8d253ae27bc648bbce105480cc7e4d77681b3f191cf8b25b0ee34a7`。
- **实测**：临时目录编译通过；`--version --silent` → `shuyuan-usb-maker 2.0.4`（rc=0）；`--check-image --silent` 对真实镜像 rc=0；临时 UI harness 截图核对两个弹窗与主窗口（启动警告弹窗可由测试定时器点击“我已了解，继续使用”关闭，日志写入 `显示启动警告弹窗`、`用户已确认启动警告`；主窗口布局无重叠、无红色警告行）。
- **边界**：其余写入逻辑/图标/v2.0.3 启动提权逻辑不变；未重新执行物理 U 盘写入。

## v2.0.3：启动即请求管理员权限，去掉“点开始时关闭重启”（2026-12-18）

- **原因**：v2.0.2 为 `asInvoker`，用户在普通权限窗口点“开始”并确认后，工具关闭当前窗口并以 `runas` 重新启动新窗口；用户观感为“闪退重启”，且新窗口不保留已输入的 `INSTALL`，需要重输一次，属于反直觉流程。
- **改动**：`Program.Main` 在创建窗口前检查管理员权限：非管理员时立即以 `Verb=runas` 启动自身（把 `--image <path>` 原样传入）并退出当前进程；UAC 只在启动时出现一次，管理员窗口随后正常显示。`OnWriteClick` 不再关闭/重启窗口。`--version` 与 `--check-image` 命令行校验仍在提权判断之前处理，不需要管理员权限。`app.manifest` 保持 `asInvoker`（避免命令行校验也被 UAC 拦）。
- **版本与产物**：版本号 2.0.2 → 2.0.3（`--version` 输出 `shuyuan-usb-maker 2.0.3`）；exe 65,024 B，SHA-256 `1f8de0d5fb3e810e71a67c25a3af866159b8325324451464c2359fdc5ea8daa4`。
- **实测**：临时目录编译通过；`--version --silent` 输出 `shuyuan-usb-maker 2.0.3`（rc=0）；`--check-image --silent` 对真实 `shuyuan-install-usb.img` 返回 0。UAC 启动路径沿用既有 `Verb=runas` 机制（v2.0.2 已验证可弹 UAC 并启动管理员实例），本版仅把调用点移到 `Main` 创建窗口前。
- **边界**：其余写入逻辑/图标与 v2.0.2 相同；未重跑物理 U 盘写入。

## v2.0.2：嵌入枢元主标应用图标（2026-12-18）

- **变更**：新增 `scripts/installer/windows/make-icon.py`，从品牌定稿 `assets/brand/logo/shuyuan-logo-primary-hero-dark-1024.png`（深底白标 A3 负空间方环，主色 `#F5F7F2`）生成多尺寸 `scripts/installer/windows/shuyuan-usb-maker.ico`（16/24/32/48/64/128/256 px 共 7 帧）；`build-exe.ps1` 编译时加入 `/win32icon:`，`MainForm` 显式用 `Icon.ExtractAssociatedIcon(Application.ExecutablePath)` 设置窗口图标。exe/资源管理器/任务栏/窗口标题栏均显示枢元主标；不涉及 U 盘分区或镜像改动。
- **版本与产物**：版本号 2.0.1 → 2.0.2（`--version` 输出 `shuyuan-usb-maker 2.0.2`）；exe 65,024 B，SHA-256 `f1496ff532d379599424b23121bceceb28f5c71729b242947612d728818c9a3a`。
- **实测**：`--version --silent` 输出 `shuyuan-usb-maker 2.0.2`（rc=0）；`--check-image --silent` 对真实 `shuyuan-install-usb.img` 返回 0；`System.Drawing.Icon.ExtractAssociatedIcon(exe)` 成功提取 32×32 图标，视觉为深底白色枢元主标；`.ico` 读取帧列表为 16×16/24×24/32×32/48×48/64×64/128×128/256×256。写入逻辑与 v2.0.1 完全一致，未重跑物理 U 盘写入。

## v2.0.1 修复：无盘符卷未锁定导致“对路径的访问被拒绝”（2026-12-18）

- **现象**：在 aigo U312 58.59 GiB U 盘（GPT，旧内容为 200 MiB ESP + 18.5 GiB HFS+，无盘符）上点“开始”后，日志立刻报“写入失败: 对路径的访问被拒绝。”。
- **根因**：v2.0 只通过 `Win32_LogicalDisk` 取盘符来锁定/卸载卷；该 U 盘没有盘符，卷锁定循环为空。`CreateFileW(\\.\PhysicalDrive5)` 虽成功，但首次 `WriteFile` 被 Windows 以 `ERROR_ACCESS_DENIED` 拦截（.NET 转为 `UnauthorizedAccessException`，默认消息即“对路径的访问被拒绝”）。另外 `FindFirstVolumeW` 返回的 `\\?\Volume{GUID}\` 带结尾反斜杠，直接 `CreateFileW` 会报 `ERROR_PATH_NOT_FOUND(3)`，需去掉结尾反斜杠。
- **修复**：新增 `UsbWriter.GetVolumesOnDisk()`：`FindFirstVolumeW/FindNextVolumeW` 枚举系统全部卷 → 去掉结尾反斜杠 → `CreateFileW` 打开 → `DeviceIoControl(IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS=0x00560000)` 按磁盘号过滤 → 对目标盘所有卷（含无盘符 ESP/恢复分区）重试 `FSCTL_LOCK_VOLUME` 并 `FSCTL_DISMOUNT_VOLUME`；写入异常时给出更明确的中文提示。版本号 2.0.0 → 2.0.1，exe 37,888 B，SHA-256 `826d12d2e537d3b7d984ec212fdf5bf69880b80db93794825a5ce72e69b6f384`。
- **实测（真机 U 盘）**：1）管理员 `diskpart clean` 清除旧 GPT → 新建 GPT + exFAT 单分区 `SHUYUAN_USB`（H:）→ 卷锁定/卸载后对 `\\.\PhysicalDrive5` 偏移 512 KiB 写入 4 KiB 并读回一致；2）用与 exe 相同的 `UsbWriter.Write` 代码路径（临时控制台 harness，`/main:Harness`）写真实 `shuyuan-install-usb.img`（2,949,661,184 B）：`GetVolumesOnDisk(5)` 命中 1 个卷，写入 + 读回 SHA-256 校验全程 229 s 成功（22:53:51 → 22:57:40），盘上出现 p1 512 MiB ESP（`c12a7328-…`）与 p2 2.3 GiB Linux 文件系统（`0fc63daf-…`）。3）`--version --silent` 输出 `shuyuan-usb-maker 2.0.1`。

## 命令行校验（可选）

```powershell
.\shuyuan-usb-maker.exe --check-image "F:\ShuyuanAgent OS\release\installer\shuyuan-install-usb.img" --silent
echo $LASTEXITCODE   # 0=校验通过，1=校验失败
.\shuyuan-usb-maker.exe --version --silent   # 输出 shuyuan-usb-maker 2.3.1（不需要管理员权限）
.\shuyuan-usb-maker.exe                      # 默认进入「铸简台」四幕向导（小白版）
.\shuyuan-usb-maker.exe --classic            # 原 WinForms 表单（Rufus 风格）
.\shuyuan-usb-maker.exe --zhuojian-preview .\zj-preview   # 离屏导出 8 张预览 PNG（不提权）
.\shuyuan-usb-maker.exe --no-elevate         # 跳过启动自提权（仅界面冒烟；真正写入仍被管理员检查拦下）
.\shuyuan-usb-maker.exe --elevate-plan plan.txt   # 测试钩子：把「将以 runas 启动的 PowerShell 路径/参数/自身摘要/解码脚本」写文件，不弹 UAC
```

## 已知边界

- 本工具在构建环境中完成了编译、`--check-image` 正/负例（真实镜像通过；全零假镜像、截断镜像、篡改分区表 CRC 均拒绝）与 GUI 启动/自动校验/日志落盘验证；v2.0.1 已用同一 `UsbWriter.Write` 代码路径在真实 U 盘（aigo U312 58.59 GiB）上完成 2.75 GiB 镜像整盘写入与读回 SHA-256 校验；**其他 U 盘、GUI 点击写入路径与 3A6000 真机启动未实测**，首次使用请先核对目标磁盘再写入。
- exe 内部通过 Win32 `CreateFileW` + `DeviceIoControl` 锁定卷；若被杀毒/安全软件拦截，请允许后重试或改用 Rufus DD 模式操作卡（`scripts/installer/RUFUS-WINDOWS.md`）。
- 仅支持 GPT + UEFI 安装盘；未签名镜像要求 Secure Boot 关闭；真机 3A6000 启动仍待验证。