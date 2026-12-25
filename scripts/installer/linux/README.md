# 枢元 OS 安装 U 盘制作工具 — Linux 版（v2.3.1）

把 `shuyuan-install-usb.img` 以 **GPT + UEFI (non-CSM) + DD raw** 模式写入整块 USB U 盘，供龙芯 3A6000 主板 UEFI 启动枢元安装器。`--gui` 是 **「铸简台」四幕小白向导**（v2.2.0 起，口径与 Windows 版 `shuyuan-usb-maker.exe` v2.1.1 一致：白话主流程、不误写系统盘、朱砂确认默认取消、失败白话 + 诊断码；v2.3.0 起失败页支持【保存诊断】到本机；v2.3.1 版本口径对齐 Windows v2.3.1，功能同 v2.3.0）；命令行保留给工程/脚本使用。实现为 Bash + 系统自带工具（zenity 可选），不依赖 .NET。

## 下载与安装

从仓库 `downloads/usb-maker/` 获取 `shuyuan-usb-maker-linux-v2.3.1.tar.gz` 和 `.sha256`：

```bash
sha256sum -c shuyuan-usb-maker-linux-v2.3.1.tar.gz.sha256
tar -xzf shuyuan-usb-maker-linux-v2.3.1.tar.gz
cd shuyuan-usb-maker-linux-v2.3.1
./install.sh                 # 安装到 ~/.local（不需要 root）
```

安装后在应用菜单搜索“枢元”，或运行 `shuyuan-usb-maker --gui`（图形界面需要 `zenity`，Ubuntu/Kylin/Deepin 可 `sudo apt install zenity`）；没有 zenity 时自动回退到终端交互。

也可以不安装，直接解压运行：

```bash
./shuyuan-usb-maker/shuyuan-usb-maker.sh --gui
```

## 图形界面：铸简台（`--gui`）

四幕古典副标只作氛围（选玉 / 验卷 / 铭刻 / 封验），界面主文案全部是白话；`/dev/sdX`、DD、ISO、GPT、EF00、GRUB、Secure Boot、CSM、UEFI、INSTALL 等工程术语不出现在弹窗里（只进日志与诊断码 E01–E10）。

| 幕 | 白话主标题 | 你会看到 | 需要做什么 |
| :--- | :--- | :--- | :--- |
| 1 | **选择 U 盘**（选玉） | 只列出可用的 U 盘（型号 / 容量 / 序列号）；系统盘和其他非 U 盘设备已自动排除，不显示、不可选。只有一只时默认选中，多只时必须自己点选。没有 U 盘时提示“未发现可用的 U 盘”，可点【刷新】或【安全退出】 | 点选 U 盘 → 点【下一步 · 选好了】 |
| 2 | **选择安装镜像**（验卷） | 自动找到 `shuyuan-install-usb.img` 先校验（SHA-256、GPT 主/备头 CRC32、p1 EF00），通过显示“镜像检查通过，可以用于制作启动盘”；不完整或损坏会白话提示“这个安装镜像不完整或已损坏”，可改选其他文件 | 点【用这个镜像】或【选择其他镜像…】 |
| 3 | **开始制作**（铭刻） | 朱砂警示：“将清空这只 U 盘的全部数据，而且无法恢复”，列出 U 盘型号/容量与镜像名/大小。**默认焦点在【止 · 取消】**（回车/Esc 都是取消，不会写入）；必须亲手点【准 · 开始制作】。确认后先做设备预检（系统盘/已挂载/被占用/容量），再由 `pkexec` 弹系统授权框，进入脉冲进度条“请勿拔出 U 盘，也不要关闭本窗口……” | 点【准 · 开始制作】，在系统授权框里点“是/输入密码” |
| 4 | **制作完成**（封验） | 写入后自动读回校验（SHA-256）通过才显示“启动盘已就绪，请拔出 U 盘”；提示“把 U 盘插到 3A6000 上，开机时选择从 U 盘启动”，并白话提醒若主板开着“安全启动”请先关掉。可点【完成】或【再做一个】 | 点【完成】/【再做一个】 |

