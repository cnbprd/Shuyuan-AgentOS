# 代理注册表：属主、长度与条数配额（CR-019，2026-12-14）

任务表上界（CR-018）修完，同一个灵台服务里的 `agentRegistry_` 仍是：

```cpp
agentRegistry_[agentId] = name + ":" + capabilities;   // 属主/条数/长度全无
```

`capabilities` 由调用方控制且无长度上界；条数没有上界；`UnregisterAgent(agentId)` 不校验属主。
任意 uid 可以用超长能力串或海量注册吃光内存，也能把别人的代理从路由表里摘掉。

## 镜像与输入

| 项 | 值 |
| --- | --- |
| `system_task_agent24.img` | 104,857,600 B，`5c29399d49499e0f2859ab4a562b64e0f969dd230bed36d9c21e8b149b5a4e54`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`） |
| `userdata_agent24.img`（运行前） | 104,857,600 B，`e34447ccf7fac05c6a705c310e271ed73e5b365322f4be4b4d8c1d9e758c6564` |
| 启动 | 285 s，`QEMU_RC=124`；`Kernel panic` 0、`segfault` 0 |

产物：`liblingtai_service.z.so` 61,920 B `f0d8671a...`、`shuyuan_status` 101,464 B `8c498932...`。

## 设备断言

```text
[shuyuan-guard] agent_oversize_ret=-3
[shuyuan-guard] agent_oversized_capabilities_rejected=ok
[shuyuan-guard] agent_long_name_ret=-3
[shuyuan-guard] agent_oversized_name_rejected=ok
[shuyuan-guard] agent_quota_allowed=16 denied_at=16 unexpected=0
[shuyuan-guard] agent_owner_quota_denied=ok
[shuyuan-guard] agent_cross_owner_ret=-4
[shuyuan-guard] agent_cross_owner_delete_denied=ok
[shuyuan-guard] result=PASS          # 35/35 ok
guard_rc=0
[shuyuan-baigong] result=PASS        # 20/20 ok
```

`agent_cross_owner_ret=-4` 的对象是 `A-1001`：demo 是设备上第一个注册者，guard（uid 2000）不是属主，
所以被拒。这条断言同时反证了“demo 的注册确实在 guard 之前发生”——如果 `A-1001` 不存在会得到 `-2`，
测试会失败而不是误判通过。

## 文件

| 文件 | 说明 |
| --- | --- |
| `qemu-agent24.log` | 串口全量日志，`QEMU_RC=124` 收尾 |
| `guard-agent24.log` | 设备内 guard 日志，35 项 `=ok`、`result=PASS`、末行 `guard_rc=0` |
| `baigong-result.log` | 设备内 `/shuyuan/baigong/result.log`，20 项 `=ok`、`result=PASS` |
| `SHA256SUMS` | 上述日志的校验和 |

## 明确不声明

- **注册表没有淘汰**：256 条打满后只能靠注销腾位；没有 LRU、没有 TTL。正常应用若真需要 >16 个代理会被拒。
- **不限注册频率**：一个属主能在 16 条内反复注册/注销，制造锁竞争与 HiLog 噪声，但内存不增长。
- **注销不回滚在途任务**：删掉仍有任务引用的代理不会改变任务状态。
- **注册/注销不进审计链**：知止只记录治理决策，这两件事只有 HiLog，“谁摘掉了哪个代理”不是可验证证据。
- 仍是 QEMU x86_64，未上 3A6000 真机、无 SELinux enforcing。