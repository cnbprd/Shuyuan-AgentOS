# 枢元 OS 安装 U 盘制作工具（Windows · Linux · macOS · OpenHarmony）

把 `shuyuan-install-usb.img` 原样写入 U 盘整盘（**GPT + UEFI (non-CSM) + DD raw 模式**），供龙芯 3A6000（UEFI，关闭 Secure Boot 与 CSM）从 U 盘启动枢元 OS 安装器。所有平台均只枚举 USB/外接整盘、拒绝系统盘、写入前白话朱砂确认（默认焦点【止 · 取消】）、默认写后读回 SHA-256 校验（Windows `--classic` 原表单与 OpenHarmony v2.1.1 仍保留 `INSTALL` 确认词）。

四端启动警告弹窗与写入前提醒弹窗均已加入上机启动提示：**在龙芯 3A6000 主板固件中关闭 Secure Boot（安全启动）与 CSM（兼容模式），启动模式设为 UEFI only，启动菜单选择带 `UEFI:` 前缀的 U 盘**。

> **2026-12-25 重打包（十八）**：安全加固 D1081（仅 Windows `ImageValidator` + Linux 端 `verify_image`）——**镜像校验口径统一 + 五端一致性回归**：Windows `ImageValidator` 原先比共享校验器（`scripts/installer/common/shuyuan-verify-image.py` / `.pl`）少若干硬性检查，构造过的镜像可以在 Windows 显示「镜像正常」而在 Linux/macOS 被拒。补齐：① MBR 四个槽位至少一个 0xEE 保护分区表项；② 主头 `revision==0x00010000`、保留字段（offset 20..23）全零；③ 分区表项语义（新 `ValidatePartitions`：非空项唯一 GUID 非零且不重复、`first<=last`、落在 `first_usable..last_usable` 内、排序后互不重叠、至少一个有效项，文案逐字对齐 py `_validate_partitions`）；④ 备份头 `revision` / 保留字段 / 磁盘 GUID 与主头一致；⑤ 镜像路径与 `.sha256` 是符号链接/重解析点直接拒绝（新 `IsReparsePoint`，`File.GetAttributes & ReparsePoint`，只判最终组件，判定在 `File.Exists` 之前，悬空链接也报「不能是符号链接」）；⑥ `.sha256` 改读最多 4098 字节取首行，首行 >4096 字节拒（与 py `readline(MAX_SIDECAR_LINE+2)` 同口径）；⑦ 校验结束后复核镜像仍存在且长度未变（弱化版替换检测，py 是 fstat 身份 + 路径 inode 复核）。Linux「铸简台」`verify_image()` 原先 `readlink -f` 直接把符号链接镜像解析成目标继续校验（34 例基线里 `40-symlink-valid` 五端仅 linux=0 放行）→ 在 `readlink -f` 之前加 `[[ -L "${IMAGE}" ]]` 拒绝（只判最终组件，父目录里的符号链接照常规范化）。新增 `scripts/installer/tests/gen-gpt-fixtures.py`（37 个 1 MiB GPT fixture：4 accept［合法基线、sidecar 匹配、0xEE 放第 2 槽位、硬链接］/ 33 reject［含 12 个旧 Windows 放行的结构性变异、40 镜像符号链接、41 sidecar 符号链接、42 sidecar 首行 5065 字节］）与 `scripts/installer/tests/cross-validator-parity.sh`（WSL 下一次驱动五端：Windows exe 经 interop + Python + Perl + Linux 铸简台 + macOS 铸简台，逐 fixture 比退出码）。验证：旧 exe（`68f3490f…c93e`，37 例基线）**24 OK / 13 DIVERGE**（11–13、17–21、31–33、39、42 全部 win=0 放行而其余四端=1）→ 新 exe **`SUMMARY total=37 ok=37 diverge=0`**；新 exe 校验正式镜像 `shuyuan-install-usb.img` rc=0、d1080 合法 fixture rc=0；Linux `test-zhuojian-flow.sh` **129 PASS / 0 FAIL**（T8 新增 3 条符号链接用例）；`d1081_verify.sh` **77 PASS / 0 FAIL** ×3 逐字节一致。重打包：exe 109,568 → **112,128 B**，sha256 `68f3490f…c93e` → `90640399da2b6318d0310f4adf396ddf364fd15a89cae9df72f80a02c8f1d1bd`（`.sha256` 与 `release/installer/windows/` 同步；版本号仍 v2.3.0）；Linux 包 `shuyuan-usb-maker-linux-v2.3.0.tar.gz` 54,732 → **56,030 B**，sha256 `827f4f1c…15a9` → `f3e51acb6b6dfd6146c4cda1b63e1397445916c53ac7a8cbd1783fa0182a46bd`（包内主脚本 69,228 B / 1472 行 / `02305e17…4546`）；macOS zip、OpenHarmony HAP 未重建。**不是真实 U 盘写入；本机无创建 NT 符号链接权限，链接分支用 WSL 符号链接（NTFS 重解析点）验证**。

> **2026-12-25 重打包（十七）**：Windows 端升 **v2.3.0**——仅版本号与 Linux / macOS 对齐（功能同 v2.1.1：铸简台四幕默认入口、太极微动、失败页【保存诊断】；另含 CR-029 / CR-031 / CR-037 安全加固，写入引擎与校验逻辑未改）：`AssemblyVersion` / `FileVersion` `2.3.0.0`，窗口标题、启动日志、`--version` 同步为 `2.3.0`；`build-exe.ps1 -OutDir downloads\usb-maker` 重编 → exe **109,568 B**（大小不变），SHA-256 由 `930a5ff4…ed23` 变为 `68f3490f03636bd4d0aa62c885a73acc465e93a4afbd2b39662a9e014658c93e`（`.sha256` 与 `release/installer/windows/` 同步）；实测 `--version --silent` → `shuyuan-usb-maker 2.3.0`（rc=0）、真实镜像 `--check-image … --silent` rc=0、合法 GPT fixture rc=0、坏备份头 rc=1、截断 rc=1、`--zhuojian-preview` 8 张 980×660 PNG、真实窗体冒烟 `zhuojian-live-smoke.ps1` `exit=0`；Linux tar.gz、macOS zip、OpenHarmony HAP 未重建。**不是真实 U 盘写入，也未自动点 UAC**。

