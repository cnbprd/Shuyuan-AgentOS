# install-logs（安装失败日志库）

安装枢元 OS 时只要出现报错（`SY_INSTALL_FAIL`），安装器会自动在安装 U 盘上写一份报告包；**必须把它收集到本目录并提交**，否则问题无法定位。这是硬性流程，不是可选项。

## 适用期限（日落条款，2026-12-18 定）

- 本目录是**第一版正式版发布前**（pre-1.0 预发布阶段）的临时日志库，上面这条“必须收集到 `install-logs/` 并提交推送”的硬性要求**只在此期间有效**。
- **第一版正式版（v1.0.0）发布后，本要求取消**：`upload-install-log.sh` 自动切换到 `http` 归集端，把报告目录打成 tar.gz POST 到 `ENDPOINT`（见下两节），不再提交到仓库 `install-logs/`。届时本目录归档只读保留，不再接收新报告。
- 判定：仓库出现正式版 tag（匹配 `v[0-9]*` 且不带 `-rc`/`-dev` 等预发布后缀）即视为已发布。此后默认后端为 `http`，`repo` 后端默认拒绝（exit 3，`SY_LOG_ALLOW_AFTER_RELEASE=1` 仅供过渡）；正式版 tag 之前默认 `repo`。
- 后端选择优先级（高 → 低）：环境变量 `SY_LOG_BACKEND` / `SY_LOG_ENDPOINT` / `SY_LOG_TOKEN` → `scripts/installer/log-destination.conf` 的 `BACKEND=` / `ENDPOINT=` / `TOKEN=` → 自动（正式 tag 前 repo，之后 http）。
- 剩余待办（运维）：部署一个接收端，把地址填进 `scripts/installer/log-destination.conf` 的 `ENDPOINT=` 并提交；token 走环境变量 `SY_LOG_TOKEN`，不要写进仓库文件。代码侧已就绪，见下节。

## 正式版后的归集端（http 后端，代码已就绪）

- 参考接收器：`scripts/installer/log-receiver.py`（Python 3 标准库，无第三方依赖），落盘目录与 `install-logs/` 同构：

  ```bash
  # 形态 A：本机回环 + 反代终止 TLS
  python3 scripts/installer/log-receiver.py --dir /var/lib/sy-install-logs --host 127.0.0.1 --port 8080 --token <TOKEN>
  # 形态 B：直接 HTTPS（TLS≥1.2）
  python3 scripts/installer/log-receiver.py --dir /var/lib/sy-install-logs --host 0.0.0.0 --port 443 \
      --token <TOKEN> --tls-cert fullchain.pem --tls-key privkey.pem
  # token 也可用环境变量 SY_LOG_TOKEN；健康检查: GET /healthz
  ```

- 部署与运维：systemd 单元 `scripts/installer/log-receiver.service`、反向代理（Caddy/Nginx）示例、备份/保留/排障步骤见 `scripts/installer/LOG-RECEIVER-DEPLOY.md`。

- 上传协议：`POST <ENDPOINT>`（默认路径 `/v1/install-logs`），`Content-Type: application/gzip`，body 为 `<report-id>/` 目录的 tar.gz（四件套 + `collected.json` 原样打包）。
  - 请求头：`X-Sy-Report-Id: <report-id>`、`X-Sy-Sha256: <tar.gz 的 SHA-256>`、`Idempotency-Key: <SHA-256>`；配置了 token 时带 `Authorization: Bearer <TOKEN>`。
  - HTTPS：默认跟随系统信任库；自签/私有 CA 时客户端设 `SY_LOG_CACERT=<ca.pem>`（或 `log-destination.conf` 的 `CACERT=`），证书不匹配会被 curl 拒绝（脚本重试 3 次后 exit 4）。
  - 响应：`201` 新接收、`200` 已存在且落盘目录树逐字节相同（幂等，同 report-id 不重复落盘；并发上传同 report-id 且内容相同也只有一个 201，其余 200）、`409` 同 report-id 已存在但内容不同（保留原报告，不覆盖也不丢弃新包，请换 report-id 重传）、`400` 载荷非法（sha 不符、路径穿越、缺必需文件、归档成员超 200、重复成员路径、成员声明长度不符/截断、成员路径含 NUL、单个路径组件 >255 字节、归一化路径 >4000 字节或触发 `ENAMETOOLONG`）、`401` 鉴权失败、`413` 过大；`5xx` 或网络错误由上传脚本重试 3 次（2s、4s 退避），成功后打印 `SY_LOG_UPLOADED backend=http ...`。接收器流式逐成员解包，成员数上限在每个成员进入时立即生效，不会先把整份归档成员表物化到内存；超长路径按客户端载荷非法返 400，不会误报 500 让上传端重试。
