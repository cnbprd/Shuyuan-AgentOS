# CR-020 证据：审计第三道（root 与 system 拆开）

日期：2026-12-14（北京时间）
范围：`Shuyuan AgentOS` A 主线 · 知止（9905）审计落盘
结论一句话：**system（uid 1000）进程刷满日志触发轮转，不再能删掉 root（uid 0）的审计证据。**

## 1. 缺陷

CR-017 把审计分成“受信 / 不受信”两条道，但受信道 `<path>.trusted` 是 `uid 0` 与 `uid 1000`
**共用**的，而限流（60 条/60 秒/uid）只作用于不受信道。于是一个 system 进程：

1. 不需要 root、不需要审批，循环调 `IJingzhiService::Audit`；
2. 写满 4 MiB → `AuditLog::Rotate()` → `unlink .1`；
3. root 的审批记录随历史段一起消失。

判责的两端（root 批准 / system 申请）住在同一个能被其中一方覆盖的窗口里。

## 2. 改动

| uid | 道 | 文件 | 限流 |
| --- | --- | --- | --- |
| 0 | `ROOT` | `audit.log.root` | 不限 |
| 1000 | `SYSTEM` | `audit.log.trusted` | 不限 |
| 其余 | `UNTRUSTED` | `audit.log` | 60 条/60 秒/uid |

三道各持独立 `AuditChain` + `AuditLog`，各自回放、轮转、校验；`AuditRecordCount()` 三道求和，
新增 `RootAuditRecordCount()`；`VerifyAudit` 逐道校验（reason 前缀 `untrusted lane:` /
`system lane:` / `root lane:`）；`AuditTail` 合并三道，`lane` ∈ `untrusted/system/root`；
`ConfigureAuditLogMaxBytes` 同时设置三道。IPC 接口零改动。

## 3. 构建产物

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `out/.../shuyuan/jingzhi/libjingzhi_service.z.so` | 184,808 B | `ebe8d52714e4d483679f3b7f831f62e5410a5187b6e7160da370ed5ed92ed517` |
| `out/.../shuyuan/shuyuan_status/shuyuan_baigong` | 60,192 B | `b567e7d60f5bd16dec9a2c8db0e76960f5228c6a44f5c4931d4d539013760921` |
| `out/.../shuyuan/shuyuan_status/shuyuan_status` | 101,464 B | `8c498932af5a1da264aaf206a1d7e9e7c8294f85cd5faaaa13a27e36b057be34`（未变） |

## 4. 镜像

| 镜像 | 大小 | SHA-256 |
| --- | --- | --- |
| `system_audit_root25.img`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`） | 104,857,600 B | `707483e329f23affc3851793d477a679bd8f3b982ae18e7981ced363c0fc86b1` |
| `userdata_root25.img`（运行前，经 `qemu-clean-userdata.sh`） | 104,857,600 B | `39e53f12d16436321e8a09c245caca1b5e1f92262a413b52f0408d3421692706` |

启动参数：`-machine q35 -smp 4 -m 2048 -nographic -no-reboot`，单次 285 s，`QEMU_RC=124`（正常超时收尾），
`Kernel panic` 0、`segfault` 0。boot2 使用 boot1 结束后的 userdata 副本（副本在启动前未单独记录哈希）。

## 5. 结果

| 启动 | guard | 百工 | `audit.log` | `.trusted` | `.root` |
| --- | --- | --- | --- | --- | --- |
| boot1（干净 userdata） | 35/35 `ok`，`guard_rc=0` | 20/20 `ok`，`baigong_audit_lane_routed=ok lane=root` | 60 条 | 33 条 | 21 条 |
| boot2（boot1 userdata 副本） | 35/35 `ok` | 20/20 `ok` | 120 条 | 48 条 | 42 条 |

boot2 是**回放**证据：三道都已有非空历史，任一道解析/验链失败都会把桥置 `auditFaulty_`，
此后所有授权 `DENY`，guard 不可能全绿。三文件行数各自翻倍，说明三道都完成“读回来 → 验链 → 继续追加”。

单次启动的主体分布（第 4 字段，hex 解码）：

- root 道：`baigong` 14、`approver` 5、`uid:0` 1、`legacy.audit` 1
- system 道：`uid:1000` 31、`A-1001` 1、`legacy.audit` 1
- 不受信道：`legacy.audit` 60（guard 洪水与探针）

纯净性断言（`lane-purity-boot1.txt` / `lane-purity-boot2.txt`，各 11 项 `PASS`）：

- root 道 0 条 `uid:1000`、0 条 `uid:2000`；
- system 道 0 条 `baigong` / `approver` / `uid:0`；
- 不受信道 0 条受信记录。

## 6. host 测试

```
[security-test] result=PASS total=175 failed=0
[lingtai-capacity] result=PASS total=24 failed=0
[wal-fault-test] ... result=PASS checks=9 failed=0
```

新增 `TestRootAuditLane` 30 项，其中最关键的一项是：system 道洪水 20 条后，
**root 文件字节数完全不变**；轮转用例里 system 刷到轮转只产生 `.trusted.1`，
`.root` 不变且无 `.root.1`。

## 7. 明确不声明（本轮实测确认的残余风险）

- **分道是服务层逻辑分道，不是文件权限隔离**。`audit-dir-modes.txt` 显示三道文件均为
  `0600 uid 1000 gid 1000`、目录 `0700`。一个以 1000 运行的进程可以不经过知止，
  直接打开并改写/删除 `audit.log.root`。要真正防住需要 SELinux 标签，或让 root 道由 root 侧单独写入。
- 受信两道不限流：root/system 可以把自己的历史轮转掉（自伤），只是不再波及对方。
- 磁盘上界由 16 MiB 变为 **24 MiB**（三道 × 4 MiB 当前段 + 4 MiB 历史段）。
- 仍按**身份类别**分道，不是每主体一条流：所有以 1000 运行的 SA 共用 system 道。
- 百工以 root 运行，14 条记录落在 root 道；要让它进 system 道需把百工改成以 1000 运行（本轮未做）。
- 轮转的“隔离”只在 host 用例触发；设备侧 4 MiB 需 6000+ 条，单次 300 s 内不可达。
- 仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。

## 8. 文件清单

| 文件 | 内容 |
| --- | --- |
| `guard-boot1.log` / `guard-boot2.log` | 设备侧 35 项守卫断言（含 `guard_rc`） |
| `baigong-boot1.log` / `baigong-boot2.log` | 百工 20 项断言 + 审计尾读 |
| `audit-untrusted-boot1.log` / `audit-system-boot1.log` / `audit-root-boot1.log` | boot1 三道落盘原文（hex 字段） |
| `audit-dir-modes.txt` | 三道文件的大小/属主/权限（残余风险证据） |
| `lane-purity-boot1.txt` / `lane-purity-boot2.txt` | 三道纯净性 11 项断言 |
| `lane-counts.txt` | 两次启动的三道行数 |
| `qemu-boot1-tail.txt` / `qemu-boot2-tail.txt` | 串口日志尾部与 panic/segfault 计数 |
| `SHA256SUMS` | 上述文件校验和 |

校验：`cd evidence/2026-12-14-audit-root-lane && sha256sum -c SHA256SUMS`。