**失败兜底**：预检失败或写入/读回校验失败时，不会抛工程报错，而是给出白话原因 + 诊断码（如 `E02` 占用、`E03` 容量不足、`E05` 镜像损坏/读回不一致），并列出四个选项：**重试**（回到确认页）、**换一个 U 盘**（回到第一幕重新选盘）、**保存诊断**、**安全退出**。诊断码只给客服/工程看，可截图或抄给客服。

**【保存诊断】（v2.3.0）**：选它会把本次失败现场写成一份本机诊断文件，弹窗只显示保存路径（如 `~/.local/state/shuyuan-usb-maker/diag/zhuojian-20261225-082443.txt`）：
- 内容：版本、时间、诊断码、白话原因、原始失败原因（工程细节）、所选 U 盘的型号/容量/身份串、安装镜像路径/大小/SHA-256、日志文件最近 60 行；
- 权限 `600`，只写本机状态目录（`$XDG_STATE_HOME/shuyuan-usb-maker/diag/`，默认 `~/.local/state/...`），同名已存在自动加后缀不覆盖，**不自动上传、不写桌面/下载目录**；
- 保存目录是符号链接或不可写时 fail-closed：不跟随链接、不留半成品文件，白话提示“没能保存诊断文件”并回显诊断码；保存成功后回到失败页继续选【重试】/【换一个 U 盘】/【安全退出】。

**安全等价**：图形流程与命令行调用同一套检查函数（`check_device`、`verify_image`、`check_image_not_on_target`、`verify_device_identity`、`unmount_target`、`dd` + 读回），确认时的设备身份与镜像快照经内部参数 `--expect-device-id`/`--expect-sha`/`--expect-size` 交给提权子进程复核；没有新增任何绕过开关。

## 命令行

```bash
shuyuan-usb-maker --list                              # 列出 USB 整盘
shuyuan-usb-maker --check-image --image /path/x.img   # 仅校验镜像（无需 root）
shuyuan-usb-maker --device /dev/sdb --image /path/x.img --dry-run   # 只检查不写
sudo shuyuan-usb-maker --device /dev/sdb --image /path/x.img        # 交互输入 INSTALL 后写入
sudo shuyuan-usb-maker --device /dev/sdb --image /path/x.img --yes  # 跳过交互（脚本用，仍做安全检查）
```

默认启用写后读回校验（`--verify`）；`--no-verify` 可关闭（不推荐）。`--gui` 模式同样遵守 `--no-verify`（会传给提权子进程，进度与完成提示明确显示已关闭读回校验；D677 前 GUI 子进程曾写死 `--verify` 导致该选项被忽略）。

内部参数（不经用户手输）：`--verify-py <path>` 与 `--verify-py-sha <64位hex>` —— 由提权启动器注入快照校验器路径与 SHA-256；root 侧 `verify_image` 在运行校验器前用 `verify_py_setup_elevated` 复核（摘要 64 位小写 hex、普通文件、`! -L`、`path_has_symlink` 不命中、属主 root、`sha256sum` 一致），任一不过即 `die`（fail-closed，不回落自定义路径、不降级）。

## 安全约束（与 Windows 版对齐并加强）

