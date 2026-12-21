# 枢元 OS 安装 U 盘制作工具 — OpenHarmony 版（v2.1.1）

把 `shuyuan-install-usb.img` 以 **GPT + UEFI (non-CSM) + DD raw** 模式写入整块 USB U 盘（手机/平板/2in1 需通过 OTG 连接 U 盘），供龙芯 3A6000 主板 UEFI 启动枢元安装器。交互逻辑与 Windows v2.0.5 / Linux v2.1.1 / macOS v2.1.1 对齐。

## 下载

| 文件 | 说明 |
| :--- | :--- |
| [`shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`](../../../downloads/usb-maker/shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap) | 未签名调试 HAP（252,279 字节，DevEco 26.0.1 `assembleHap` 产物） |
| [`shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap.sha256`](../../../downloads/usb-maker/shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap.sha256) | SHA-256 校验文件 |

- 版本：`2.1.1`（bundle `com.cnbprd.shuyuan.usbmaker`，versionCode `2101000`）
- SHA-256：`ff27e80098cdf3b0fec740d4d836adf352b403052d23a7b5bbfaba36125eaa22`
- 目标 SDK：`26.0.0`（DevEco Studio 26.0.1，`runtimeOS: HarmonyOS`，deviceTypes：phone / tablet / 2in1）

> ⚠️ 这是**未签名** HAP。开发者模式模拟器可直接 `hdc install -r`；真机/正式分发需用 DevEco「Project Structure → Signing Configs → Automatically generate signature」或自有签名证书重新签名后再安装。

## 使用流程（应用内）

1. **启动警告弹窗**：说明将使用 `GPT + UEFI (non-CSM) + DD raw` 写入整块 U 盘、数据不可恢复，并提示龙芯 3A6000 上机前关闭 Secure Boot 与 CSM（设为 UEFI only，启动菜单选带 `UEFI:` 前缀的 U 盘）；选项 `我已了解，继续使用` / `退出工具`。
2. **选择安装镜像**：点“选择安装镜像”，通过系统文档选择器选中 `shuyuan-install-usb.img`（需放在手机可读位置，例如下载目录）。应用自动校验大小、512 字节扇区、GPT 主头 CRC32、分区表项 CRC32、p1 为 `EF00`、alternateLBA、备份头 CRC32，并计算整文件 SHA-256。可选填期望 SHA-256 进行比对，点“重新校验”可复验。
3. **选择目标 U 盘**：手机通过 OTG 连接 U 盘后点“刷新 USB 设备”。只枚举 USB Mass Storage (BOT) 整盘设备（class 0x08 / subclass 0x06 / protocol 0x50），要求逻辑块 512 字节、容量 ≥ 4 GiB。
4. **写入设置**：固定 `GPT + UEFI (non-CSM) + DD raw`；默认开启“写入后读回校验（SHA-256）”。
5. **点击“开始制作安装 U 盘”**：先弹写入前提醒（包含上机启动提示：关闭 Secure Boot 与 CSM；`继续写入（清空该 U 盘）` / `取消`），再弹出 `INSTALL` 二次确认输入框（仅大写 `INSTALL` 可解锁）。
6. **写入 + 读回校验**：按 BOT CBW/CSW 协议 `WRITE(10)` 分块写入（每次 256 扇区 = 128 KiB），每块同时累计源镜像 SHA-256，写入循环结束后与期望值复核一致才发 `SYNCHRONIZE CACHE(10)` 刷盘，随后可选 `READ(10)` 读回整盘计算 SHA-256 与镜像比对。CSW 必须签名/标签/status 正确且 `residue == 0`，非零残留一律报错；写前校验镜像大小为正且 512 对齐、不超过 U 盘容量、期望 SHA-256 为 64 位十六进制；`open()` 在 TUR/探测失败时释放接口并关闭管道。进度与运行日志显示在界面底部。

## 构建

环境：DevEco Studio 26.0.1（默认路径 `F:\whale3d\deveco`），JDK 使用 DevEco 自带 JBR：

```powershell
$dev='F:\whale3d\deveco'
$env:DEVECO_SDK_HOME="$dev\sdk"
$env:JAVA_HOME="$dev\jbr"
$env:PATH="$dev\tools\node;$dev\jbr\bin;$env:PATH"
Set-Location -LiteralPath 'F:\ShuyuanAgent OS\scripts\installer\openharmony'
& "$dev\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`（构建告警仅有 ArkTS 异常声明/废弃 API/`createMd('SHA256')` 非全设备支持/无签名配置，`BUILD SUCCESSFUL`）。

## 已验证（2026-12-19，HarmonyOS Mate 90 Pro 模拟器；v2.1.1 重新构建）