> **2026-12-25 重打包（十六）**：安全加固 D1069（CR-042，仅 macOS 端，收口 CR-036 残留）——「铸简台」提权子进程（root）的文件日志不再由 bash `{ exec 9>>"${f}"; } 2>/dev/null` 按路径 `open`（带 `O_CREAT` 且跟随符号链接）：预检 `stat`/`lstat` 通过后、open 之前被同 uid 换成悬空符号链接时，root 会先在攻击者指定路径新建 0 字节 root:root 0644 空文件（之后才因属主复核不过 `exec 9>&-` 丢弃，空文件撤不掉；例如 `/etc/nologin` → 拒非 root 登录）；且 bash 打开的 fd 9 无 `O_CLOEXEC`，被 root 侧所有子进程（`shasum`、perl 校验器、`diskutil`、`dd`…）继承。改为 perl 日志接收器子进程（`LOG_SINK_PL`，只用核心模块 `use strict; use Fcntl ();`）：`sysopen($h, $path, O_WRONLY|O_APPEND|O_NOFOLLOW)`（不 `O_CREAT`；悬空链接 → `ELOOP` 且不新建文件）→ `stat($h)` 复核普通文件且属主 == `--caller-uid` → `chmod(0600, $h)` → `fcntl($h, F_SETFD, FD_CLOEXEC)` → 读 stdin 管道写全落盘；拒绝/异常也把管道读到 EOF 再退出（防 `SIGPIPE` 杀脚本）。bash 只拿进程替换**管道写端** fd 9（macOS 自带 bash 3.2 无 `{var}>` 动态 fd，固定 9 不是日志文件句柄），新增 `log_sink_close`（关管道写端 + `wait` 接收器落盘）挂到 EXIT trap（`sy-elev.*` 先 `log_sink_close` 再清快照目录）；`log_line()` 只写 `>&9`、`--check-image` / `--version` / 非提权路径不变；缺 perl 时丢弃文件日志（fail-closed）。验证：`d1069_verify.sh` **88 PASS / 0 FAIL**（连跑 3 次一致：旧版自然竞争 60 次命中 3–4 次落地 `regular empty file|root:root|0644|0`、LD_PRELOAD `lstat` 闸门 1/1 落地、子进程 fd `9 -> 日志文件`；新版闸门 `TARGET` 不存在、自然竞争 0/45、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC|O_APPEND|O_WRONLY`、子进程只继承 `9 -> pipe:[…]`、正常路径 `wait` 返回即落盘 600:1000、非提权 `--check-image` 回归 rc=0），`test-zhuojian-flow.sh` **133 PASS / 0 FAIL**（T13 改写为 9 静态 + 11 行为级）。macOS 包 `shuyuan-usb-maker-macos-v2.3.0.zip` 129,514 B → **130,989 B**，sha256 `98e16290776bb3ae448ba908168ad50a25110835e090b98c5576bdd148d561be` → `828234b6582909ea79233330ff8b63b9e76d036ec74426d4fd76eba2ce1f07c9`（包内主脚本 54,147 B / 1184 行，sha256 `07127fa4…72cd`，版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；Linux tar.gz、Windows exe、OpenHarmony HAP 未重建。**不是真实 macOS + osascript 授权框 + 真 U 盘实测**（WSL 模拟，perl 5.34 代 macOS 5.30）。

> **2026-12-25 重打包（十五）**：安全加固 D1068（CR-041，仅 Linux 端，收口 CR-035 残留）——「铸简台」pkexec 子进程（`PKEXEC_UID`）root 侧文件日志不再由 bash `{ exec 9>>"${LOG_FILE}"; } 2>/dev/null` 按路径 `open`（带 `O_CREAT` 且跟随符号链接）：预检 `stat` 通过后、open 之前被同 uid 换成悬空符号链接时，root 会先在攻击者指定路径新建 0 字节 root:root 0644 空文件（之后才因属主复核不过丢弃，空文件撤不掉；例如 `/etc/nologin` → 拒非 root 登录）；且 bash 打开的 fd 9 无 `O_CLOEXEC`，被 root 侧所有子进程（`python3` 校验器、`sha256sum`、`lsblk`、`dd`…）继承。改为 python3 日志接收器子进程（`LOG_SINK_PY`）：`os.open(path, O_WRONLY|O_APPEND|O_NOFOLLOW)`（不 `O_CREAT`；悬空链接 → `ELOOP` 且不新建文件）→ `os.fstat` 复核普通文件且属主 == `PKEXEC_UID` → `os.fchmod(fd, 0o600)` → `fcntl(fd, F_SETFD, FD_CLOEXEC)` → 读管道写日志；拒绝/异常也把管道读到 EOF 再退出（防 `SIGPIPE` 杀脚本）。bash 只拿动态分配的管道写端 `LOG_FD`（`exec {LOG_FD}> >("${py_bin}" -c "${LOG_SINK_PY}" "${LOG_FILE}" "${PKEXEC_UID}")`，不再固定 9），`main` EXIT trap 先 `log_sink_close`（关管道 + `wait` 接收器落盘）再清 `sy-elev.*` 快照目录；`log()` 只写 `>&"${LOG_FD}"` 不变；非 pkexec root / 非 root 路径行为不变；缺 python3 时丢弃文件日志（fail-closed）。验证：`d1068_verify.sh` **55 PASS / 0 FAIL**（连跑 3 次一致：旧版自然竞争 5–11/20、放大窗口 1/1 落地 `regular empty file|root:root|0644|0`、子进程 fd `9 -> 日志文件`；新版放大窗口 `TARGET` 不存在、自然竞争 0/15、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC|O_APPEND|O_WRONLY`、子进程只继承 `10 -> pipe:[…]`、正常路径 `wait` 返回即落盘 600:1000、非 pkexec root / 非 root 回归 rc=0），`test-zhuojian-flow.sh` **126 PASS / 0 FAIL**（T13 改写为 7 静态 + 5 行为级）。Linux 包 `shuyuan-usb-maker-linux-v2.3.0.tar.gz` 51,443 B → **54,732 B**，sha256 `12fff85354a82edf464d139066884d26a38d255c4df892610b18dbb13b23ef5d` → `827f4f1cbbe1f1bf8e61fefdafe72c67126f90160f3653eb9f6f9711cf1c15a9`（包内主脚本 68,740 B / 1465 行，sha256 `0ebb5032…47a3`，版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；Windows exe、macOS zip、OpenHarmony HAP 未重建。**不是真实 Linux 桌面 / polkit 弹窗 / 真 U 盘实测**。