- 只接受整盘块设备；拒绝分区（`/dev/sdb1`）、`loop/ram/zram/sr/dm-/md/nbd` 等虚拟设备。
- 默认只允许 USB 传输类型的整盘（`--allow-non-usb` 仅供调试/测试）。
- 拒绝任何分区已挂载、swap、LVM/LUKS/RAID/ZFS、被上层 holder 占用的设备。
- 自动排除 `/`、`/boot`、`/boot/efi`、`/home`、`/usr`、`/var` 所在底层整盘。
- 拒绝容量 < 4 GiB 或小于镜像的设备。
- 拒绝镜像文件位于目标 U 盘自身（避免写入破坏源镜像）。
- 设备/镜像位置检查 fail-closed：`lsblk` 的挂载点/FSTYPE/TYPE/NAME/TRAN、`findmnt` 系统挂载来源、`df -P` 镜像所在盘与整盘回溯任一失败或输出为空即拒绝；挂载点先完整捕获再匹配，避免 `| grep -q` 的 SIGPIPE 误判；每个块设备及其分区 `/sys/class/block/<blk>/holders` 必须存在、可读且为空；btrfs 子卷后缀（如 `/dev/sdb1[/@]`）会剥离后解析。GUI 预检失败会以白话 + 诊断码弹窗，GUI 日志权限为 `600`。
- 确认后目标盘与源镜像绑定（防 TOCTOU）：确认设备时记录稳定身份串（设备路径、内核名、`/sys/class/block/<kname>` 真实路径、`MAJ:MIN`、容量、传输类型、型号、序列号、WWN），确认后、卸载后 `dd` 前各复核一次，任一字段变化或查询失败即中止；确认后重跑镜像校验并比对确认时的大小与 SHA-256，同大小改写或追加字节都会被拦截。GUI 经 `pkexec` 提权时把设备身份与镜像快照通过内部参数 `--expect-device-id`/`--expect-sha`/`--expect-size` 传给子进程，子进程按期望快照校验而不是只检查“当前是不是 USB”。D1084（CR-050）起写入前最后一次镜像复核与喂给 dd 在同一只只读 fd 上完成（校验的是哪一份 inode，写进 U 盘的就是同一份；见下“写入命令”）。
- 镜像校验：≥4096 B 且 512 字节整数倍、MBR 55AA、`EFI PART`、主 GPT 头 CRC32、分区表项 CRC32、p1 EFI System GUID、`alternateLBA = 总扇区-1`、备份 GPT 头 CRC32；若存在 `<image>.sha256` 必须匹配，否则仍计算 SHA-256 并警告。
- 写入命令（D1084 / CR-050 起）：镜像先以 `O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK` 打开并钉死 fd，`fstat` 复核普通文件 / 大小 / 同一 fd 流式 SHA-256 后 `dup2` 到 stdin，再 `dd of=整盘 bs=4M conv=fsync status=progress`（不再 `if=镜像` 按路径重开；无 python3 时降级 bash `exec {fd}<` + `readlink /proc/self/fd/<fd>` + `stat -L` + `sha256sum < /proc/self/fd/<fd>` + `dd if=/proc/self/fd/<fd>`），随后 `sync`、`blockdev --flushbufs`、`partprobe`/`blockdev --rereadpt`，并用 `sgdisk` 复核 p1 = EF00；读回用 `dd if=整盘 bs=4M iflag=count_bytes,skip_bytes count=镜像大小 | sha256sum` 与镜像 SHA-256 比对。
- 日志：`~/.local/state/shuyuan-usb-maker/usb-maker.log`（可用 `--log` 或 `SHUYUAN_USB_MAKER_LOG` 覆盖；铸简台写盘前会清空该日志再写入本次记录）。铸简台写盘日志若状态目录建不出来（HOME 缺失/只读等），改 `mktemp` 随机名 `$TMPDIR/shuyuan-usb-zj.XXXXXX.log`（`O_EXCL`、0600；失败则只写 `/dev/null`），不再退回可预测的 `/tmp/…$$` 固定名；`pkexec` 提权子进程（`PKEXEC_UID` 存在）只向「调用者自己的普通文件」追加日志，符号链接 / 非本属主 / 不存在的 `--log` 路径一律丢弃文件日志（只留 stderr）；D1062（CR-035）起不再按路径 `>>`/`chmod`，D1068（CR-041，收口 CR-035 残留）起 root 侧**不再由 bash 打开日志文件**（旧 `exec 9>>"${LOG_FILE}"` 带 `O_CREAT` 且跟随符号链接：预检 `stat` 后换成悬空链接会先落地 0 字节 root 空文件，且 fd 9 无 `O_CLOEXEC` 被子进程继承）：改为 python3 日志接收器子进程（`LOG_SINK_PY`）`os.open(path, O_WRONLY|O_APPEND|O_NOFOLLOW)`（不 `O_CREAT`；悬空链接 → `ELOOP`，不新建文件）→ `os.fstat` 复核普通文件且属主 == `PKEXEC_UID` → `os.fchmod(fd, 0o600)` → `fcntl(fd, F_SETFD, FD_CLOEXEC)` → 读管道写日志（拒绝/异常也把管道读到 EOF 再退出，防 `SIGPIPE` 杀脚本），拒绝时 stderr 白话 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件: …）`；bash 只持动态分配的管道写端 `LOG_FD`（`exec {LOG_FD}> >("${py_bin}" -c "${LOG_SINK_PY}" "${LOG_FILE}" "${PKEXEC_UID}")`，不再固定 9），`main` 的 EXIT trap 先 `log_sink_close`（关管道 + `wait` 接收器落盘）再清 `sy-elev.*` 快照目录；`log()` 仍只写 `>&"${LOG_FD}"`；无 python3 时丢弃文件日志（fail-closed）；`ZJ_ERR_FILE` 在 `mktemp` 失败时回退 `/dev/null`。
- 提权链（D1061，CR-034，收口旧账 D1010）：`pkexec` 不再直接执行用户可写目录里的 `shuyuan-usb-maker.sh` / `shuyuan-verify-image.py`。确认后父进程对 `SELF` 与 `find_verify_py` 结果算 SHA-256（须 64 位小写 hex；算不出或 `SELF/verify_py/DEVICE/IMAGE/logf/EXPECTED_*` 含 CR/LF 即拒绝提权、`zj_spawn_writer` 返回 2、不调用 pkexec），再 `pkexec /bin/bash -c "$(zj_elev_launcher)" sy-elev "<SELF>" "<SELF_SHA>" "<VERIFY_PY>" "<PY_SHA>" "<uid>" --device …`；启动器（root）`pathok`（绝对路径、拒 `//`/`/../`/`/./`/CR/LF、逐级 `-L` 拒、逐级属主 ∈ {root, `PKEXEC_UID` 或 `$5` 调用者}、拒 world-writable、目录 group-writable 仅当属主 root、普通文件拒 `m&022`）→ `mktemp -d /run/sy-elev.XXXXXX`（回落 `/tmp`）`cd + pwd -P` + `trap rm -rf EXIT` + `chmod 700` → `cat` 两份副本 → `sha256sum` 与确认阶段摘要比对（不符 exit 98，stderr `elevated-refused: 快照摘要与确认阶段不一致`；路径/身份不过 exit 99）→ `shift 5; exec /bin/bash "$d/shuyuan-usb-maker.sh" --verify-py "$d/shuyuan-verify-image.py" --verify-py-sha "$P4" "$@"`。子进程 `main` 识别 `SCRIPT_DIR` 形如 `sy-elev.*` 时 `trap 'rm -rf -- "${SCRIPT_DIR}"' EXIT`；`find_verify_py` 优先 `VERIFY_PY`；`py_bin` 优先 `/usr/bin/python3`；`zj_classify` / `zj_act_write_and_finish` 对拒绝（spawn 返回 2、子进程退出码 98/99）翻成白话诊断码 `E10`：“工具文件可能被替换，或所在位置不安全，为安全起见已停止写入；请从官方下载处重新解压整个工具包后再试。” 说明：polkit 授权框里程序名会显示 `/bin/bash`（系统通用提示）；家目录/安装目录若为组可写（如 umask 002 产生的 775）会被 `pathok` 拒（`E10`），`chmod g-w` 即可。

