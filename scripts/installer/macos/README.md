# 枢元 OS 安装 U 盘制作工具 — macOS 版（v2.3.1「铸简台」）

把 `shuyuan-install-usb.img` 以 **GPT + UEFI (non-CSM) + DD raw** 模式写入整块 U 盘，供龙芯 3A6000 主板 UEFI 启动枢元安装器。应用形态为原生 `ShuyuanUsbMaker.app`（bash + osascript 弹窗 + `diskutil` + `dd`），v2.2.0 起图形入口改为**「铸简台」四幕小白向导**（选玉 → 验卷 → 铭刻 → 封验），与 Windows v2.1.1、Linux v2.3.0 同一套白话流程；**v2.3.0 失败页新增【保存诊断】**（本地诊断文件，权限 600，不上传），写入安全逻辑与提权快照机制沿用 v2.1.2；**v2.3.1 版本口径对齐 Windows v2.3.1**（功能同 v2.3.0，仅版本号 + 重打包）。

## 下载与首次打开

从仓库 `downloads/usb-maker/` 获取：

- `shuyuan-usb-maker-macos-v2.3.1.zip`（132,267 B）
- `shuyuan-usb-maker-macos-v2.3.1.zip.sha256`（SHA-256 `23361a63a332ed1d0fe43b4a78c65b8d44eda7cb9554b9bf69866454bbfb7f89`）

校验（macOS 自带 `shasum`）：

```bash
shasum -a 256 -c shuyuan-usb-maker-macos-v2.3.1.zip.sha256
```

解压后把 `ShuyuanUsbMaker.app` 拖到“应用程序”（或任意目录）。本应用**未做 Apple 开发者签名和公证**，首次打开时 Gatekeeper 可能提示“无法验证开发者”：

- 方法 A：访达中右键点击 `ShuyuanUsbMaker.app` → 打开 → 弹窗再点“打开”；
- 位置建议（D1060）：提权时启动器要求 `ShuyuanUsbMaker.app` 在「属主为 root 或你本人、路径链无符号链接、非所有人可写」的目录里（`/Applications`、`~/Applications` 满足；**不要**放在 `/tmp`、共享目录或别人的目录里，否则会以诊断码 E10 拒绝提权）。
- 方法 B：终端执行 `xattr -dr com.apple.quarantine /Applications/ShuyuanUsbMaker.app`；
- 可选：本机自签 `codesign --force --deep --sign - /Applications/ShuyuanUsbMaker.app`（仅消除本机部分提示，仍非公证）。

## 使用流程：铸简台四幕（双击即进入）

| 幕 | 白话标题（弹窗里显示） | 古典副标 | 做什么 | 后台安全动作 |
| :--- | :--- | :--- | :--- | :--- |
| 1 | 第一步 · 选择 U 盘 | 选玉 | `choose from list` 只列 `diskutil list external physical` 的外接物理整盘；列表项只显示“编号. 型号 — 容量”，`/dev/diskN` 不进弹窗；**只有一个可用盘时默认已选中，多个盘不预选、必须自己点选**；没插 U 盘时提示“未发现可用的 U 盘”，按钮【刷新】【安全退出】（默认【安全退出】） | 用户选中的编号映射回内部整盘路径；后续写入前仍走 `is_external_physical`/`check_target_not_root` |
| 2 | 第二步 · 选择安装镜像 | 验卷 | 自动找 `release/installer/shuyuan-install-usb.img`（及 `~/Downloads`、`~/Desktop`、`$SHUYUAN_IMAGE`）先校验：通过显示“镜像检查通过”+ 文件名 + 大小，按钮【用这个镜像】【选择其他镜像…】（**默认【选择其他镜像…】**）；坏了白话提示“这个安装镜像不完整或已损坏”，可【选择其他镜像…】或【安全退出】；【选择其他镜像…】走 `choose file`（只筛 `.img`），选完再校验、再确认 | 内置 `Contents/Resources/shuyuan-verify-image.pl`（macOS 自带 `/usr/bin/perl`，纯核心模块）：大小 ≥ 4096 B 且为 512 整数倍；`.sha256` 存在则必须匹配 SHA-256；MBR 55AA、GPT `EFI PART`；主 GPT 头 CRC32、分区表项 CRC32、p1 = EFI System GUID；`alternateLBA = 总扇区 - 1` 且备份 GPT 头 CRC32 正确 |
| 3 | 第三步 · 开始制作 | 铭刻 | 朱砂警示“将清空这只 U 盘的全部数据，而且无法恢复。”+ U 盘型号/容量 + 镜像文件名；按钮【准 · 开始制作】【止 · 取消】，**默认按钮【止 · 取消】**（关窗=取消）；点【止】回到第二幕重新选镜像；点【准】后弹系统管理员授权框（`osascript ... with administrator privileges`） | 确认后由 `diskutil info` 现场生成设备身份快照（`--device-id`）+ 镜像 `--sha`/`--size` 一起交给 `--elevated-write` 提权子进程；子进程在 root 下复核快照、镜像、外接整盘、非系统根盘、镜像不在目标盘上、容量，再 `diskutil unmountDisk force` + `dd of=/dev/rdiskN bs=1048576`（镜像先以 `O_RDONLY|O_NOFOLLOW|O_NONBLOCK` 打开并钉死 fd、在同一 fd 上复核普通文件 / 大小 / SHA-256 后经 stdin 喂给 dd） + `sync` + `head -c <镜像字节> /dev/rdiskN \| shasum -a 256` 读回比对 + `diskutil list` 检查 `1: EFI EFI` |
| 4 | 第四步 · 制作完成 | 封验 | 提权子进程返回成功才显示“启动盘已就绪，请拔出 U 盘，去 3A6000 上从 U 盘启动安装。”+“若主板设置里开着“安全启动”，请先把它关掉。”按钮【完成】【再做一个】；随后 `diskutil eject` 弹出 U 盘 | 写后读回 SHA-256 与 p1 `EFI` 分区检查全过才算成功，不假成功 |

