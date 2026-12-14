# CR-022：审批凭证 TTL 的设备级证伪（2026-12-15）

本目录是 `CR-022` 的设备证据：证明一次性审批凭证的 TTL 在真实镜像里会到期，
并且“过期被拒绝”在取证上能与“伪造凭证 ID”区分开。

## 目录

| 文件 | 内容 |
| :--- | :--- |
| `guard-ttl27b.log` | 设备上 `shuyuan_guard_test`（uid 2000）的 41 条断言，全部 `ok`；含 `configure_ttl_ret=-4` |
| `baigong-ttl27b.log` | 设备上 `shuyuan_baigong`（uid 0）的 25 条断言，全部 `ok`；含 `baigong_ttl_expired` |
| `summary.txt` | 镜像与 userdata 的字节数与 SHA-256、运行参数、断言计数、关键行 |
| `SHA256SUMS` | 本目录文件的 SHA-256（提交后按 `git show HEAD:<path>` 复核） |

## 怎么复现

1. 构建镜像（WSL，工作树 `/root/oh`）：
   - `wsl/validation/build-approval-ttl.sh`（编译 `jingzhi_service` 与 `shuyuan_status`）
   - `wsl/validation/make-approval-ttl27b.sh`（注入 `system_status_policy26.img` → `system_approval_ttl27b.img`，并从 `userdata_CR15_clean0.img` 重做干净 userdata）
2. 启动（单次上限 285 s）：
   - `wsl/validation/run-verify-generic.sh system_approval_ttl27b.img userdata_ttl27b.img <绝对日志路径> 285`
3. 抽证据：
   - `wsl/validation/collect-approval-ttl.sh`（`debugfs` 读 `/local/tmp/shuyuan_guard.log` 与 `/shuyuan/baigong/result.log`）
   - 注意 `debugfs` 视角下根目录就是 `/data`，路径不要带 `/data` 前缀；路径含空格会静默失败，脚本里均已避免。

## 断言与观测

百工（root）：

```text
[shuyuan-baigong] baigong_ttl_configured=ok ret=0 task=T-...
[shuyuan-baigong] baigong_ttl_issued=ok verdict=2 reason=sensitive file read requires approval
[shuyuan-baigong] baigong_ttl_expired=ok ret=0 v=1 reason=approval expired
[shuyuan-baigong] baigong_ttl_restored=ok ret=0
```

guard（uid 2000）：

```text
[shuyuan-guard] configure_ttl_ret=-4
[shuyuan-guard] configure_ttl_non_root_denied=ok
```

## 边界（不声明）

- TTL 只影响**此后签发**的凭证：改小不会让已批准凭证提前失效，改大不会延长已发出的凭证。
- 过期墓碑上限 256 条；超出后过期凭证会重新退化成 `unknown approval id`（内存有界优先）。
- `ConfigureApprovalTtl` 只认 `uid 0`；root 可把 TTL 调到 1 秒制造审批饥饿——root 本身就是审批人，属既有信任假设。
- 降级伪造（请求头 `file.read` + 实参 `shell.exec`）本轮未扩成矩阵，仍只有 `baigong_disguise_denied` 一项。
- 仍是 QEMU x86_64；未在 3A6000 真机复验。