- 换用其它归集端（对象存储、自建服务等）只要实现同一 POST 契约即可，不必改收集脚本。
- 迁移：正式版发布前只需部署接收端并把 `ENDPOINT=` 填进配置；正式版 tag 一打，上传自动走 http。

## 报告包从哪来

- 安装器（营室）在失败时写入 U 盘：
  - 首选 `ESP`（FAT32，`/SY-LOGS/<report-id>/`，Windows 可直接读）；
  - ESP 不可写时退回载荷分区（ext4，`/SY-LOGS/<report-id>/`，需 Linux 读取）。
- 串口终端会打印 `SY_LOG_SAVED dir=...` 与 `SY_INSTALL_FAIL reason=...`。

## 目录结构

```
install-logs/
  <report-id>/            # 例：20261218T205512-1234，安装器生成，不要改名
    meta.txt              # report_id / result / reason / kernel / target
    install.log           # 安装器文字记录（步骤与失败原因）
    dmesg.txt             # 内核环形缓冲（USB/NVMe/IO 报错）
    probe.txt             # cmdline、分区表、块设备、sy-layout、载荷清单与校验和
    README.txt            # 安装器写入的说明
    collected.json        # 收集脚本补充：收集时间、主机、U 盘型号/序列号、备注
```

缺任何一个必需文件（`meta.txt` / `install.log` / `dmesg.txt` / `probe.txt`）都视为无效报告，上传脚本会拒绝提交。

## 怎么上传

Windows（推荐）：

```powershell
# 插入出错的安装 U 盘，管理员 PowerShell
powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1
# 收集后确认内容，再提交
powershell -ExecutionPolicy Bypass -File scripts\installer\windows\collect-install-log.ps1 -Upload
```

Windows 收集脚本把 U 盘报告目录当作不可信输入：目录名须匹配 `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`，四件套（`meta.txt` / `install.log` / `dmesg.txt` / `probe.txt`）必须存在、非空且为普通文件；`SY-LOGS` 根目录本身必须是真实目录，且 `-FromPath` 整条路径任一级（父目录或叶子、含尾斜杠）存在 junction/符号链接即拒绝（D666，磁盘扫描跳过），拒绝报告目录内 junction/符号链接、超过 20 MiB 或超过 198 个子项的目录，只收集有效报告（全部无效时非零退出）。20 MiB 以普通文件字节总和计算（`20971520` 字节），补写 `collected.json` 后会按 staging 最终字节再复检一次（D666）。临时分配的无盘符 ESP 盘符在成功或异常退出时都会在 `finally` 中移除。

Linux / WSL：

```bash
# U 盘已挂载时直接给路径；或给挂载点
bash scripts/installer/collect-install-log.sh --from-path /media/$USER/<USB>/SY-LOGS
bash scripts/installer/upload-install-log.sh install-logs/<report-id>
```

Linux 收集脚本与 Windows 同口径：四件套（`meta.txt` / `install.log` / `dmesg.txt` / `probe.txt`）必须存在、非空、为普通文件且文件名精确小写（按目录项实际大小写比对，兼容 FAT32 挂载大小写不敏感），`collected.json` 不能是目录，拒绝 `--from-path` 整条路径任一级符号链接（D666，含父目录链接、尾斜杠、相对路径）、符号链接、硬链接（`-links +1`）与特殊文件，来源子项超过 198 个或普通文件字节总和超过 20 MiB（`20971520` 字节，按 `find -type f -printf '%s'` 字节统计，不用 `du -sk` 块占用）即拒收；单个坏报告跳过并继续处理同一 `SY-LOGS` 下后续合法报告（全部无效退出 2，没有任何报告退出 3）。收集时先复制到 `install-logs/.staging.*`，复验四件套、写入 `collected.json` 后按最终文件字节总和再检查 20 MiB 上限，最后原子改名为 `<report-id>`；失败不会留下半成品目录。安装器 `write_report()` 同样只有在五件套全部写完、非空且 `meta.txt` 前两行协议字段正确后才宣布保存成功，日志缓冲不可写时也会写一条最小失败 `install.log`。