**失败兜底**：预检（非外接物理整盘/系统根盘/容量 < 4 GiB/镜像大于盘/镜像在目标盘上/身份变化）或写入、读回、管理员授权失败 → 白话原因 + 诊断码，失败页选项面板（`choose from list`，因为 `display alert` 最多三个按钮）四选一【重试】【换一个 U 盘】【保存诊断】【安全退出】，**默认预选【安全退出】**（回车即安全退出；取消按钮也是“安全退出”，关窗=安全退出）：

| 诊断码 | 含义（白话） | 触发例 |
| :--- | :--- | :--- |
| E01 | 需要管理员权限才能写入 U 盘 | 取消系统授权框 / `not authorized` / error -128 |
| E02 | U 盘正被其他程序使用 | `unmountDisk` 失败 / `Resource busy` |
| E03 | U 盘容量小于安装镜像 | 盘 < 4 GiB，或镜像大于盘 |
| E04 | 这只 U 盘现在不可用 / 不是外接整盘 / 系统根盘 | 身份读取失败、已拔出、身份发生变化、`不是外接物理整盘`、`系统根盘` |
| E05 | 读回校验没有通过，或安装镜像不完整 | `读回校验不一致`、镜像相关失败 |
| E10 | 工具文件可能被替换，或所在位置不安全 | 提权启动器/子进程完整性拒绝（`elevated-refused`：路径属主/权限/符号链接、快照摘要不符、校验器非 root 属主） |
| E09 | 其它写入没有完成 | 兜底 |

