# install-logs（安装失败日志库）

安装枢元 OS 时只要出现报错（`SY_INSTALL_FAIL`），安装器会自动在安装 U 盘上写一份报告包；**必须把它收集到本目录并提交**，否则问题无法定位。这是硬性流程，不是可选项。

## 适用期限（日落条款，2026-12-18 定）

- 本目录是**第一版正式版发布前**（pre-1.0 预发布阶段）的临时日志库，上面这条“必须收集到 `install-logs/` 并提交推送”的硬性要求**只在此期间有效**。
- **第一版正式版（v1.0.0）发布后，本要求取消**：不再向仓库 `install-logs/` 提交报错日志，改为上传到新的日志归集位置（待定，正式版发布前另行设计并同步改收集/上传脚本）。届时本目录归档只读保留，不再接收新报告。
- 判定：仓库出现正式版 tag（匹配 `v[0-9]*` 且不带 `-rc`/`-dev` 等预发布后缀）即视为已发布。`scripts/installer/upload-install-log.sh` 检测到正式版 tag 后默认拒绝提交；过渡期确需提交须显式设 `SY_LOG_ALLOW_AFTER_RELEASE=1`。
- 待办（正式版前完成）：确定新的日志归集位置（候选：对象存储 / 独立日志仓库 / issue 附件），并改造 `collect-install-log.*` 与 `upload-install-log.sh`。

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

Linux / WSL：

```bash
# U 盘已挂载时直接给路径；或给挂载点
bash scripts/installer/collect-install-log.sh --from-path /media/$USER/<USB>/SY-LOGS
bash scripts/installer/upload-install-log.sh install-logs/<report-id>
```

## 规则

1. **只增不改**：报告包内容不得编辑、裁剪或“美化”，否则证据失效。
2. **一故障一目录**：同一问题多次复现各自保留，修复结论写入该目录的 `collected.json` 的 `note` 字段之外的地方（如 issue/CHANGELOG），不改原始日志。
3. **脱敏**：`dmesg.txt` 可能包含磁盘序列号、UUID、MAC 地址。本仓库为私有仓库，可原样提交；**任何对外发布前必须脱敏**。
4. **体积**：单包上限 20 MiB（上传脚本强制）；超限说明日志异常，先在 issue 中说明。
5. **保留**：问题闭环后不删除，作为安装器回归样本长期保留。

## 与代码的关系

- 安装器写包逻辑：`scripts/installer/init.sh`（`save_report` / `write_report`）。
- U 盘 ESP 标记文件：`SY-INSTALL-TAG`（由 `build-install-usb-image.sh` 写入）。
- QEMU 回归：`CANCEL_CHECK=1` / `SMALL_DISK_CHECK=1` 会校验报告包能从 U 盘副本中取出。