`upload-install-log.sh` 在走 repo/http 后端之前先统计报告目录内条目数与普通文件字节总和（D666 起 20 MiB 上限改为 `find -type f -printf '%s'` 字节口径，与 Windows/Linux 收集器一致，不再用 `du -sk` 受 ext4 尾块和 NTFS 常驻小文件影响）：因 `tar -czf -C parent -- NAME` 会额外打包顶层报告目录本身，目录内超过 199 个条目（总成员将超过接收器 `MAX_MEMBERS=200`）或字节总和超过 `20971520` 字节会直接 `ERROR` 退出 1，不再提交/上传后才被接收端以 400 拒绝。收集器生成的新报告会额外补写 `collected.json`，因此收集端对来源子项的上限仍是 198，并对补写后的 staging 总字节再复检一次。

**同名冲突改名（2026-12-21 D662）**：Linux/Windows 收集器遇到 `install-logs/<report-id>` 已存在时，不再直接拼 `<report-id>-2`，而是把原名截到 `128 - len("-N")` 再拼 `-N`（N 从 2 递增并循环避让），保证结果仍在 `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$` 且不超过 128 字符；`collected.json` 的 `report_id` 与最终目录名一致。旧实现下 127/128 字符的报告 ID 冲突后会生成 129/130 字符目录，收集成功但上传/接收端必然拒收。

**证据链加固（2026-12-21 D664）**：① Windows 收集器要求 `SY-LOGS` 根目录本身是真实目录：`-FromPath` 指向 junction/符号链接直接报错，磁盘扫描跳过，处理前再复检；旧实现只 `Test-Path`，会跟随 junction 把宿主目录文件当报告收走。② `upload-install-log.sh` 的 repo 后端对已在 `HEAD` 的报告强制只读：工作区或暂存区有任何修改/增删（含被 `.gitignore` 忽略的附加文件）直接 exit 1，不再二次提交改写证据；新报告在提交前逐文件 `git check-ignore` 与 `git ls-files --error-unmatch`，任何被 `.gitignore` 静默漏掉的附加文件都会报错而不是假成功。③ 上传器与 Linux 收集器拒绝硬链接普通文件（`-type f -links +1`）：GNU tar 会为硬链接生成 `LNKTYPE` 成员，接收器只接受普通文件/目录会以 400 拒收。④ `log-receiver.py` 同 report-id 只有落盘目录树与新包解包内容逐字节相同才 200 `already-exists`；不同内容（含并发竞争）返回 409 并保留原报告，不再把不同现场日志当幂等成功静默丢弃。测试为 Windows Temp/WSL 临时 git 仓库与本地 HTTP harness `4/4 + 10/10 + 11/11 = 25/25 PASS`。

**路径与体积口径收口（2026-12-21 D666）**：① Linux 收集器 `--from-path` 改用 `cd -P`/`cd -L` 落点比较，拒绝整条路径任一级符号链接（父目录链接、尾斜杠、相对路径）；旧实现只查叶子路径，会跟随父目录链接收集宿主目录里的报告。② Windows 收集器新增 `Test-ReparsePointInPath` 逐级查 `-FromPath` 每一级 `ReparsePoint`，补写 `collected.json` 后用 `Get-ReportBytes` 按最终普通文件字节复核 20 MiB 上限。③ Windows/Linux 收集器与上传器的 20 MiB 统一为普通文件字节总和，不再用 `du -sk`：ext4 上 198×101 KiB（19.53 MiB）报告会被旧版按 4 KiB 尾块算成 20592 KiB 误拒，NTFS 上小文件常驻 MFT 计 0 块会让旧上传器放行刚超 20 MiB 的报告。测试为 Windows 收集器 `16/16` + Linux 收集器/上传器 `24/24` = `40/40 PASS`。

**接收器解压流上限与收集器元数据收口（2026-12-21 D667）**：① `log-receiver.py` 不再把 `r|gz` 流交给 `tarfile` 自行解压：`tarfile` 解析 GNU longname/PAX 扩展头时按头内声明的 `size` 一次性读取，发生在成员计数与 64 MiB 解包上限校验之前，实测 130,590 B 的压缩包即可让旧接收器峰值内存到约 293 MiB（PAX 64 MiB 声明包约 158 MiB）。现用 `gzip.GzipFile` + `_BoundedTarStream` 限制单次 `read` ≤1 MiB、累计解压 ≤72 MiB（`MAX_UNPACKED`+8 MiB），超限返回 `413 decompressed tar stream too large`；合法报告、长路径、恰好 64 MiB 解包报告仍 201，截断 gzip 返回 400。② Linux 收集器对只读来源目录（0555）复制后执行 `chmod u+rwx "$STAGING"`，避免 `cp -a` 继承只读权限后写 `collected.json` 失败还被 Bash `if ! { ...; } > file` 静默当作成功继续输出 rc0（旧版会收完却没有 `collected.json`、目录停留在 555）。③ 同名冲突循环同时检查 `-e` 与 `-L`，目标名被悬空符号链接占用时保留链接并改用 `-2` 后缀，不再因 `mv -T` 不能覆盖非目录而中断整次收集（旧版 rc2）。④ `json_escape` 补齐 `\b`/`\f` 与其余 `<0x20` 控制字符的 `\u00XX` 转义并保留 UTF-8，`--note` 含控制字符时 `collected.json` 仍是合法 JSON。测试为接收器 `15/15` + Linux 收集器 `8/8` = `23/23 PASS`。