弹窗里**不出现** `/dev/diskN`、DD、ISO、GPT、EF00、GRUB、INSTALL、CSM、UEFI、Secure Boot 等工程术语；这些只写日志 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`。

**【保存诊断】（v2.3.0）**：失败页选它会把本次失败现场写成一份本机诊断文件，弹窗只显示保存路径（另声明“本工具不会自动上传”），随后回到失败页可继续选【重试】【换一个 U 盘】【安全退出】：

- 路径：`~/Library/Application Support/ShuyuanUsbMaker/diag/zhuojian-<yyyyMMdd-HHmmss>.txt`（与 Windows `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\` 对应；无头测试可用 `SHUYUAN_ZJ_DIAG_DIR` 覆盖）；
- 内容：版本、生成时间、诊断码、白话原因、原始失败原因（工程细节，如 `ERR:…`）、所选 U 盘（`/dev/diskN`/容量/身份串）、安装镜像（路径/大小/SHA-256）、日志文件路径 + 末尾 60 行；
- `umask 077` 创建后 `chmod 600`；同名已存在自动加 `-2`…`-200` 不覆盖；写完复验非空普通文件非链接，失败 `rm -f` 不留半成品；**只写本地、不自动上传、不写桌面/下载目录**；
- 诊断目录不可写或是符号链接时 fail-closed（不跟随链接、不落任何文件），弹窗“没能保存诊断文件（目录不可写）…请记下诊断码：Exx，交客服查看。”

**与 v2.1.2 的差异**：去掉“启动警告弹窗 + `INSTALL` 输入词 + 写入前摘要再次提醒”三段，改为四幕白话向导（确认仍为两步：先点【准 · 开始制作】再在系统授权框输入管理员密码）；默认按钮从“取消”改为【止 · 取消】。【注意】macOS 端没有实时进度条：点【准】并授权后同步写入，期间界面不响应属正常，请勿拔出 U 盘或关闭程序；写完才弹第四幕。

## 命令行（保留）

```bash
ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker --version          # shuyuan-usb-maker (macOS) 2.3.1
ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker --list             # 列出外接物理整盘
ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker --check-image <img> # 校验镜像（rc=0/1）
# 提权入口（由 GUI 调用，必须带确认阶段三份快照）：
#   --elevated-write --device /dev/diskN --image <img> --log <log> --sha <sha256> --size <bytes> --device-id '<身份串>' --caller-uid "$(id -u)" --verify-pl <校验器副本> --verify-pl-sha <64位hex>
```

## 安全约束（沿用 v2.1.2，未削弱）

- 仅接受 `diskutil list external physical` 中的 `/dev/diskN` 整盘；拒绝分区、内置盘、容量 < 4 GiB 或小于镜像的盘。
- 拒绝镜像文件位于目标 U 盘自身（`df -P` 源设备经 `diskutil info` 解析 `Part of Whole`；失败时 `sed -E` 归一为 `/dev/diskN`，仍解析不出即拒绝）。
- 拒绝当前 macOS 启动根盘：幕三预检与提权写盘前都用 `df -P /` 解析根盘整盘标识并与目标比较；`df` 失败/输出为空/整盘解析失败一律拒绝。
- 确认后目标盘身份绑定（防 TOCTOU）：`device_identity` 由一次 `diskutil info` 生成身份串（`Device Node`、`Device / Media Name`、`Disk Size` 字节数、`Protocol`、`Whole`、`Internal`、可选 `Disk / Partition UUID`），要求 `Whole=Yes`、`Internal=No`；提权写入必须同时收到 `--device-id`/`--sha`/`--size` 三份快照，缺少任意一份直接拒绝；卸载前与卸载后 `dd` 前各复算一次身份并比对。D1084（CR-050）起 `dd` 不再按路径重开镜像：perl 喂给器以 `O_RDONLY|O_NOFOLLOW|O_NONBLOCK` 打开、`stat` 普通文件 + 大小 + 同一 fd 重算 SHA-256，全过才把同一 fd dup 到 stdin 并 exec `dd of=${raw} bs=1048576`（见下 D1084 条）。
- 弹窗文案只经 argv 传给 `osascript`（`display alert` / `choose from list`），不把任何用户可读文本拼进 AppleScript 源码；AppleScript 返回 `button returned` 后由 bash 按标签分支，未知/关窗一律按安全路径处理。
- 日志写 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`；提权阶段 `--log` 写同一文件。
- **提权写盘镜像 fd 钉死（D1084 / CR-050）**：旧 `elevated_write()`（旧 599 起）在 `verify_image` → 身份复核 → `diskutil unmountDisk` 之后按路径 `dd if="${IMAGE}" of="${raw}" bs=1048576 2>&9` 重开镜像——同 uid 进程在校验通过后把 `${IMAGE}` 换成符号链接（指向 root-only 文件 → root 的 dd 把该文件写进 U 盘泄露）、换成同大小另一份镜像（确认过的镜像被偷换）或 FIFO（root dd 阻塞，仅 DoS）。新版新增 `IMG_FEED_PL`（新 94 起，perl：`use Fcntl (); use strict;`，`O_RDONLY/O_NOFOLLOW/O_NONBLOCK` 用 `eval {}` 取、缺则 `_feed_fail`；`sysopen` → `stat($fh)` 判普通文件 `($st[2] & 0170000) == 0100000` → `$st[7] == $want_size` → `require Digest::SHA` → `$dig->addfile($fh)` `hexdigest eq $want_sha` → `sysseek($fh,0,0)` → `open(STDIN, "<&", $fh)` → `exec { $dd_bin } $dd_bin, ("of=" . $dev), "bs=1048576"`，失败打印 stdout 一行 + exit 2）；`elevated_write()`（新 717–735）解析 `dd_bin`（默认 `/bin/dd`）与 `perl_feed`（`/usr/bin/perl` 或 `command -v perl`，缺则 `die "缺少 perl，无法在写入前复核安装镜像（已拒绝写入）"`），`feed_out="$("${perl_feed}" -e "${IMG_FEED_PL}" -- "${IMAGE}" "${raw}" "${EXPECTED_SHA}" "${EXPECTED_SIZE}" "${dd_bin}" 2>&9)" || dd_rc=$?`（无 `LOG_FD` 时 `2>>"${dd_err}"`），`dd_rc != 0` 时 `die "${feed_out:-dd 写入失败}"`。主脚本 54,183 B / 1184 行 / `903f3f12…36a74` → **57,983 B / 1235 行 / `933170a2ba3cfcb3b8ed9fa1aaf1fdf73585fa8f086a668efc690fc1e2b39cd6`**。
- **提权阶段日志路径校验（D1059 / CR-032）**：root 子进程先跑 `log_file_setup_elevated`——`--caller-uid`（未提权父进程 uid，父进程用 `--caller-uid '$(id -u)'` 传入）必须为数字，`--log` 必须是「调用者所有的、已存在的普通文件、`! -L`、从 `/` 逐级无符号链接」，任一不满足就丢弃文件日志（`LOG_FILE=""`，只写 stderr，不 `mkdir`/`touch`/`chmod`/新建）；缺 `--caller-uid` 同样 fail-closed；`log_line()` 把 CR/LF 压成空格，且 `MODE=elevated` 在通过该检查前不写任何文件（含参数解析 `die`）。
- **提权子进程日志改 perl 接收器（D1069 / CR-042，收口 CR-036 残留）**：D1063 的 `{ exec 9>>"${f}"; } 2>/dev/null` 只是把「一次性路径校验」换成「按路径打开后钉 fd 9」——预检 `stat`/`lstat` 通过后、`open` 之前被同 uid 换成悬空符号链接，bash `>>`（`O_WRONLY|O_APPEND|O_CREAT`，跟随符号链接）会先在链接目标处新建 0 字节 root 空文件（随后才因 perl `stat` 复核 `"${uid} 1"` 不过被 `exec 9>&-` 丢弃，空文件撤不掉）；且 bash 打开的 fd 9 无 `O_CLOEXEC` 会被 root 子进程继承。现在 `log_file_setup_elevated` 预检通过后改起 perl 日志接收器子进程（`LOG_SINK_PL`，`/usr/bin/perl -e … <日志路径> <调用者 uid>`，只用核心模块 `Fcntl`）：`sysopen($h, $path, $o_wronly | $o_append | $o_nofollow)`（**不 `O_CREAT`**：悬空链接 → `ELOOP`，不新建任何文件）→ `stat($h)` 复核 `S_IFREG` 且 `st_uid == uid` → `chmod(0600, $h)` → `fcntl($h, F_SETFD, FD_CLOEXEC)` → 读 stdin 管道 `syswrite` 写全落盘，拒绝时 stderr 白话 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件: …）`／`（打开对象不是调用者所有的普通文件）`；拒绝/异常也把管道读到 EOF 再退出（防 SIGPIPE 杀脚本）。bash 只拿进程替换**管道写端** fd 9（macOS bash 3.2 无 `{var}>` 动态 fd；`LOG_FD=9`、`LOG_SINK_PID=$!`，它不是日志文件句柄，仍会被 root 子进程继承——同信任域，非 CR-042 项），`log_line()` 仍只写 `>&9`，`elevated_write` EXIT trap 先 `log_sink_close`（关管道写端 + `wait` 接收器落盘）再清 `sy-elev.*` 快照目录；缺 perl 时丢弃文件日志（fail-closed）。
- **提权命令快照启动器 + 校验器钉死（D1060 / CR-033，收口 D929-2）**：不再让 root 直接执行 `.app` 内的 `shuyuan-usb-maker` / `shuyuan-verify-image.pl`。父进程 `zj_act_write_and_finish` 确认瞬间算两文件 SHA-256，提权命令改为单行 `/bin/bash -c '<固定启动器>' sy-elev '<SELF>' '<SELF_SHA>' '<VERIFY_PL>' '<PL_SHA>' '<CALLER_UID>' --elevated-write …`；启动器（root）先 `pathok`：`SELF`/`VERIFY_PL` 须绝对路径、逐级非符号链接、逐级属主 ∈ {root, 调用者 uid}、逐级非 world-writable、目录 group-writable 仅当属主 root（如 `/Applications` 的 `root:admin`）、普通文件非 group/other-writable，否则 stderr `elevated-refused` + exit 99；再 `mktemp -d`（`/var/run/sy-elev.XXXXXX`，回落 `/tmp`）+ `pwd -P` 规范化 + `chmod 700`，把两文件 `cat` 成副本，对**副本**复核 SHA-256（不等 `rm -rf` + exit 98），最后 `exec /bin/bash <副本> --verify-pl <副本校验器> --verify-pl-sha <PL_SHA> "$@"`；子进程 `elevated_write` 顶部 `trap 'rm -rf 快照目录' EXIT`（仅 `sy-elev.*`）；新增 `--verify-pl`/`--verify-pl-sha` 解析与 `verify_pl_setup_elevated`（摘要 64 位 hex、`-f`/`! -L`/路径链无符号链接/属主 root/`shasum -a 256` 匹配，否则 `die`；直调 `--elevated-write` 不带 `--verify-pl-sha` 即拒）；`verify_image` 的 `perl_bin` 优先 `/usr/bin/perl`；父进程对含 CR/LF 的字段 fail-closed（`has_newline`）。**未防住**：与调用者同 uid 的进程在点【准】之前替换 `.app` 内文件（需发行侧签名/root helper，P2 预留）。

## 从源码重建下载包

仓库源码位于 `scripts/installer/macos/ShuyuanUsbMaker.app/`，校验器原件在 `scripts/installer/common/shuyuan-verify-image.pl`。任意平台（需 Python 3 + Pillow）运行：

```bash
python3 scripts/installer/macos/build-macos-package.py
# 输出 downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.1.zip 及 .sha256，并镜像到 release/installer/macos/
```

脚本会从品牌 Logo 生成 `.icns`、同步内置校验器与 `使用说明.txt`，并在 zip 中保留 `Contents/MacOS/shuyuan-usb-maker` 的可执行位（v2.3.1 zip 已解包复核：9 个条目、`--version` → `shuyuan-usb-maker (macOS) 2.3.1`、`bash -n` rc=0、`Info.plist` 两处 2.3.1 且无 2.2.0、`使用说明.txt` 首行 v2.3.1 且含【保存诊断】、包内脚本/plist/Perl 校验器与工作树逐字节一致、脚本 57,983 B mode 755；132,267 B / SHA-256 `23361a63…7f89`，含 D1084 `IMG_FEED_PL` 5 处）。

## 已测试范围与未实测边界

- **2026-12-26（D1084 / CR-050）**：提权写盘镜像 fd 钉死——`IMG_FEED_PL`（新 94 起）+ `elevated_write()` 改 `feed_out="$(perl -e IMG_FEED_PL -- IMAGE raw EXPECTED_SHA EXPECTED_SIZE dd_bin 2>&9)"`；`test-zhuojian-flow.sh` T13 改 dd fd9 断言为 feed_out 走 `2>&9`，新增 T14（11 条静态 + perl 正向 / 符号链接 / FIFO / 同大小异内容 / 大小不符 / SHA 格式非法 / 钉死后换路径 shim dd）→ 133 → **159 PASS / 0 FAIL**；`d1084_verify.sh` **98 PASS / 0 FAIL** ×3 逐字节一致（WSL root + mock `diskutil` + `mknod /dev/rdisk9` + LD_PRELOAD 重定向；旧版 `git show 01b249c` 复现 backing 26 B == secret / == other / timeout 124，新版 swap-link / swap-other / swap-fifo rc=1 对应文案、backing 仍 16 MiB 全 0、none rc=0 且 == fixture）；重打包 `shuyuan-usb-maker-macos-v2.3.1.zip` 131,015 → **132,267 B** / `23361a63a332ed1d0fe43b4a78c65b8d44eda7cb9554b9bf69866454bbfb7f89`（主脚本 57,983 B / 1235 行 / `933170a2ba3cfcb3b8ed9fa1aaf1fdf73585fa8f086a668efc690fc1e2b39cd6`，mode 755，`IMG_FEED_PL` 5 处）。**WSL 模拟，不是真实 macOS + 授权框 + 真 U 盘**。
- **2026-12-26（v2.3.1）**：版本口径对齐 Windows v2.3.1（功能同 v2.3.0，仅版本号、`Info.plist`、使用说明与重打包）：主脚本头注释 + `VERSION`、`Info.plist` 两处、`build-macos-package.py`（`VERSION` / 文档串 / `使用说明.txt` 首行）、`test-zhuojian-flow.sh` T9 / T10 两条版本断言；`test-zhuojian-flow.sh` 保持 **133 PASS / 0 FAIL**；重打包 `shuyuan-usb-maker-macos-v2.3.1.zip` 131,015 B / SHA-256 `b72fe6e325ed4827c46b79797cbc58d260301580af957f42893b26b15ebf9011`。
- **2026-12-25（D1069 / CR-042）**：提权子进程 `--log` 改 perl 接收器（见上“安全约束”）；`test-zhuojian-flow.sh` T13 改写为 21 条（9 静态：旧 `{ exec 9>>"${f}"; } 2>/dev/null` 已移除 0 处、`sysopen(… O_NOFOLLOW)` 不 `O_CREAT`、fstat 复核 `S_IFREG`/属主 == uid、`chmod(0600, $h)`、`fcntl(F_SETFD, FD_CLOEXEC)`、`exec 9> >("${perl_bin}" -e "${LOG_SINK_PL}" …)`、`log_line` `>&9`、`dd … 2>&9 || dd_rc=$?`、EXIT trap 先 `log_sink_close`；11 行为级［仅 root 下跑，source 后直调］：调用者属主 → `LOG_FILE|9|1`、`probe-line` 经接收器落盘且权限 600、属主 99999 → 丢弃、启动即悬空链接第一道门拒且目标未新建、打开后换符号链接 victim 未被追加且仍 644、直接喂接收器悬空链接 `rc=0` 不新建文件 + stderr 含 `Too many levels of symbolic links`）→ **133 PASS / 0 FAIL**（连跑 3 次一致）；`d1069_verify.sh`（WSL root + `setpriv` uid 1000，旧脚本 = `git show HEAD:` 副本）**88 PASS / 0 FAIL**（连跑 3 次一致）：旧版自然竞争 60 次命中 3–4 次落地 `regular empty file|0:0|644|0`（C `renameat2(RENAME_EXCHANGE)` flipper；perl 进程内 flipper 0/20）、LD_PRELOAD `lstat` 闸门 1/1 放大落地、`shasum` shim 见子进程 fd `9 -> /srv/d1069/logs/u.log`；新版闸门 `TARGET` 不存在 + stderr `无法以 O_NOFOLLOW 打开调用者的日志文件` / `Too many levels of symbolic links` + 脚本照跑 `rc=1`、自然竞争 0/45、子进程只继承 `9 -> pipe:[…]`、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC|O_APPEND|O_WRONLY`、正常路径 `wait` 返回即落盘 `600:1000` 含 `FAIL /dev/disk9 不是外接物理整盘`、`--version` / `--check-image`（root 好·坏镜像、非 root）回归；重打包（十六）`shuyuan-usb-maker-macos-v2.3.0.zip` 129,514 → **130,989 B**、sha256 `828234b6582909ea79233330ff8b63b9e76d036ec74426d4fd76eba2ce1f07c9`（包内主脚本 54,147 B / 1184 行 / `07127fa4…72cd`）。**WSL 模拟，不是真实 macOS + osascript 授权框 + 真 U 盘**；perl 5.34 代 macOS 5.30；放大窗口靠 LD_PRELOAD `lstat` 闸门。
- **2026-12-25（D1063 / CR-036）**：提权子进程 `--log` 由「一次性路径预检」改为「预检后钉 fd 9 + perl fstat 复核」（见上“安全约束”）；`test-zhuojian-flow.sh` 新增 T13 13 条（8 静态：`{ exec 9>>"${f}"; } 2>/dev/null`、perl fstat 行、`"${fd_meta}" != "${uid} 1"`、`exec 9>&-`、`LOG_FD=9`、`log_line` `>&9`、`diskutil list` `>&9`、`dd … 2>&9 || dd_rc=$?`；5 行为级［仅 root 下跑，source 后直调］：调用者属主 → `LOG_FILE|9|1` 且 `probe-line` 落入文件、属主 99999 → `|` 丢弃、校验后 `rm+ln -s victim` 再 `log_line` → victim 仍 `ORIG` 且 644）→ **126 PASS / 0 FAIL**；`d1063_verify.sh`（WSL root；直接以 root 跑 `--elevated-write --device /dev/disk9 --image <fixture> --log /srv/d1063/logs/u.log --sha d173… --size 6308352 --device-id 'node=/dev/disk9|…' --caller-uid 1000 --verify-pl /srv/d1063/pl/shuyuan-verify-image.pl --verify-pl-sha 72602565…`，旧脚本取 `git show HEAD`，uid1000 经 `setpriv` 做 `ln -sfn victim tmp && mv -Tf tmp LOGF`）**34 PASS / 0 FAIL**（连跑 3 次一致）：旧版 OLD-A 起跑 30 ms 后换符号链接 3 次分别 4/5、3/5、4/5 命中（victim 1 行 → 4 行，追加 `INFO 提权写入启动…` / `INFO 镜像校验通过: …（6308352 bytes, SHA-256 d173a88c…）` / `FAIL /dev/disk9 不是外接物理整盘…`，仍 0:0 644）；新版 NEW-A 同 30 ms 换链接 5 次 victim 0 命中且 stderr 5/5 有 `镜像校验通过`、NEW-B 起跑即符号链接 old/new 都 `忽略不安全的日志路径`、NEW-C `/proc/<pid>/fd/9` 先 `…/u.log` 后 `… (deleted)` 且 victim 1 行、NEW-D 正常路径三行日志经 fd 9 落盘 / 属主 1000 / rc=1、NEW-E 旧版正常路径对照；重打包（十三）zip 128,789 B → 129,514 B sha256 `98e16290…`，包内脚本 50,271 B / 1105 行。**WSL 模拟，不是真实 macOS 实测**；`dd` / `diskutil list` 两处 fd 化仅静态断言（WSL 走不到）。
- **2026-12-25（D1060 / CR-033）**：提权命令改为 `/bin/bash -c` 快照启动器 + 校验器摘要钉死（见上“安全约束”）；`test-zhuojian-flow.sh` T1 新增 6 条断言（走 `/bin/bash -c`、`sy-elev '<脚本>' '<sha>'`、`.app` 内脚本不再直接排首位、校验器快照参数、启动器副本复核、`--verify-pl … --verify-pl-sha "$P4" "$@"` 注入）→ **113 PASS / 0 FAIL**；`d1060_verify.sh`（WSL root + `setpriv` uid1000，`/srv/d1060` 下 1000:1000 的 `.app` 副本，`/bin/sh -c` 模拟 `do shell script`）**37 PASS / 0 FAIL**：旧版恶意校验器（`old_A_malicious_verifier_ran_as_root=1`，marker `euid=0`）与恶意主脚本（`old_B_malicious_script_ran_as_root=1`）被 root 执行复现；新版别人属主 `.app` 99、777 目录 99、确认后换校验器 98、确认后换主脚本 98、符号链接路径 99、组可写目录/文件 99、直调缺摘要/错摘要/非 root 属主/符号链接全拒；调用者自己的 `.app` 与 root 所有（pkg 形态）`.app` 正向通过（日志 `镜像校验通过`），快照目录退出即清。
- **2026-12-25（D1059 / CR-032）**：提权子进程 `--log` 收紧（见上“安全约束”）；`test-zhuojian-flow.sh` T1 新增“提权命令带调用者 uid（D1059 收紧提权日志路径）”断言 → **107 PASS / 0 FAIL**；`d1059_verify.sh`（WSL root + `setpriv` uid1000，旧/新对照）**31 PASS / 0 FAIL**：旧版 5 项泄漏（符号链接→root 0600 文件被追加、root 属主文件被追加、符号链接父目录、参数解析 `die` 写文件、`--image` 换行注入出 2 行 `root ALL=`）+ 1 项正向对照，新版全部拦下，uid1000 自己的普通文件正例仍写入。
- **2026-12-25 深夜续（v2.3.0）：同上 harness 扩到 106 PASS / 0 FAIL**（WSL bash 5，mock `osascript` 队列 + 设备函数桩；`run_flow` 注入 `SHUYUAN_ZJ_DIAG_DIR="${TEST_ZJ_DIAG_DIR:-}"`，默认诊断目录落在临时 `HOME` 下）：
  - T3/T4/T7 失败页改为 `list` 应答并改断言：默认选中【安全退出】（`as_pick_list` 式 argv 第 4 个参数）、确定按钮“确定”、选项含【重试】【换一个 U 盘】【保存诊断】【安全退出】；
  - **T10 保存诊断**：写失败 E05 → `list 保存诊断` → `alert 知道了` → 再 `list 保存诊断` → `alert 知道了` → `list 换一个 U 盘` → 取消；断言 `--list` 式失败页出现 3 次、`~/Library/Application Support/ShuyuanUsbMaker/diag/` 下生成 **2 份** `zhuojian-*.txt`（同秒第二次自动 `-2` 不覆盖）、弹窗含“诊断信息已保存”/“不会自动上传”/诊断文件名、文件权限 `600`（`file_mode` 兼容 GNU/BSD `stat`）、内容含 `版本: 2.3.0`/`诊断码: E05`/白话原因/`原始原因: ERR:读回校验不一致: src=aaaa dst=bbbb`/`所选 U 盘: /dev/disk9`/`U 盘身份: node=/dev/disk9|…`/`usb-fixture.img`/64 位 `镜像 SHA-256`/`最近日志（末尾 60 行）` 含 `FAIL 幕三：写入失败: ERR:读回校验不一致`、禁词扫描；
  - **T11 符号链接目录**：预先把 `…/ShuyuanUsbMaker/diag` 换成指向 `${T}/evil` 的符号链接 → 选【保存诊断】→ 白话“没能保存诊断文件”、`evil` 下 0 文件、`home` 下 0 个 `zhuojian-*.txt`、原链接未被替换；
  - **T12 目录不可写**：`TEST_ZJ_DIAG_DIR=/proc/sy-zj-no-such-state/diag` → 弹窗“没能保存诊断文件”“请记下诊断码：E05” → 回失败页选【安全退出】→ 退出码 0、未显示完成页；
  - T9 CLI：`--version` == `shuyuan-usb-maker (macOS) 2.3.0`。另以 `ZJ_TEST_KEEP=1` 留档人工查看：生成 `zhuojian-20261225-083151.txt`（1386 B）与 `…-2.txt`（1561 B），均 `-rw-------`，字段齐全，日志段含 `FAIL 幕三：写入失败` 与“诊断信息已保存”。
