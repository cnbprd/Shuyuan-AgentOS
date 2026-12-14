# 审计分道：受信证据与非特权洪水物理隔离（CR-017，2026-12-14）

上一轮（CR-016）把日志做成“有界 + 限速”，但上界是所有主体共用一个窗口：非特权进程按
60 条/分钟刷约 45 分钟就能触发轮转，`unlink .1` 会把 root/system 的历史记录一起删掉。
这不是“取证窗口变短”，而是**任何非特权进程都能删掉特权证据**。本轮把审计拆成两条道，
并把限流表“换身份洗配额”的口子堵上。

## 镜像与输入

| 项 | 值 |
| --- | --- |
| `system_audit_lane22.img` | 104,857,600 B，`85ad7118dd0dce07cc08a5174f00c971b4baebffdae31069c2ed3e84fe258f4e`（`system_dispatch_verify15.img` + 10 产物，`qemu-verify-image.sh` `10/10 match`） |
| `userdata_lane22.img`（运行前） | 104,857,600 B，`e040a4c6b9d64f00e9388f2dee2814565c47d0945d51619de5c1cca09cc2d6b2`（由 `userdata_CR15_clean0.img` 重做） |
| 启动 | 285 s，`QEMU_RC=124`（`timeout` 正常收尾）；`Kernel panic` 0、`segfault` 0 |

产物：`libjingzhi_service.z.so` 183,456 B `2948b4cc...`、`shuyuan_status` 99,112 B `2d7ea459...`、
`shuyuan_baigong` 60,264 B `b11e041b...`。

## 设备断言

```text
[shuyuan-baigong] baigong_audit_lane_routed=ok lane=trusted
[shuyuan-baigong] result=PASS                 # 20/20 ok
[shuyuan-guard] flood_allowed=59 first_denied_at=59 unexpected=0
[shuyuan-guard] audit_flood_throttled=ok
[shuyuan-guard] result=PASS                   # 29/29 ok
guard_rc=0
```

9 个服务全部 `exit 0`：`wg3d_smoke` / `demo_test` / `baigong` / `closure_test` / `owner_root` /
`owner_system` / `closure_typed_test` / `approver` / `guard_test`。

## 落盘结果（离线解码两份文件）

| 文件 | 大小 | 记录数 | 洪水记录 | 主体分布 |
| --- | --- | --- | --- | --- |
| `audit.log`（不受信） | 37,640 B | 60（seq 0–59） | **59** | 全部 `uid:2000` |
| `audit.log.trusted`（受信） | 36,402 B | 54（seq 0–53） | **0** | `uid:1000` 31、`baigong` 14、`approver` 5、`legacy.audit` 2、`A-1001` 1 |

这是这轮唯一真正重要的数字：**uid 2000 的 59 条洪水一条都没进受信文件**。上一轮同一场洪水
会和 root 的记录混在同一个 4 MiB 窗口里，能把它们轮转掉。

`/shuyuan/jingzhi/` 目录只有这两份文件（各 `0600`、uid/gid 1000），没有 `.1` —— 4 MiB 上限
在 60 条记录下不该触发，这个“没有”也是断言。

## 文件

| 文件 | 说明 |
| --- | --- |
| `qemu-lane22.log` | 串口全量日志（156,172 B），`QEMU_RC=124` 收尾 |
| `guard-lane22.log` | 设备内 `/data/local/tmp/shuyuan_guard.log`，29 项 `=ok`、末行 `guard_rc=0` |
| `baigong-result.log` | 设备内 `/shuyuan/baigong/result.log`，20 项 `=ok`、`result=PASS` |
| `audit-untrusted-60lines.log` | `/shuyuan/jingzhi/audit.log` 原文（14 字段/行，十六进制） |
| `audit-trusted-54lines.log` | `/shuyuan/jingzhi/audit.log.trusted` 原文（同格式） |
| `SHA256SUMS` | 上述日志的校验和 |

## 明确不声明

- **只有两条道，不是每主体一条**：所有非特权 uid 仍共用不受信道，一个 uid 仍能淹没**其他非特权**
  主体（如另一个 app）的证据，只是再也碰不到 root/system。
- 受信文件仍可被 root 改写：无 WORM、无签名、无外部锚定，root 可整链重算重写。
- 空文件与“文件被删”仍不可区分（都按全新设备处理）；受信道为空是常态。
- 轮转仍未在设备触发（4 MiB 需 6000+ 条，60 条/分钟要跑一小时以上，单次 QEMU 300 s 内不可达），
  轮转只有 host 证据。
- 磁盘上界从 8 MiB 变成 16 MiB（两道各 4 MiB × 当前段 + 历史段），这是隔离的代价。
- 仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。