## 校验说明

- 优先使用同目录的 `shuyuan-verify-image.py`（纯标准库）；系统没有 python3 时降级为 `sha256sum + dd/od + 可选 sgdisk` 校验并在日志中提示未精确校验 CRC32 的部分。
- U 盘容量大于镜像时，GPT 备份头位于镜像末尾而非设备末尾（与 Windows 版一致，多数 UEFI 固件按主 GPT 启动）；工具会给出提示。不要随意运行会改写分区的修复命令。

## 已测试范围与未实测边界

- 已在 WSL Ubuntu 22.04 上验证：脚本语法、真实 `shuyuan-install-usb.img`（2,949,661,184 B，SHA-256 `5a758bbc...a50a7`）的镜像校验、无 USB 设备时的 `--list` 文案、失败退出码。
- 2026-12-21 新增 mock `lsblk/findmnt/df/blockdev` 旧/新对比 harness `14/14 PASS`：挂载/FSTYPE/TYPE/NAME 查询失败、挂载 10 万行 SIGPIPE、findmnt/df 失败、根盘设备链失败、btrfs 镜像在目标盘等旧版放行场景现均拒绝；GUI 预检失败弹出 zenity 错误框。该结果仍是 mock，不是真实 U 盘写入证据。
- 2026-12-21 新增确认后目标盘/源镜像 TOCTOU 旧/新对比 harness `23/23 PASS`（10 组交互场景：序列号/型号/容量/devno/传输类型/WWN 变化、身份查询失败、镜像内容篡改/追加字节，旧版 `0 yes` 仍写盘、新版 `1 no` 拒绝；GUI 子进程 `--expect-*` 快照交接 7 项；另 6 项拒绝原因断言）。该结果仍是 mock，不是真实 U 盘写入证据。
- 2026-12-25 铸简台 v2.2.0 新增 `test-zhuojian-flow.sh`（mock zenity 队列应答 + 设备函数桩）**62 PASS / 0 FAIL**：四幕弹窗顺序与白话文案、单盘默认预选、朱砂确认默认焦点在【止】、确认页点【止】回验卷幕、读回失败→E05 兜底→【换一个 U 盘】回幕一、设备已挂载→E02→【重试】→【安全退出】、无 U 盘【刷新】、坏镜像→选其他→好镜像完成、容量不足→E03、弹窗文案禁词扫描、CLI `--version`/`--check-image` 回归。**该结果仍是 mock zenity + 桩设备，不是真实桌面环境下的 zenity 弹窗实测**。
- 2026-12-25 深挖漏洞 D1062（CR-035）在同上 harness 扩到 **126 PASS / 0 FAIL**：新增 T13 日志 fd 钉死 12 条（7 静态：`{ exec 9>>"${LOG_FILE}"; } 2>/dev/null`、`stat -L -c '%u'` / `'%F'` 复核 `/proc/self/fd/9`、`chmod 600 /proc/self/fd/9`、`printf … >&"${LOG_FD}"`、`exec 9>&-`、awk 断言 LOG_FD 分支在 LOG_FILE 之前；5 行为级［root 下］：属主不是 PKEXEC_UID 丢弃、调用者普通文件被接受并 `LOG_FILE|9|600`、`probe-line` 经 fd 9 落入文件、校验后 `rm+ln -s` 换链接 `log` 后 victim 仍 `ORIG` 且权限 644）；`d1062_verify.sh`（WSL root + `setpriv` uid 1000，`/srv/d1062` 下 1000:1000 的 app 副本，子进程以 `PKEXEC_UID=1000 /bin/bash <脚本> --device /dev/sdz --image <fixture> --verify --yes --log <logf>` 形态 run）**25 PASS / 0 FAIL**（连跑 3 次一致）：旧版 OLD-A 起跑 30 ms 后原子换符号链接 5/5 命中（root:root 0644 victim 1 行 → 3 行，追加 `镜像校验通过 …` / `不是块设备`），OLD-B 高频翻转竞争下 root `chmod 600` 落到 victim；新版 NEW-A 同 30 ms 换链接 5 次 victim 0 命中且 stderr 5/5 仍有 `镜像校验通过`、NEW-B 起跑即符号链接 old/new 都拒（`忽略不安全的日志路径`）、NEW-C `/proc/<pid>/fd/9` 换链接后为 `… (deleted)` 且 victim 仍 1 行、NEW-D 正常路径落盘 mode 600 / 属主 1000 / stderr 日志仍上屏、NEW-E 旧版正常路径对照。- 2026-12-25 铸简台 v2.3.0 + D1061 在同上 harness 扩到 **114 PASS / 0 FAIL**：新增 T12 提权链 19 条（`/bin/bash -c "$(zj_elev_launcher)" sy-elev`、`hasnt` pkexec 直接执行 SELF、摘要与 uid 参数、启动器注入 `--verify-py/--verify-py-sha`、`pathok`、`h1/h2` 复核、`die "${VERIFY_ERR}"`、`--verify-py-sha` 解析、E10、`sy-elev.*) trap`；启动器 `bash -n` 与文本断言）；`d1061_verify.sh`（WSL root + `setpriv` uid1000/501，mock pkexec 记录 NUL 分隔 argv、root 侧设 `PKEXEC_UID` 执行）**54 PASS / 0 FAIL**：旧版 `old_A_malicious_verifier_ran_as_root=1` / `old_B_malicious_script_ran_as_root=1` 复现；新版别人属主 app/777 目录/确认后换文件/符号链接/组可写/`PKEXEC_UID` 不一致 → 99 或 98 且 marker 未出现；正向（自己的 app 未篡改、root 属主 pkg 形态）→ 日志 `镜像校验通过` 后停在「不是块设备」；直调 `--verify-py/--verify-py-sha` 缺摘要/错摘要/非 hex/非 root 属主/符号链接/只给摘要全拒；父进程字段含换行 → rc=2 且 pkexec 未被调用。原 v2.3.0 摘要（保留）：2026-12-25 铸简台 v2.3.0 在同上 harness 扩到 **95 PASS / 0 FAIL**：新增 T9（写失败 E05 → 失败页选【保存诊断】→ 弹窗告知路径并声明不上传 → 回到失败页 → 换盘 → 取消；断言诊断文件只生成 1 份、`stat` 权限 `600`、内容含版本 `2.3.0`/诊断码 `E05`/白话原因/原始原因/所选 U 盘与身份串/镜像文件名与 64 位 SHA-256/最近日志段含 `FAIL` 行）、T10（`XDG_STATE_HOME` 指向不可写 `/proc/...` → 白话“没能保存诊断文件”+ 诊断码 → 回失败页可安全退出）、T11（诊断目录被换成符号链接 → fail-closed，链接目标 0 文件、状态目录 0 诊断文件、原链接未被替换）。仍为 mock zenity + 桩设备，**非真实桌面实测**。
- 2026-12-25 深挖漏洞 D1068（CR-041，收口 CR-035 残留）在同上 harness 保持 **126 PASS / 0 FAIL**：T13 改写为 12 条（7 静态：`os.O_WRONLY | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)`、`if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:`、`os.fchmod(fd, 0o600)`、`fcntl.fcntl(fd, fcntl.F_SETFD, fcntl.FD_CLOEXEC)`、旧 `{ exec 9>>"${LOG_FILE}"; }` 0 处、`printf … >&"${LOG_FD}"`、EXIT trap 含 `log_sink_close; rm -rf -- "${SCRIPT_DIR}"`；5 行为级［root 下］：属主不是 PKEXEC_UID 丢弃、调用者普通文件被接受并拿动态管道 fd（≥10）/ 接收器 chmod 600、`probe-line` 经接收器落盘可见、校验后 `rm+ln -s` 换链接 victim 仍 `ORIG` 且 644）。`d1068_verify.sh`（WSL root + `setpriv` uid 1000，子进程 `PKEXEC_UID=1000 /bin/bash <脚本> --device /dev/sdz --image <fixture> --verify --yes --log <logf>`；旧脚本 = `git show HEAD:` 副本；`TARGET=/srv/d1068/victimdir/created_by_root.txt` 在 root:root 0755 目录）**55 PASS / 0 FAIL**（连跑 3 次一致）：旧版自然竞争（uid1000 高频翻转 普通文件↔悬空链接）20 次命中 5–11 次落地 `regular empty file|root:root|0644|0`、放大窗口（`stat` 慢门 shim 等真 stat 拿到 uid=1000 结果后发信号让 uid1000 换悬空链接）必中、root 子进程 fd `9 -> /srv/d1068/logs/u.log`；新版放大窗口 `TARGET` 不存在且 stderr `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件` + `Too many levels of symbolic links`、自然竞争 0/15、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC`+`O_APPEND`+`O_WRONLY`、子进程只继承 `10 -> pipe:[…]` 无日志文件、正常路径 `wait` 返回即落盘 `600:1000` 含 `FAIL /dev/sdz 不是块设备`、非 pkexec root（600:0）/ 非 root（600:1000）`--check-image` rc=0 回归、启动即符号链接 old/new 都拒。
- 2026-12-26 升 **v2.3.1**（版本口径对齐 Windows v2.3.1，功能同 v2.3.0，仅版本号与重打包）：`test-zhuojian-flow.sh` 保持 **129 PASS / 0 FAIL**（T9 诊断含版本 `版本: 2.3.1`、T8 `--version` == `shuyuan-usb-maker (Linux) 2.3.1`）；重打包 `shuyuan-usb-maker-linux-v2.3.1.tar.gz`（包内脚本 `VERSION="2.3.1"`、`--version` 输出 2.3.1）。仍是 mock zenity + 桩设备。
- 2026-12-26 深挖加固（D1084 / CR-050）提权写盘镜像 fd 钉死：旧版 `write_image()` 在 `verify_confirmed_image` → `unmount_target` → `verify_device_identity` 之后按路径 `dd if="${IMAGE}"` 重开镜像——同 uid 进程在校验后把镜像换成符号链接（指向 root-only 文件 → root dd 把该文件写进 U 盘泄露）、换成同大小另一份镜像（确认过的镜像被偷换）或 FIFO（root dd 阻塞）均可复现。新版新增 `IMG_FEED_PY` / `pin_image_fd_and_check()` / `write_verified_image()`：`O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK` 打开 → `fstat` `S_ISREG` → 大小 == `IMAGE_SIZE` → 同一 fd 流式 sha256 == `IMAGE_SHA` → `lseek(0)` → `set_blocking(True)` → `dup2(fd, 0)` → exec `dd of=整盘 bs=4M conv=fsync status=progress`；`write_image()` 改调 `write_verified_image || die "dd 写入失败"`；无 python3 降级 bash `exec {fd}<` + `/proc/self/fd/<fd>` 复核 + `dd if="/proc/self/fd/${fd}"`（降级路径换 FIFO 仍可阻塞 root dd，仅 DoS，已注释）。`test-zhuojian-flow.sh` 129 → **157 PASS / 0 FAIL**（新增 T14：11 静态 + python 正向/符号链接/FIFO/同大小异内容/大小不符/钉死后换路径 shim dd + 降级 `pin_image_fd_and_check` 3 例）；`d1084_verify.sh` **98 PASS / 0 FAIL** ×3 逐字节一致（旧版 = `git show 01b249c`；Linux 旧版 `swap-link` → 设备 26 B == secret、`swap-other` → == 另一份镜像、`swap-fifo` → timeout 124、`swap-in-dd` → secret 入设备；新版 `swap-link` rc=1「无法安全打开安装镜像（不跟随符号链接）」device 0 B、`swap-other` rc=1「写入前镜像内容与已校验 SHA-256 不一致」、`swap-fifo` rc=1「安装镜像不是普通文件」、`swap-in-dd` rc=0 device == 原镜像、`none` rc=0）；主脚本 69,311 B / 1473 行 → **75,387 B / 1584 行 / `5eb50f78593ac090b7eb0a81a7b5a067c744132ad6515ca374c3a54a6218ff8d`**；重打包 `shuyuan-usb-maker-linux-v2.3.1.tar.gz` 56,224 → **57,985 B** / `e7ebf3ac26df9786474983bdf662bcdb015022869008915cf2eca07220a2bb05`。
- **未在真实 Linux 桌面 + 真实 U 盘上实测 GUI 与写入**；`pkexec` 授权弹窗、zenity 弹窗实际外观/按钮行为（`--ok-label`/`--cancel-label`/`--default-cancel`/`--list`、`--radiolist` 隐藏列）、zenity 进度条和真实块设备读回需在目标 Linux 发行版上验证。不要拿装有数据的硬盘测试。

## 常见问题

- **提示需要 root**：写入必须管理员权限，请用 `sudo shuyuan-usb-maker ...`；图形界面会调用 `pkexec` 弹系统授权框。
- **未发现 USB 整盘**：确认 U 盘已插入且容量 ≥ 4 GiB；某些 USB-SATA 桥接器会短暂显示为 0 B 或需要重新插拔。
- **U 盘写了但不启动**：确认主板关闭 Secure Boot 与 CSM，启动菜单选带 `UEFI:` 前缀的 U 盘项。
- **看不到图形界面**：系统没装 zenity（`sudo apt install zenity`）或没有图形显示时，工具自动回退到终端交互模式；也可用 `--list` / `--device` 命令行。