- **v2.2.0 新增 `scripts/installer/macos/test-zhuojian-flow.sh`**：mock `osascript`（记录 argv + AppleScript 正文，按队列应答 `display alert` 的按钮 / `choose from list` 选中项 / `choose file` 路径 / `do shell script` 结果）+ 设备函数桩（`list_external_disks`/`disk_info_field`/`disk_bytes`/`is_external_physical`/`check_target_not_root`/`check_image_not_on_target`/`device_identity`/`as_elevated`），T1–T9 共 **74 PASS / 0 FAIL**（在 WSL bash 5 下运行；v2.3.0 时上述 T3/T4/T7/T9 调整后为 106 PASS）：
  - T1 全流程：四幕顺序、单盘默认预选、列表无 `/dev/disk9`、镜像“约 6 MB”白话、确认默认按钮【止 · 取消】、幕四文案「若主板设置里开着“安全启动”」、提权命令带 `--elevated-write --device '/dev/disk9' --sha 'd173a88b…' --size '6308352' --device-id 'node=/dev/disk9|…'`、弹窗禁词扫描；
  - T2 确认点【止】→ 回幕二再验卷再确认 → 只提权一次 → 完成；
  - T3 写失败“读回校验不一致” → E05 → 失败页默认【安全退出】+ 四选一（v2.3.0 起）→ 选【换一个 U 盘】回幕一 → 取消；
  - T4 `device_identity` 首次失败 → E04 → 【重试】→ 确认幕只出现一次 → 完成；
  - T5 无盘 → 【刷新】两次仍无 → 【安全退出】→ 退出码 0，且不弹选盘列表；
  - T6 默认镜像 `bad-backup.img` 真校验失败 → “这个安装镜像不完整或已损坏” → 【选择其他镜像…】→ 选中 `usb-fixture.img` → “镜像检查通过” → 完成；
  - T7 盘 1,000,000 B → E03 → 【换一个 U 盘】→ 取消，未进确认页；
  - T8 两个外接盘时不预选（默认项为空）、选第 2 个 → 提权命令指向 `/dev/disk10` 且不指向 `/dev/disk9`；
  - T9 CLI：`--version` == `shuyuan-usb-maker (macOS) 2.2.0`、`--check-image` 好 fixture rc=0 / 坏备份头 rc=1（真实 Perl 校验器）、`bash -n` rc=0。