- `hdc install -r entry-default-unsigned.hap` 成功（`install bundle successfully`）。
- `aa start -a EntryAbility -b com.cnbprd.shuyuan.usbmaker` 启动成功。
- 截图验收（存于 `release/installer/`）：
  - `openharmony-startup.png`：启动警告弹窗（含“彻底清空整块 U 盘”“退出工具 / 我已了解，继续使用”）。
  - `openharmony-main.png`：主界面（镜像卡片、目标 U 盘卡片、写入设置、开始按钮）。
  - `openharmony-second-warning.png`：未选镜像点“开始”时的拦截提示“未选择镜像”。
- 模拟器解锁备注：模拟器启动后黑屏需先 `hdc shell power-shell wakeup`，再 `uitest uiInput swipe 640 2400 640 500 400` 解锁；否则 `aa start` 会报 `10106102`（锁屏无法自动解锁）。
- 2026-12-21 写入器加固：DevEco 26.0.1 `hvigorw assembleHap` 重新构建 `BUILD SUCCESSFUL`（`entry-default-unsigned.hap`）；将新旧 `UsbBotWriter.ets` 用 TypeScript 转译后配 mock USB/fs/crypto 做 host 旧/新对比 `11/11 PASS`（CSW `residue` 非零、100 B 非对齐、超过容量、非法 SHA、写入中篡改源文件且 `verify=false` 五项旧成功→新拒绝；正常写入与读回不一致/CSW status/tag/sig 回归保持）。仍是编译与 host 逻辑测试，**未接真实 USB BOT 设备**。
- 2026-12-21 D662 校验器/界面加固：`ImageVerifier.ets::readExact` 改为循环读满，支持 `fileIo.readSync` 短读（`n<=0` 早退报错、`n>remain` 报错），修复旧版一次读取遇短读把合法镜像判坏；`Index.ets::validateImage` 快照开始时的期望 SHA-256 与镜像 URI，异步校验返回后若用户已改动则作废旧结果并要求重新校验，校验/写入期间禁用期望 SHA 输入框，防止旧期望值的“通过”覆盖新期望值。DevEco 26.0.1 `hvigorw assembleHap` `BUILD SUCCESSFUL`；TypeScript 转译 + mock fs 限长 256/3000/4096 B 旧/新对比 `9/9 PASS`（256 B 旧在偏移 0 报“期望 512 实际 256”，4096 B 旧在主分区表项报“期望 16384 实际 4096”，新版全部通过；错误期望 SHA、截断/提前 EOF、GPT 坏字节、非 512 对齐仍拒绝）。`Index.ets` 时序修复仅 HAP 编译与源码审查，未在模拟器/真机触发；下载物未重打包。

## 未验证 / 边界

- **真机 USB OTG + 真实 U 盘写入未实测**；模拟器没有可枚举的真实 USB Mass Storage 设备，因此 `scanUsbDisks` 仅验证了“未发现设备”的空状态显示。BOT 写入/读回逻辑按 USB MSC 规范实现，但未经真实硬件跑通。
- **仅支持 USB Mass Storage (BOT) 整盘**；UASP-only 设备（只暴露 UAS 接口的 USB 3.x 硬盘盒/SSD）不支持，界面与日志会提示未发现设备。
- 手机/平板需支持 OTG 且供电足以驱动 U 盘；建议使用带外接供电的底座或易驱线。
- 未签名 HAP 不能直接装到零售正式设备；`createMd('SHA256')` 在构建时有“系统能力非所有设备支持”告警，个别旧设备可能不支持 SHA-256 摘要，此时校验会失败报错，不会误放行写入。
- 必须使用本工具写入 **raw 镜像** `shuyuan-install-usb.img`，不使用 `.iso`。

## 源码结构

| 文件 | 职责 |
| :--- | :--- |
| `entry/src/main/ets/common/ImageVerifier.ets` | 镜像校验：大小/512 扇区/MBR/GPT 主+备头 CRC32/分区表项 CRC32/p1 EF00/altLBA，分块计算 SHA-256 |
| `entry/src/main/ets/common/UsbBotWriter.ets` | USB BOT 设备枚举与写入：requestRight → connect → claimInterface → TUR/INQUIRY/READ CAPACITY(10) → WRITE(10)/READ(10)/SYNCHRONIZE CACHE(10) |
| `entry/src/main/ets/pages/Index.ets` | 深色主界面、启动警告/写入前提醒/`INSTALL` 二次确认弹窗、进度与日志面板 |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 应用入口，深色系统栏 |
| `AppScope/`、`entry/src/main/resources/` | 应用名“枢元 U 盘制作工具”、枢元主标图标（hero-dark 品牌图） |