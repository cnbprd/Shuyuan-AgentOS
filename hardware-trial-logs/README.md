# hardware-trial-logs（真机试跑整份抓取日志库）

本目录存放 `scripts/installer/hw-trial-capture.py` 在真机试跑时抓取的**整份日志**，每个运行一个目录，目录内文件原样保留、不编辑、不裁剪，供后续问题分析。

## 目录结构

```
hardware-trial-logs/
  <run-id>/                 # 例：hw-trial-20261219-213000 或 hw-trial-...-2
    serial.raw.log          # 串口原始字节（最高证据优先级）
    serial.log              # 带 [+秒] 时间戳、去 ANSI 后的文本
    timeline.json           # 里程碑 / 错误 / 告警 / 可疑行前 60（总数 suspects_total）/ AVC 前 40（总数 avc_denied_total）/ verify 原文
    summary.json            # 判定、必查清单、写入/读回、挂载、耗时、真实计数 counts
    capture-meta.json       # 主机、Python、git commit、串口、镜像大小/SHA-256、起止时间
    report.md               # 中文报告
```

`.gitignore` 全局 `*.log` 会吞掉 `serial.raw.log` / `serial.log`，已用 `!hardware-trial-logs/*/serial.raw.log` 与 `!hardware-trial-logs/*/serial.log` 反排除；上传函数会逐个断言 6 个文件确实进了暂存区。

## 自动上传规则

- `hw-trial-capture.py` 的 **live 模式默认开启**仓库上传：抓取结束后只把白名单 6 份常规文件复制到本地 `release/hardware-trial/<run-id>/` 对应本目录（目录名冲突时自动加 `-2`、`-3`…），`git add` 后只提交该目录并 `git push origin <branch>`，终端打印 `SY_LOG_UPLOADED backend=repo dir=hardware-trial-logs/<run-id> commit=... branch=... bytes=... pushed=true`。抓取目录里额外夹带的文件/子目录不会上传；必需文件为符号链接、硬链接（link count > 1）或非普通文件时拒绝上传，本地证据仍保留。
- 串口读取异常（USB 转串口掉线/被拔）时仍会收尾：`capture-meta.json` 记录 `stop_reason="serial_error"` 与异常文本，已采集的 6 份日志照常生成并尝试上传。
- 关闭上传：live 模式加 `--no-repo-upload`（本地留档/烟测）。
- `--replay` 默认**不**上传仓库，避免 QEMU/离线回放污染真机证据；需要时可显式加 `--upload-repo`。
- 自测时 `SY_LOG_NO_PUSH=1` 只提交不推送。
- 上传失败（非 git 仓库、文件超 50 MiB、`git add`/commit/push 失败）不会删除本地证据，也不会改变抓取判定的退出码；终端打印 `[repo-upload] 上传仓库失败：...`。
- 仓库内目录可用 `--repo-log-dir` 覆盖（必须是仓库内相对路径，默认 `hardware-trial-logs`；绝对路径 `/...`、`\...`、Windows 盘符 `C:\...`、空串与含 `..` 的路径会被拒绝，不创建目录也不提交）；`--repo-root` 仅供测试/特殊布局。
- 已抓取但未上传成功的本地目录可补传：`python scripts/installer/hw-trial-capture.py --upload-existing release/hardware-trial/<run-id>`（成功退出码 0，失败 3；`SY_LOG_NO_PUSH=1` 只提交不推送）。

## 规则

1. **原样保留**：6 份文件不编辑、不裁剪、不美化；与本地 `release/hardware-trial/<run-id>/` 内容一致。
2. **计数口径**：`summary.json.counts` 与 `timeline.json` 的 `suspects_total`/`avc_denied_total` 是真实总数；`timeline.json.suspects`（前 60）与 `timeline.json.avc_denied`（前 40）以及 `report.md` 的摘录只是截断样本，完整原文以 `serial.log`/`serial.raw.log` 为准。
3. **一跑一目录**：同 `run-id` 重复时自动后缀，不覆盖旧证据。
4. **脱敏**：串口日志可能含磁盘序列号、UUID、MAC 地址等；本仓库为私有仓库可原样提交，对外发布前必须脱敏。
5. **体积**：单次整份日志上限 50 MiB（`REPO_LOG_MAX_BYTES`）；超限时上传失败并保留本地目录，可手工处理后另存。
6. **与 install-logs 区分**：`install-logs/` 只收安装器失败四件套（`meta.txt`/`install.log`/`dmesg.txt`/`probe.txt`）；本目录收全流程串口抓取 6 件套，互不替代。
7. **边界**：`mode=replay` 的目录时间轴是合成序号，不能当硬件耗时或硬件通过证据；真机证据看 `mode=live` 目录的 `serial.raw.log`。
8. **报告写入失败**：最终写报告文件遇 ENOSPC/权限失败时，工具会回滚本次半成品报告文件（D677）；replay 清理运行目录并 exit 3，live 仅保留 `serial.raw.log`/`serial.log` 并 exit 3（不自动上传，因缺少 4 份报告也无法用 `--upload-existing` 补传），需恢复磁盘空间后重新运行抓取。