> **2026-12-25 重打包（十四）**：安全加固 D1064（CR-037，仅 Windows 端）——「铸简台」自提权不再 `ShellExecuteEx` 按自身路径重开 exe（D952：用户可写目录里的 exe 在 UAC 期间被改名替换，用户点「是」提升的是替换体）。改为：父进程以 `FileShare.Read`（不共享 Delete/Write）钉住自身 exe 并算 SHA-256 → `runas` 启动 System32 下的系统 PowerShell（`-EncodedCommand` 固定脚本）→ 脚本在 `%ProgramFiles%\ShuyuanUsbMaker\elev\run-<guid>\`（仅 SYSTEM+Administrators 完全控制、关继承）复制 exe → 复核副本 SHA-256 一致才从快照启动（不符即删目录 + 「无法以管理员身份启动：…」）；`--elevate-plan` 测试钩子只写计划不提权。验证 `d1064_verify.ps1` **39 PASS / 0 FAIL / 0 SKIP**（旧模型按路径重开执行替换体；新 exe 计划指向系统 PowerShell；解码脚本在 PS 5.1 跑：快照 ACL 恰 3 SID、tamper→拒绝、真 exe 快照运行；运行中改名/写/删被拒、退出后可改名）。exe 102,912 B → **109,568 B**，sha256 `930a5ff4bee6f1c5ba9ba6d84464d0f241a040fb071b3fbfb3f516f061c7ed23`；Linux tar.gz / macOS zip / OpenHarmony HAP 未重建。**不是真实 UAC 提权实测**。

> **2026-12-25 重打包（十三）**：安全加固 D1063（CR-036，仅 macOS 端）——「铸简台」提权子进程（root）的 `--log` 不再「一次性路径校验后按路径 `>>` / `2>>` 重开」：`log_file_setup_elevated` 预检通过后立刻 `{ exec 9>>"${f}"; } 2>/dev/null` 把文件钉成 fd 9，再用 perl（`/usr/bin/perl`）`open(my $h, "<&=", 9)` dup fd 9 + `stat($h)` 复核属主（== `--caller-uid`）与类型（`S_IFREG`），不符即 `exec 9>&-`、`LOG_FILE=""` 丢弃文件日志（stderr `忽略不安全的日志路径（打开对象不是调用者所有的普通文件）`），通过后 `LOG_FD=9`，`log_line()` 只写 `>&9`、`dd` 的 stderr 写 `2>&9`、`diskutil list` 写 `>&9`——同 uid 进程在 root 校验后把日志路径换成符号链接也无法让 root 追加日志到任意文件（收口 CR-032/D1059 遗留，CWE-367/59，P2 条件性/本地）。验证：`d1063_verify.sh` **34 PASS / 0 FAIL**（旧版 30 ms 换链接 3–4/5 把 `提权写入启动` / `镜像校验通过` / `FAIL …不是外接物理整盘` 追加进 root:root 0644 victim，1 行 → 4 行；新版 5 次 0 命中、`/proc/<pid>/fd/9` 换链接后指向 `… (deleted)`、victim 保持 1 行 644、正常路径日志照常落盘），`test-zhuojian-flow.sh` **126 PASS / 0 FAIL**（T13 新增 13 条：8 静态 + 5 行为级）。macOS 包 `shuyuan-usb-maker-macos-v2.3.0.zip` 128,789 B → **129,514 B**，sha256 `98e16290776bb3ae448ba908168ad50a25110835e090b98c5576bdd148d561be`（包内主脚本 50,271 B / 1105 行，版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；Linux tar.gz、Windows exe、OpenHarmony HAP 未重建。**不是真实 macOS 实测**。

> **2026-12-25 重打包（十二）**：安全加固 D1062（CR-035，仅 Linux 端）——「铸简台」pkexec 子进程（`PKEXEC_UID`）的 `--log` 不再「一次性路径校验后按路径 `>>` / `chmod 600`」：预检通过后立刻 `{ exec 9>>"${LOG_FILE}"; } 2>/dev/null` 把文件钉成 fd 9，再用 `stat -L -c '%u'` / `stat -L -c '%F'` 复核 `/proc/self/fd/9`（属主 == PKEXEC_UID、类型 regular file / regular empty file，不符即 `exec 9>&-` 丢弃文件日志并 warn），通过后 `chmod 600 /proc/self/fd/9`、`log()` 只写 `>&"${LOG_FD}"`——同 uid 进程在 root 校验后把日志路径换成符号链接也无法让 root 追加/改权限任意文件（收口旧账 D870 第 2 项，CWE-367/59，P2 条件性/本地）。验证：`d1062_verify.sh` **25 PASS / 0 FAIL**（旧版 30 ms 换链接 5/5 把 `镜像校验通过` 等日志行追加进 root:root 0644 victim、高频翻转下 root `chmod 600` 落到 victim；新版 5 次 0 命中、`/proc/<pid>/fd/9` 换链接后指向 `… (deleted)`、victim 保持 1 行、正常路径日志照常落盘 600/属主 1000），`test-zhuojian-flow.sh` **126 PASS / 0 FAIL**（T13 新增 12 条）。Linux 包 `shuyuan-usb-maker-linux-v2.3.0.tar.gz` 49,533 B → **51,443 B**，sha256 `12fff85354a82edf464d139066884d26a38d255c4df892610b18dbb13b23ef5d`（包内主脚本 63,649 B / 1354 行）；Windows exe、macOS zip、OpenHarmony HAP 未重建。

> **2026-12-25 重打包（十一）**：安全加固 D1061（CR-034，仅 Linux 端）——「铸简台」提权命令不再让 root 直接执行用户可写目录里的 `shuyuan-usb-maker.sh` 与 `shuyuan-verify-image.py`：父进程确认瞬间算两者 SHA-256（非 64 位 hex 或字段含 CR/LF 即拒绝提权），提权改 `pkexec /bin/bash -c '<固定启动器>' sy-elev '<SELF>' '<SELF_SHA>' '<VERIFY_PY>' '<PY_SHA>' '<uid>' --device …`；启动器（root）先 `pathok`（绝对路径、逐级非符号链接、属主 ∈ {root, 调用者}、非 world-writable、目录 group-writable 仅当属主 root、文件非 group/other-writable；调用者优先 `PKEXEC_UID`），再把两份文件快照到 `0700` 的 `/run/sy-elev.XXXXXX`（回落 `/tmp`）并复核 `sha256sum`（不符 exit 98；路径/身份不过 exit 99，stderr `elevated-refused`），最后 `exec` 快照副本并注入 `--verify-py/--verify-py-sha`；子进程 root 侧 `verify_py_setup_elevated` 复核（摘要 64 位 hex、普通文件、非符号链接、属主 root、`sha256sum` 一致，否则 `die`），退出时 `trap` 清快照目录；新增诊断码 `E10`（“工具文件可能被替换，或所在位置不安全……”）。验证：`d1061_verify.sh` **54 PASS / 0 FAIL**（旧版 root 执行恶意校验器/主脚本复现），`test-zhuojian-flow.sh` **114 PASS / 0 FAIL**（T12 新增 19 条）。Linux 包 `shuyuan-usb-maker-linux-v2.3.0.tar.gz` 46,492 B → **49,533 B**，sha256 `3cd1f69bb685e8e2d6062f10e5b98857535c2ff8f7f9e67face6849005fed581`（包内主脚本 62,089 B / 1324 行）；Windows exe、macOS zip、OpenHarmony HAP 未重建。

> **2026-12-25 重打包（十）**：安全加固 D1060（CR-033，仅 macOS 端）——「铸简台」提权命令不再让 root 直接执行 `.app` 里用户可写的脚本与 Perl 校验器：父进程确认瞬间算 `SELF`/`VERIFY_PL` 的 SHA-256，提权命令改为 `/bin/bash -c` 固定启动器（`pathok` 查绝对路径/逐级非符号链接/属主 ∈ {root, 调用者}/非 world-writable/目录 group-writable 仅当属主 root/文件非 group/other-writable → `mktemp -d` 0700 快照两文件 → 对副本复核摘要 → `exec` 副本并注入 `--verify-pl/--verify-pl-sha`）；子进程 `verify_pl_setup_elevated` 复核属主 root/非符号链接/摘要，缺摘要或摘要不符即拒；失败页新增诊断码 E10（“工具文件可能被替换，或所在位置不安全…”）。macOS zip 126,237 B → **128,789 B**，sha256 `5d6fe42a9e36dd848e14dff25ba47afb836a295f8d9066c41cc03f50cf195a23`（版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；Linux tar.gz / Windows exe / OpenHarmony HAP 源码未改未重建。`test-zhuojian-flow.sh` 113/113（T1 新增 6 条提权启动器断言）；`d1060_verify.sh` 37/37（旧版恶意校验器/恶意主脚本被 root 执行复现，新版全拦）。**不是真实 macOS 实测**。

> **2026-12-25 重打包（九）**：安全加固 D1059（CR-032，仅 macOS 端）——「铸简台」提权子进程（root）不再信任 `--log`：`log_line()` 把换行压成空格并加门（`MODE=elevated` 且未通过 `log_file_setup_elevated` 前不写任何文件，含参数解析报错）；`log_file_setup_elevated` 要求 `--log` 为「调用者（新参数 `--caller-uid`）所有的、已存在的普通文件、路径链无符号链接」，否则丢弃文件日志只写 stderr（不 mkdir/touch/chmod/新建）；父进程提权命令追加 `--caller-uid "$(id -u)"`。macOS zip 125,099 B → **126,237 B**，sha256 `4715dfe6939759f4e61416909c80e5d0dd309f649ef1fe210b70f98e1fc78592`（版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；Linux tar.gz / Windows exe / OpenHarmony HAP 源码未改未重建。`test-zhuojian-flow.sh` 107/107；`d1059_verify.sh` 31/31（旧版 5 项泄漏基线全部被拦下）。**不是真实 macOS 实测**。

> **2026-12-25 重打包（八）**：安全加固 D1058（CR-031，仅 Windows 端）——管理员态日志不再跟随硬链接/junction：`MainForm.Log()` 由 `File.AppendAllText(exe 同目录\shuyuan-usb-maker.log)` 改为 `LogFile.AppendLineSafe`（路径链查重解析点 + `CreateFileW(FILE_FLAG_OPEN_REPARSE_POINT)` 句柄上复核重解析点/目录/`NumberOfLinks==1` + 同句柄追加），被做手脚时放弃本次日志、不影响主流程。exe 101,376 B → **102,912 B**，sha256 `7c93d1d8c63b5b10f3e676e34a8d402ddd6084f1d591c53279e44626821e6018`；Linux tar.gz / macOS zip / OpenHarmony HAP 源码未改未重建。

> **2026-12-25 重打包（七）**：安全加固 D1057（CR-030，仅 Linux 端）——「铸简台」两处可预测 `/tmp` 回退路径改掉、`pkexec` 提权子进程加 `--log` 属主校验：状态目录建不出来时日志回退改 `mktemp "${TMPDIR:-/tmp}/shuyuan-usb-zj.XXXXXX.log"`（`O_EXCL`、0600；失败只写 `/dev/null`），`ZJ_ERR_FILE` 的 `mktemp` 失败回退改 `/dev/null`；`PKEXEC_UID` 存在时 `--log` 必须是调用者所有的普通非链接文件，否则丢弃文件日志。Linux tar.gz 新包 **46,492 B** sha256 `049737153ed83be39dd567af47d7f214eee8afee2ebf958b04884ead62bbb5d3`（版本号仍 v2.3.0，**以下载目录新文件与 `.sha256` 为准**）；macOS zip / Windows exe / OpenHarmony HAP 源码未改，沿用重打包（六）/ v2.1.1 文件。`test-zhuojian-flow.sh` 无头流程测试 Linux 95/95；`d1057_verify_fixed.sh` 12/12。**不是真实 Linux 桌面 / polkit 弹窗真机实测**。

> **2026-12-25 重打包（六）**：安全加固 D1056（CR-029）——三端「铸简台」【保存诊断】写入不再跟随符号链接/junction：Linux、macOS `zj_write_diag` 改 `set -C`（`O_CREAT|O_EXCL`）直接打开候选文件（同名链接/已存在 `EEXIST` → 换 `-2…-200`，不再先 `-e/-L` 检查再 `>` 打开），Windows `SaveDiag` 逐级拒绝重解析点（`HasReparsePointInChain`）并改 `FileMode.CreateNew`；版本号不变（Linux/macOS v2.3.0、Windows v2.1.1），**以下载目录新文件与 `.sha256` 为准**（linux tar.gz `c7257a84…`、macOS zip `aff77567…`、exe `0678ce83…`）。`test-zhuojian-flow.sh` 无头流程测试 Linux 95/95、macOS 106/106；修复后竞态/链接复验 8/8、Windows C# harness 6/6。**不是真实 Linux 桌面 / macOS / UAC 提权态真机实测**。OpenHarmony HAP 仍为 v2.1.1（未重建）。

> **2026-12-25 深夜重打包（五）**：macOS 包升 **v2.3.0**——「铸简台」失败页由三选一扩为四选一，新增 **【保存诊断】**：因 `display alert` 最多三个按钮，失败页改为 `choose from list` 选项面板（【重试】【换一个 U 盘】【保存诊断】【安全退出】，**默认预选【安全退出】**，取消按钮亦为“安全退出”）；选【保存诊断】把版本 / 诊断码 / 白话原因 / 原始失败原因 / 所选 U 盘身份 / 镜像路径·大小·SHA-256 / 日志最近 60 行写到 `~/Library/Application Support/ShuyuanUsbMaker/diag/zhuojian-<时间>.txt`（权限 `600`，`umask 077` 创建，同名自动加 `-2`…`-200` 不覆盖，写完复验非空普通文件，失败不留半成品，**只写本地不上传**，弹窗只显示路径并声明“不会自动上传”），随后回到失败页；目录不可写或是符号链接时 fail-closed（不跟随链接），弹窗“没能保存诊断文件（目录不可写）…请记下诊断码：Exx”。`test-zhuojian-flow.sh` 扩到 **106 PASS / 0 FAIL**（T3/T4/T7 改为 `list` 应答失败页并改断言；新增 T10 保存诊断×2 同秒加后缀、T11 符号链接目录拒写、T12 目录不可写），**仍是无头 mock osascript，不是真实 macOS 实测**。旧 v2.2.0 macOS 包已从下载目录移除（`release/installer/macos/` 留档）。Windows 仍 v2.1.1（已有【保存诊断】）、Linux v2.3.0（已有【保存诊断】）。**OpenHarmony HAP 仍为 v2.1.1**（本机无 DevEco/hvigor 工具链，未重建）。GitHub Release 尚未发布新版本，以下载目录与 `.sha256` 为准。

> **2026-12-25 深夜重打包（四）**：Linux 包升 **v2.3.0**——「铸简台」失败页由三选一扩为四选一，新增 **【保存诊断】**：把版本 / 诊断码 / 白话原因 / 原始失败原因 / 所选 U 盘身份 / 镜像路径·大小·SHA-256 / 日志最近 60 行写成 `$XDG_STATE_HOME/shuyuan-usb-maker/diag/zhuojian-<时间>.txt`（默认 `~/.local/state/...`，权限 `600`，只写本地不上传，同名不覆盖），保存后弹窗只显示路径；目录不可写或是符号链接时 fail-closed、白话提示“没能保存诊断文件”并回显诊断码。`test-zhuojian-flow.sh` 扩到 **95 PASS / 0 FAIL**（新增 T9 保存诊断、T10 目录不可写、T11 符号链接目录拒写），**仍是无头 mock zenity，不是真实 Linux 桌面实测**。旧 v2.2.0 Linux 包已从下载目录移除（`release/installer/linux/` 留档）。**OpenHarmony HAP 仍为 v2.1.1**（本机无 DevEco/hvigor 工具链，未重建）。GitHub Release 尚未发布新版本，以下载目录与 `.sha256` 为准。

> **2026-12-25 深夜重打包（三）**：macOS 包升 **v2.2.0**——`ShuyuanUsbMaker.app` 的图形流程改造成「铸简台」四幕小白向导（选玉→验卷→铭刻→封验）：`choose from list` 只列外接物理整盘且不显示 `/dev/diskN`（单盘预选、多盘必须点选）、镜像校验白话提示可改选、朱砂确认默认按钮【止 · 取消】、失败白话 + 诊断码 E01–E09 +【重试】【换一个 U 盘】【安全退出】；新增 `test-zhuojian-flow.sh`（mock osascript 队列 + 设备函数桩）**74 PASS / 0 FAIL**，**该测试是无头 mock，不是真实 macOS 实测**。旧 v2.1.2 macOS 包已从下载目录移除（`release/installer/macos/` 留档）。**OpenHarmony HAP 仍为 v2.1.1**（本机无 DevEco/hvigor 工具链，未重建）。GitHub Release 尚未发布新版本，以下载目录与 `.sha256` 为准。

> **2026-12-25 深夜重打包（二）**：Linux 包升 **v2.2.0**——`--gui`（zenity）改造成「铸简台」四幕小白向导（选玉→验卷→铭刻→封验）：白话主流程、`/dev/sdX` 等工程术语不进弹窗、选盘只列 USB 整盘（系统盘/非 U 盘不出现）、朱砂确认默认焦点【止 · 取消】、失败白话 + 诊断码 E01–E09 +【重试】【换一个 U 盘】【安全退出】；新增 `test-zhuojian-flow.sh`（mock zenity 队列 + 设备函数桩）62 PASS / 0 FAIL。**该测试是无头 mock，不是真实 Linux 桌面 zenity 实测**。旧 v2.1.2 Linux 包已从下载目录移除（`release/installer/linux/` 留档）。同日早些时候：Windows exe 升 **v2.1.1**——「铸简台」四幕小白向导设为**默认入口**（`--classic` 回原表单），新增制作中太极微动、失败页【保存诊断】（写本地 `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\`，不上传）、`--no-elevate` 界面冒烟开关；并以真实窗体在真机枚举到 aigo U312（约 62.9 GB，自动选中）与系统盘锁定，点击【下一步】进入镜像校验幕、Esc 安全退出（未写盘）。v2.1.0 引入的铸简台与 v2.0.6 加固全部保留。**OpenHarmony HAP 仍为 v2.1.1**（本机无 DevEco/hvigor 工具链，未重建）。

## 下载

| 平台 | 文件 | 版本 / 大小 | 说明 |
| :--- | :--- | :--- | :--- |
| Windows x64 | [`shuyuan-usb-maker.exe`](shuyuan-usb-maker.exe) | v2.3.0 · 112,128 B | WinForms 主程序；默认进入“铸简台”四幕小白向导（`--classic` 用原表单），嵌入枢元主标图标 |
| Windows | [`run-unblocked.cmd`](run-unblocked.cmd) | — | 解除下载锁定（SmartScreen）后启动 |
| Linux | [`shuyuan-usb-maker-linux-v2.3.0.tar.gz`](shuyuan-usb-maker-linux-v2.3.0.tar.gz) | v2.3.0 · 56,030 B | Bash + zenity「铸简台」四幕小白向导（`--gui`）+ `pkexec` 提权 + 失败页【保存诊断】；含 `.desktop` 与安装脚本 |
| macOS 11+ | [`shuyuan-usb-maker-macos-v2.3.0.zip`](shuyuan-usb-maker-macos-v2.3.0.zip) | v2.3.0 · 130,989 B | `ShuyuanUsbMaker.app`（Bash + osascript「铸简台」四幕小白向导 + 失败页【保存诊断】+ Perl 校验器），未签名未公证 |
| OpenHarmony | [`shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`](shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap) | v2.1.1 · 252,279 B | 未签名调试 HAP（DevEco 26.0.1 编译），OTG + USB Mass Storage (BOT) 写入 |

每个下载包旁均有同名 `.sha256` 校验文件：

| 文件 | SHA-256 |
| :--- | :--- |
| `shuyuan-usb-maker.exe`（v2.3.0） | `90640399da2b6318d0310f4adf396ddf364fd15a89cae9df72f80a02c8f1d1bd` |
| `shuyuan-usb-maker-linux-v2.3.0.tar.gz` | `f3e51acb6b6dfd6146c4cda1b63e1397445916c53ac7a8cbd1783fa0182a46bd` |
| `shuyuan-usb-maker-macos-v2.3.0.zip` | `828234b6582909ea79233330ff8b63b9e76d036ec74426d4fd76eba2ce1f07c9` |
| `shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap` | `ff27e80098cdf3b0fec740d4d836adf352b403052d23a7b5bbfaba36125eaa22` |

校验下载是否完整：

```powershell
# Windows PowerShell
Get-FileHash .\shuyuan-usb-maker.exe -Algorithm SHA256
```

```bash
# Linux / macOS
sha256sum -c shuyuan-usb-maker-linux-v2.3.0.tar.gz.sha256
shasum -a 256 -c shuyuan-usb-maker-macos-v2.3.0.zip.sha256
```

- 已发布 GitHub Release（旧版）：`usb-maker-v2.0.5`（Windows）、`usb-maker-v2.1.1`（Linux / macOS / OpenHarmony）；更早归档：`usb-maker-v2.0.4`、`usb-maker-v2.1.0`。v2.3.0（Windows、Linux、macOS）尚未创建 Release（OpenHarmony 停在 v2.1.1）。

## 各平台用法

### Windows（v2.3.0）

两种界面，同一套校验与写入引擎：

- **铸简台四幕向导（默认，小白推荐）**：双击 `shuyuan-usb-maker.exe` 即进入（`--zhuojian` 兼容保留，`--classic` 回原表单；自动查找 `shuyuan-install-usb.img`，也可 `--image <路径>` 指定）。白话主流程：**选择 U 盘 → 选择安装镜像 → 开始制作 → 制作完成**（小字副标 选玉 / 验卷 / 铭刻 / 封验）。系统盘与非 U 盘以灰置卡片锁定不可选；镜像四重校验（SHA-256、MBR/GPT、主/备头 CRC32、p1 EF00）不过则【下一步】置灰；朱砂警示页默认焦点【止 · 取消】（回车/Esc 都是取消），必须鼠标点【准 · 开始制作】；写入中显示太极微动与进度条，写后自动读回 SHA-256，成功才显示“制作完成”；失败给白话原因 + 诊断码 +【重试】【换个 U 盘】【保存诊断】【安全退出】，【保存诊断】写到本地 `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\`（不上传）。预览图见 `release/installer/zhuojian-preview/`，真实窗口冒烟截图见 `release/installer/zhuojian-live/`；真实物理 U 盘写入与管理员的写入路径尚未在铸简台界面重点击实测（沿用同一 `UsbWriter.Write`）。
- **原表单（Rufus 风格）**：`shuyuan-usb-maker.exe --classic`，按下面步骤操作：

1. 把 `shuyuan-usb-maker.exe` 放到 `shuyuan-install-usb.img` 所在目录，双击运行；首次立即弹出 UAC 管理员授权。
2. 启动警告弹窗选择“我已了解，继续使用”；若遇 SmartScreen，点“更多信息 → 仍要运行”或先运行 `run-unblocked.cmd`。
3. 工具自动校验镜像（`.sha256`、SHA-256、GPT 主/备头与 CRC32、p1 `EF00`）。
4. 插入容量 ≥ 4 GiB 且不小于镜像的 U 盘，点“刷新设备”，在设备下拉确认 USB 整盘。
5. 输入大写 `INSTALL`，点“开始”；在写入前提醒弹窗核对目标磁盘后选择 `继续写入（清空该 U 盘）`（默认焦点在“取消”）。
6. 等待写入与读回 SHA-256 校验完成，提示“制作完成 ✓ 可安全弹出 U 盘”后安全弹出。
7. 3A6000 开机进启动菜单，选带 `UEFI:` 前缀的 U 盘。

v2.3.0 更新：仅版本号与 Linux/macOS 对齐（功能同 v2.1.1，另含 CR-029/CR-031/CR-037 加固）；`--version` 输出 `shuyuan-usb-maker 2.3.0`；D1081 起 `ImageValidator` 与共享校验器同口径（重打包（十八））；exe 112,128 B / SHA-256 `90640399…d1bd`。

v2.1.1 更新：铸简台设为默认入口（`--classic` 回原表单）；制作中“铭刻”幕加太极微动（120 ms 定时器仅该幕推进）；失败页新增【保存诊断】（本地 `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\zhuojian-<时间>.txt`）；新增 `--no-elevate` 仅用于界面冒烟（真正写入仍被 `StartWrite()` 管理员检查拦下，E01）；exe 100,864 B / SHA-256 `8bdcee9a…`；`zhuojian-live-smoke.ps1` 真实窗体抓图验证（真机 aigo U312 自动选中、系统盘锁定、点【下一步】进镜像幕、Esc 关窗 exit=0）。v2.1.0：新增 `--zhuojian`「铸简台」四幕向导（`YingshiForm` 自绘 980×660；`DiskEnumerator.GetLockedDisks` 灰置展示系统盘/非 U 盘；`--zhuojian-preview` 离屏预览）；写入强制读回校验、默认焦点【止】、失败白话化 + 诊断码；默认启动仍是原表单。v2.0.6：重打包 2026-12-21 源码加固——`ImageValidator` 补齐 GPT 备份头（`alternateLBA == 1`、备份可用区/分区项数量/大小/`entriesCrc` 与主头一致）与备份分区表项数组（CRC32 + 字节等于主分区表项）校验；`DiskEnumerator.GetSystemDiskIndex` 查询失败不再返回 `-1`，USB 枚举失败界面明示并禁用写入；`UsbWriter` 卷打开/锁定/卸载失败直接抛错，按源长度封顶写入并边写边校验源 SHA-256。v2.0.5：弹窗加入关闭 Secure Boot 与 CSM 提示。v2.0.4：启动警告与写入前提醒均为显式选项弹窗，写入前提醒列出目标磁盘/镜像/模式/读回校验与刷新分区表选项。v2.0.3：启动图形界面即请求 UAC，点击“开始”不再重启。v2.0.2：嵌入枢元主标图标。v2.0.1：修复无盘符 U 盘写入被拒。

### Linux（v2.3.0）

```bash
sha256sum -c shuyuan-usb-maker-linux-v2.3.0.tar.gz.sha256
tar -xzf shuyuan-usb-maker-linux-v2.3.0.tar.gz
cd shuyuan-usb-maker-linux-v2.3.0
./install.sh                 # 安装到 ~/.local，不需要 root
shuyuan-usb-maker --gui      # 铸简台四幕向导（需要 zenity）；无 zenity 自动回退终端
```

- **铸简台四幕（`--gui`）**：**选择 U 盘**（选玉；只列 USB 整盘，型号/容量/序列号，系统盘与其他非 U 盘不显示；单盘默认选中、多盘必须点选；无盘可【刷新】）→ **选择安装镜像**（验卷；自动找到 `shuyuan-install-usb.img` 先校验，通过显示“镜像检查通过”，坏了白话提示并可改选）→ **开始制作**（铭刻；朱砂警示“将清空这只 U 盘的全部数据”，**默认焦点【止 · 取消】**，必须亲自点【准 · 开始制作】；随后 `pkexec` 弹系统授权框，进入不可取消的脉冲进度条“请勿拔出 U 盘，也不要关闭本窗口……”）→ **制作完成**（封验；写后读回 SHA-256 通过才显示“启动盘已就绪，请拔出 U 盘”，可【完成】或【再做一个】）。
- **失败兜底**：设备预检（系统盘/已挂载/被占用/非 U 盘/容量）或写盘/读回失败 → 白话原因 + 诊断码 E01–E10（含 `E10`：工具文件可能被替换/位置不安全，拒绝提权写入），四选一【重试】【换一个 U 盘】【保存诊断】【安全退出】。弹窗不出现 `/dev/sdX`、DD、ISO、GPT、EF00、GRUB、Secure Boot、CSM、UEFI、INSTALL 等工程术语。
- **【保存诊断】（v2.3.0）**：把版本 / 诊断码 / 白话原因 / 原始失败原因（工程细节）/ 所选 U 盘型号·容量·身份串 / 镜像路径·大小·SHA-256 / 日志最近 60 行写到本机 `$XDG_STATE_HOME/shuyuan-usb-maker/diag/zhuojian-<时间>.txt`（默认 `~/.local/state/...`，权限 `600`，同名自动加后缀，只写本地、不自动上传），弹窗只显示保存路径；目录不可写或是符号链接时 fail-closed（不跟随链接、不留半成品）并白话提示“没能保存诊断文件”+ 诊断码，随后回到失败页可继续选。
- 命令行（保留）：`--list`、`--check-image --image <img>`、`--device /dev/sdX --image <img> --dry-run`、`--verify/--no-verify`、`--yes`、`--allow-non-usb`、`--log`、`--version`；内部参数 `--verify-py <path>`、`--verify-py-sha <64位hex>`（提权启动器注入的快照校验器与摘要，root 侧复核后才运行，直调缺摘要/错摘要/非 root 属主/符号链接一律拒绝）。
- 安全校验（图形与命令行同一套函数）：整盘、拒绝 loop/ram/zram/sr/dm/md/nbd、默认仅 USB、拒绝已挂载/swap/LVM/LUKS/RAID/ZFS/BCache、排除 `/ /boot /boot/efi /home /usr /var` 根盘、容量 ≥ 4 GiB、镜像不在目标盘上；`--expect-device-id/--expect-sha/--expect-size` 把确认时的快照交给提权子进程复核；写入后 `partprobe`/`sgdisk` 检查 p1 `EF00`。
- 测试：`test-zhuojian-flow.sh`（mock zenity 队列 + 设备函数桩，T1–T13）**129 PASS / 0 FAIL**（D1081 在 T8 新增 3 条：镜像本身是符号链接 rc=1、提示 `镜像文件不能是符号链接`、父目录是符号链接不影响 rc=0；D1068 改写 T13 为 O_NOFOLLOW 接收器 12 条：7 静态［O_NOFOLLOW 不 O_CREAT 打开、fstat 复核属主/普通文件、fchmod 0600、FD_CLOEXEC、旧 `exec 9>>` 已移除 0 处、`log()` 写 `>&"${LOG_FD}"`、EXIT trap 含 `log_sink_close`］+ 5 行为级［root 下：属主不是 PKEXEC_UID 丢弃、调用者普通文件被接受并拿动态管道 fd（≥10）/ 接收器 chmod 600、日志经接收器落盘可见、校验后换符号链接 victim 不被追加且权限不变］；v2.3.0 新增 T9 保存诊断、T10 目录不可写、T11 符号链接目录拒写；D1061 新增 T12 提权链 19 条：`/bin/bash -c` 固定启动器、摘要参数、`pathok`、`h1/h2` 复核、`E10`、`sy-elev.*) trap` 等 + 启动器 `bash -n`）；**未在真实 Linux 桌面 + 真 U 盘实测 GUI/写入，zenity 弹窗外观与按钮行为待真机验证**。
- 详见 [`scripts/installer/linux/README.md`](../../scripts/installer/linux/README.md)。

### macOS 11+（v2.3.0）

1. 解压 `shuyuan-usb-maker-macos-v2.3.0.zip`，将 `ShuyuanUsbMaker.app` 拖入“应用程序”（或直接双击）。
2. 首次打开未签名应用：右键 → 打开 → 确认打开；或执行 `xattr -dr com.apple.quarantine ShuyuanUsbMaker.app`。
3. **铸简台四幕（双击即进入）**：**选择 U 盘**（选玉；`choose from list` 只列 `diskutil list external physical` 的外接物理整盘，列表只显示“型号 — 容量”，`/dev/diskN` 不进弹窗；只有一个可用盘时默认已选中，多个盘必须自己点选；无盘提示“未发现可用的 U 盘”可点【刷新】）→ **选择安装镜像**（验卷；自动找到 `shuyuan-install-usb.img` 先校验，通过显示“镜像检查通过”，坏了白话提示并可【选择其他镜像…】；校验走内置 Perl 校验器：SHA-256、GPT 主/备头 CRC32、分区表项 CRC32、p1 EF00）→ **开始制作**（铭刻；朱砂警示“将清空这只 U 盘的全部数据，而且无法恢复”，**默认按钮【止 · 取消】**，必须亲自点【准 · 开始制作】；随后 `osascript ... with administrator privileges` 弹系统授权框；**注意：macOS 无实时进度条，授权后同步写入，期间请勿拔出 U 盘或关闭程序**）→ **制作完成**（封验；提权子进程 `diskutil unmountDisk force` + `dd if=镜像 of=/dev/rdiskN bs=1048576` + `sync` + `head -c <镜像字节> /dev/rdiskN | shasum -a 256` 读回比对 + `diskutil list` 检查 `1: EFI EFI` 全通过才显示“启动盘已就绪，请拔出 U 盘”，可【完成】或【再做一个】，随后 `diskutil eject`）。
4. **失败兜底**：预检（非外接整盘/系统根盘/容量 < 4 GiB/镜像大于盘/镜像在目标盘上/身份变化）或写入、读回、管理员授权失败 → 白话原因 + 诊断码 E01–E10，失败页选项面板（`choose from list`，因 `display alert` 最多三个按钮）四选一【重试】【换一个 U 盘】【保存诊断】【安全退出】（**默认预选【安全退出】**，回车即安全退出）。弹窗不出现 `/dev/diskN`、DD、ISO、GPT、EF00、GRUB、INSTALL、CSM、UEFI、Secure Boot 等工程术语。
5. **【保存诊断】（v2.3.0）**：写到 `~/Library/Application Support/ShuyuanUsbMaker/diag/zhuojian-<时间>.txt`（`umask 077` + `chmod 600`，同名自动加 `-2`…`-200`，含版本/诊断码/白话原因/原始原因/所选 U 盘身份/镜像路径·大小·SHA-256/日志末 60 行；只写本地、不自动上传，弹窗只显示路径并声明“不会自动上传”），保存后回到失败页；目录不可写或是符号链接时 fail-closed，弹窗“没能保存诊断文件（目录不可写）…请记下诊断码：Exx”。
6. 命令行（保留）：`--version`、`--list`、`--check-image <image>`；提权入口 `--elevated-write --device --image --log --sha --size --device-id --caller-uid --verify-pl --verify-pl-sha`（必须带确认阶段三份快照 + 校验器摘要；由父进程经 `/bin/bash -c` 快照启动器调用）。
7. 测试：`test-zhuojian-flow.sh`（mock osascript 队列 + 设备函数桩，T1–T13）**133 PASS / 0 FAIL**（D1069 改写 T13 为 O_NOFOLLOW 接收器 21 条：9 静态 + 11 行为级［root 下：属主是调用者→`LOG_FILE|9|1`、`probe-line` 经接收器落盘且权限 600、属主 99999→丢弃、启动即悬空链接第一道门拒且目标未新建、打开后换符号链接 victim 不被追加且仍 644、直接喂接收器悬空链接 `rc=0` 不新建文件且 stderr 含 ELOOP 文案］；D1060 起 T1 新增 6 条“提权走 /bin/bash -c 快照启动器”断言；v2.3.0 新增 T10 保存诊断、T11 符号链接目录拒写、T12 目录不可写；T3/T4/T7 失败页改 `list` 应答）；**未在真实 macOS + 真 U 盘上实测 GUI/写入，失败页选项面板 `choose from list`、单按钮“知道了”弹窗、`display alert` 外观、【保存诊断】在 Mac 上落盘与 `do shell script ... with administrator privileges` 授权流程待真机验证**。
8. 详见 [`scripts/installer/macos/README.md`](../../scripts/installer/macos/README.md)。

### OpenHarmony（v2.1.1，未签名 HAP）

1. 通过 OTG 连接 U 盘（容量 ≥ 4 GiB，建议带外接供电的底座/易驱线），把 `shuyuan-install-usb.img` 放到手机可读位置（如下载目录）。
2. 安装 HAP：开发者模式模拟器可 `hdc install -r shuyuan-usb-maker-openharmony-v2.1.1-unsigned.hap`；真机需先用 DevEco 自动签名或自有证书签名。
3. 启动应用 → 启动警告弹窗（含关闭 Secure Boot 与 CSM 提示）选“我已了解，继续使用” → “选择安装镜像”并等待校验通过（可选填期望 SHA-256 比对）→ 点“刷新 USB 设备”选中目标盘 → 点“开始制作安装 U 盘” → 写入前提醒（摘要含上机启动提示）选“继续写入（清空该 U 盘）” → 输入大写 `INSTALL` → 写入 + 读回校验。
4. 只支持 USB Mass Storage (BOT) 整盘；**UASP-only 设备不支持**。已在 Mate 90 Pro 模拟器验证安装、启动、启动警告弹窗、主界面与未选镜像拦截；**真机 OTG + 真实 U 盘写入尚未验证**。
5. 详见 [`scripts/installer/openharmony/README.md`](../../scripts/installer/openharmony/README.md)。

## 通用注意

- **写入会清空整个 U 盘**（含所有分区与数据），操作前先备份。
- 本工具**不包含** `shuyuan-install-usb.img` 安装镜像；镜像需另行获取，并以镜像旁路 `.sha256` 为准（写盘前工具会强制比对）。镜像 p1 的 FAT32 根目录已内置 `.VolumeIcon.ico` + `autorun.inf`（卷标 `SHUYUAN_OS`），用新版镜像写盘后 Windows 资源管理器会显示枢元主标；旧盘需重新写入才生效。
- 写入必须保持 **GPT 分区表**、目标机 UEFI 选带 `UEFI:` 前缀的 U 盘；关闭 Secure Boot 与 CSM。镜像未签名，开启 Secure Boot 会拒绝启动。
- Windows exe 与 macOS app 均未做代码签名；Linux 为脚本包；OpenHarmony 为未签名 HAP。
- 实现边界：Linux 未在真实桌面 + 真 U 盘实测 GUI/写入（铸简台仅无头 mock zenity 流程测试）；macOS 未在真实 macOS 实测（铸简台仅无头 mock osascript 流程测试）；OpenHarmony 未在真机 + 真 U 盘实测（模拟器无真实 USB 大容量设备）。

## 更多

- Windows 详细说明、v2.0 借鉴 Rufus 的改动清单、命令行模式（`--check-image` / `--version` / `--silent`）：[`scripts/installer/windows/README.md`](../../scripts/installer/windows/README.md)
- 跨平台共享镜像校验器：[`scripts/installer/common/shuyuan-verify-image.py`](../../scripts/installer/common/shuyuan-verify-image.py)（Python 3 纯标准库）、[`scripts/installer/common/shuyuan-verify-image.pl`](../../scripts/installer/common/shuyuan-verify-image.pl)（macOS 自带 Perl）
- 五端校验一致性回归（D1081）：[`scripts/installer/tests/gen-gpt-fixtures.py`](../../scripts/installer/tests/gen-gpt-fixtures.py)（37 个 1 MiB GPT 单点故障夹具）+ [`scripts/installer/tests/cross-validator-parity.sh`](../../scripts/installer/tests/cross-validator-parity.sh)（Windows exe / Python / Perl / Linux 铸简台 / macOS 铸简台 逐 fixture 比对退出码）
- 源码目录：`scripts/installer/windows/`、`scripts/installer/linux/`、`scripts/installer/macos/`、`scripts/installer/openharmony/`