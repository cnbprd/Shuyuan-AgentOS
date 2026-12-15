# CR-026：资源租约的单位数、条数与溢出上界

日期：2026-12-15
范围：`ResourceLedger::Acquire` 的准入判定，以及 `AcquireResource` IPC 的负向可证伪。

## 1. 为什么修

CR-025 只卡了 `resourceId` 的**长度**，没卡**数量**与**单位数**：

- `units` 只校验 `> 0`，一次 `INT64_MAX` 就能把资源池“借空”；
- 同一任务不断换 `resourceId`，租约表可无界增长；
- 跨任务累加没有全局条数上界；
- 旧 `AcquireLocked` 先 `leases_[taskId][resourceId]` 再判溢出，失败的申请会留下空节点，既涨内存又占配额。

## 2. 判决规则（`shuyuan_resource_policy.h`）

| 约束 | 上界 | 失败码 |
| :--- | :--- | :--- |
| 单次 units | 1,000,000 | `-3` |
| 单条租约累计 units | 1,000,000 | `-6` |
| 单任务租约条数 | 32 | `-6` |
| 全局租约条数 | 4096 | `-6` |
| int64 累加溢出 | `INT64_MAX` | `-6` |

顺序：非正数 → 单次超限 → 溢出 → 累计超限 → 单任务配额 → 全局配额 → 插入节点。
**判决在插入任何 map 节点之前**，失败的申请不留空租约。

## 3. 主机测试

`closure/tests/resource_policy_test.cpp`：纯函数 17 项 + 账本 13 项，共 30 项。

```
[resource-policy] result=PASS total=30 failed=0
```

账本侧覆盖：

- 超限/零值申请后 `Size()==0`（无幽灵节点）；
- 32 条允许、第 33 条 `-6`；
- 已有键追加到 1,000,000 允许，再多 1 单位 `-6`；
- 全局填满 4096 后第 4097 条 `-6`，释放一条后可再申请。

## 4. 设备证据

镜像：`system_resource_quota31.img`
- 104,857,600 B
- SHA-256 `7598978bc6ae325bdfaad2b868aa65dce2f558b8e9ae334a68f5f236075451e1`
- 注入校验：`14/14 match`

userdata：`userdata_resource_quota31.img`
- 跑前 `99462cd4d26afebbfdb761818edb7e26390a6b7e04998d82e71e794e75fd5260`
- 跑后 `3bdf93c0fb4ad47f13568afc0075a7de6618147fa33cae9bae53a6df1ef41a13`

QEMU：285 s、`QEMU_RC=124`、panic 0 / segfault 0。

### 4.1 百工（root，资源接口）

```
baigong_units_oversize_denied=ok ret=-3
baigong_task_lease_quota_denied=ok ret=-6 at=32
result=PASS
```

28/28 通过。`at=32` 同时证明两件事：配额从第 33 条开始拒绝；前一条超限申请**没有留下空节点**，否则会在 31 就拒绝。

### 4.2 guard（uid 2000）

50/50 `ok`、`guard_rc=0`，无回归。

## 5. 构建侧记录

- `AcquireResource` 在 `ILingzhongClosure` 上，`ILingzhongService` 没有这个成员。百工用 `LingzhongClosureProxy closure(g_layers.lingzhong->AsObject())` 调资源接口。
- 改 `BUILD.gn` 触发 GN 重生成，`toolchain.ninja` 又出现自指
  `permission_definition_check.stamp` 边（CR-014 已记录）。删除该行后构建通过。

## 6. 文件

- `guard-resource-quota31.log`：设备 guard 原始日志
- `baigong-resource-quota31.log`：设备百工原始日志
- `host-resource-policy.log`：host 30 项输出
- `qemu-boot-resource-quota31.log`：QEMU 启动日志
- `SHA256SUMS`：以上文件哈希