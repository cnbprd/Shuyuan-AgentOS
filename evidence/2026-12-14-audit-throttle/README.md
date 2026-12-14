# 审计限流 + 有界日志 + 跨轮转校验（CR-016，2026-12-14）

这轮要证的不是“加了一个 if”，而是三件可被利用的缺口同时被堵住：

1. **写不爆**：任何 uid 都能 `Audit`，此前 `AuditLog` 没有总量上限 → 写满 userdata → `fdatasync` 失败 →
   `auditFaulty_` → 四个授权入口全 `DENY`（治理面被普通进程拖瘫）。
2. **限得住**：即使不写满，高频噪声也能把真实证据挤出窗口；需要按 uid 的确定性配额。
3. **轮转不换链**：一旦分段落盘，`seq` 与 `prevHash` 必须在段间衔接，否则“轮转”就等于“换一条新链”，
   磁盘上断链而内存里看不出来。

## 镜像与输入

| 项 | 值 |
| --- | --- |
| `system_audit_throttle21.img` | 104,857,600 B，`eec8b7548bb1cafa22514fd947f5f294078efd3d09a413dd4ac5cbebfb8e7379`（`system_dispatch_verify15.img` + **10 产物**；`qemu-verify-image.sh` `10/10 match`） |
| `userdata_throttle21.img`（运行前） | 104,857,600 B，`3306794e740e3a5bd375a64a0bdee71b89a8956e1e57ed41992a1ee04c108c26`（由 `userdata_CR15_clean0.img` 重做，绝不复用上一轮） |
| 启动 | 单次 285 s，`QEMU_RC=124`（`timeout` 正常收尾），`Kernel panic` 0 次、`segfault` 0 次 |

本轮注入的 10 个产物里，第 10 个是**新补的** `shuyuan_closure_client`（17,960 B，
`11696b0a990a11179ad57c76916dc669cc5dc4a551ed9afe5fbd8e95334aaa4b`）。此前它一直不在清单里，
设备由 `shuyuan_closure_delay.sh` `exec /system/bin/shuyuan_closure_client` 起，所以镜像里跑的
是 2026-12-10 的旧二进制——源码改了也看不到变化。这类问题 `qemu-verify-image.sh` 查不出来
（清单本身就漏了），只能靠“设备行为与源码不一致”反推。

其余产物：`libjingzhi_service.z.so` 171,224 B `00912b88...`、`libjingzhi_interfaces.z.so` 26,184 B
`1b351222...`、`liblingtai_service.z.so` 59,152 B `f92c9b95...`、`libheming_service.z.so` 58,520 B
`01d85040...`、`shuyuan_status` 99,112 B `8f50fac3...`、`shuyuan_baigong` 59,664 B `34b49354...`、
`shuyuan_closure_typed_client` 30,224 B `249853de...`。

## 设备结论（关键三行）

```text
[shuyuan-guard] flood_allowed=59 first_denied_at=59 unexpected=0
[shuyuan-guard] audit_flood_throttled=ok
[shuyuan-guard] result=PASS
guard_rc=0
```

`59 + 1`（前一条 `[shuyuan-guard] plain_audit_ret=0`）正好 60 条配额，第 61 条即 `SHUYUAN_ERR_PERMISSION_DENIED(-4)`。
这是**确定性的第 N 条**，不是随机丢包：`unexpected=0` 说明没有任何一条返回第三种错误码。

## 全服务退出码

| 服务 | 退出码 |
| --- | --- |
| `shuyuan_wg3d_smoke` / `shuyuan_demo_test` / `shuyuan_owner_root` / `shuyuan_closure_test` | `0` / `0` / `0` / `0` |
| `shuyuan_owner_system` / `shuyuan_baigong` / `shuyuan_closure_typed_test` | `0` / `0` / `0` |
| `shuyuan_approver` / `shuyuan_guard_test` | `0` / `0` |

上一轮 `guard_test` 无退出码、`closure_test exit 12` 都是启动竞态（不是安全回归）：guard 单次读
`/data/shuyuan_demo_task.txt`，demo 慢一点就回退写死的 `T-2001`，再空等 120 s 被 `timeout` 杀掉；
closure 在 samgr 还没注册好时 `GetRemote` 返回 null。本轮分别改为 `WaitTaskIdFromFile(90)` 与
60 s `waitRemote` 重试，两者都拿到干净 `exit 0`。

## 日志有界（`/shuyuan/jingzhi/`）

```text
audit.log   74,204 B   114 行   seq 30–113（干净 userdata，seq 从 30 起是因为本轮启动更早、
                                 前 30 条来自 demo/approver/owner 等前置服务）
无 audit.log.1
```

没有 `.1` 是**预期**：80 条探针 + 其余服务共 114 条、74 KB，远达不到 4 MiB 阈值，轮转不该触发。
反过来说，若这里出现了 `.1`，才说明上限配置被改错。

## 文件

| 文件 | 说明 |
| --- | --- |
| `qemu-throttle21.log` | 串口全量日志（154,751 B），`QEMU_RC=124` 收尾 |
| `guard-throttle21.log` | 设备内 `/data/local/tmp/shuyuan_guard.log` 原文（`debugfs -R "cat"` 取出），末行 `guard_rc=0` |
| `baigong-result.log` | 设备内 `/shuyuan/baigong/result.log` 原文，`result=PASS`、`failed=0` |
| `audit-114lines.log` | 设备内 `/shuyuan/jingzhi/audit.log` 原文；14 字段/行，`\t` 分隔、每字段十六进制 |
| `SHA256SUMS` | 上述四个日志的校验和（`sha256sum -c` 可直接验证） |

## 明确不声明

- **轮转未在设备上触发**：4 MiB 需 6000+ 条记录，60 条/分钟要跑一个多小时，单次 QEMU 300 s 上限内
  做不到。轮转与跨段校验只有 host 测试证据（`TestAuditRotation` 15 项）。
- **不声明“不可稀释”**：限流只把速度降到 60 条/分钟，非特权仍可在约 45 分钟内挤掉 4 MiB 窗口
  （按 650 B/条估算）。根治要“每主体独立审计流 + 配额隔离”，本轮未做。
- **轮转后取证窗口变短**：只保留一个历史段，历史只剩“边界段末条 + 当前段”，这是有意的有界策略，
  不是无损归档。
- 仍无签名、无 WORM、无外部锚定；仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。