**上传器相对路径与计数口径（2026-12-21 D676）**：`upload-install-log.sh <report-dir>` 解析 `<report-dir>` 前先记录调用者 cwd；相对路径优先按调用者当前目录解析，调用者目录下不存在时再回退仓库根目录（保留从任意 cwd 传 `install-logs/<id>` 的旧用法）。旧版先 `cd "$REPO_ROOT"` 再解析，http 后端从报告父目录以相对路径调用会报 `report dir not found`（exit 2）；符号链接报告目录（相对/绝对）仍拒绝 exit 1。

**收集来源元数据（2026-12-21 D677）**：`collect-install-log.sh` 写 `collected.json` 时，`--from-path` 模式的 `source` 改为 `cd -P` 解析后的 `SY-LOGS` 目录绝对路径（支持相对路径调用、带引号/空格路径经 JSON 转义）；`--device` 模式仍记录设备路径（如 `/dev/sdb1`）。旧版固定写 `$DEVICE`，`--from-path` 时该字段恒为空串，无法追溯报告来自哪块 U 盘/目录。
**Windows 收集器句柄绑定复制（2026-12-25 D1066，CR-039）**：Windows 收集脚本复制报告文件时不再按字符串路径 `[System.IO.File]::Copy($f.FullName, $outFile, $true)`——`Get-ReportPlan` 检查 junction/硬链接之后、复制之前把已检查目录换成指向目录外的 NTFS junction 会被解引用，目录外文件被当普通文件复制进 `install-logs/<report-id>/`，`-Upload` 会随报告上传。现通过 `SySafeCopy.CopyRegularFile` 以 `FILE_FLAG_OPEN_REPARSE_POINT` 打开源文件，在同一句柄上复核非重解析点/非目录、`NumberOfLinks == 1`，`GetFinalPathNameByHandleW` 最终路径须与计划路径一致（否则 `source path resolved elsewhere`），句柄大小与读循环受剩余 20 MiB 预算限制，从同一句柄写到 `FileMode.CreateNew` 新文件并 `Flush(true)`；被换报告整份 `skipped during copy` 跳过。验证 `d1066_verify.ps1` 12 PASS / 0 FAIL（旧版竞态 `leaked=OUTSIDE_SECRET_D1066`，新版 `rc=1 leaked=[]`）。


## 规则

1. **只增不改**：报告包内容不得编辑、裁剪或“美化”，否则证据失效；`upload-install-log.sh` repo 后端会拒绝任何对已提交报告的修改/增删（D664）。
2. **一故障一目录**：同一问题多次复现各自保留，修复结论写入该目录的 `collected.json` 的 `note` 字段之外的地方（如 issue/CHANGELOG），不改原始日志。
3. **脱敏**：`dmesg.txt` 可能包含磁盘序列号、UUID、MAC 地址。本仓库为私有仓库，可原样提交；**任何对外发布前必须脱敏**。
4. **体积**：单包上限 20 MiB（上传脚本强制）；超限说明日志异常，先在 issue 中说明。
5. **保留**：问题闭环后不删除，作为安装器回归样本长期保留。

## 与代码的关系

- 安装器写包逻辑：`scripts/installer/init.sh`（`save_report` / `write_report`）。
- U 盘 ESP 标记文件：`SY-INSTALL-TAG`（由 `build-install-usb-image.sh` 写入）。
- QEMU 回归：`CANCEL_CHECK=1` / `SMALL_DISK_CHECK=1` 会校验报告包能从 U 盘副本中取出。
- 上传分发：`scripts/installer/upload-install-log.sh`（repo/http 双后端）；配置 `scripts/installer/log-destination.conf`；参考接收器 `scripts/installer/log-receiver.py`。
- `.gitignore` 全局 `*.log` 会吞掉 `install.log`，已用 `!install-logs/*/install.log` 反排除；上传脚本提交前会断言四个必需文件确实进入暂存区。
- 上传脚本用 `git commit --only -- <REL>` 只提交本次报告目录：仓库里其他已暂存改动不会被夹带进日志提交，也不会被这次日志上传推走；push 仍会推送当前分支已有的本地提交。