- **2026-12-21 旧 harness（仍成立，未改）**：WSL mock `diskutil/df` 函数级 11/11 PASS；提权写入设备身份快照旧/新对比 16/16 PASS；共享 Perl 校验器与 Python 版结果一致。
- **未在真实 macOS 上运行/实测**：GUI 四幕弹窗（`display alert` 的 `buttons btns default button d`、`choose from list` 的 `default items {d}`/`OK button name`/`cancel button name`、v2.3.0 失败页选项面板 `zj_fail_pick` 的 `default items {d}` 预选【安全退出】与单按钮“知道了”弹窗）、`osascript` 管理员授权、`diskutil` 枚举、`dd` 写 `/dev/rdiskN` 与读回校验、【保存诊断】在 Mac 上的 `~/Library/Application Support/...` 真实落盘与权限均未在 Mac 上点过；`bash 3.2`（macOS `/bin/bash`）下只做了语法层面兼容写法（未用关联数组/`mapfile`/`${var,,}` 等 4.x 特性），未在 3.2 实跑。**首次在 Mac 上使用前，请先在“磁盘工具”确认目标外接盘型号并备份数据；不要在装有数据的硬盘上测试。**
- 应用未签名/未公证；不包含 Apple 私有框架，全部调用系统自带命令（/bin/bash 3.2 兼容、osascript、diskutil、dd、shasum、perl、head、tail、awk、sed）。

## 常见问题

- **双击后提示“无法打开，因为无法验证开发者”**：见上方“首次打开”的方法 A/B。
- **提示“未发现可用的 U 盘”**：确认是外接物理盘，而非内置硬盘/DMG/网络卷；部分 USB-C 扩展坞需要重新插拔后点【刷新】。
- **输入管理员密码后失败**：失败页给白话 + 诊断码（E01–E10），可选【保存诊断】把现场写到 `~/Library/Application Support/ShuyuanUsbMaker/diag/zhuojian-<时间>.txt`（只写本地、不上传），完整日志在 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`。
- **点完【准 · 开始制作】窗口很久没反应**：macOS 端没有实时进度条，授权后是同步写入（约 2.75 GiB），请勿拔出 U 盘或关闭程序，写完会自动弹第四幕。
- **写完后盘变空/出现 EFI 分区**：DD 镜像写法会把整盘变成镜像的分区布局（p1 EFI System），这是正常现象。