# CR-025：令终入参上界（input bounds）设备验收

日期：2026-12-15
范围：`LingzhongService` 的 `AttachTask` / `AttachTaskWithApproval` / `FinishTask` /
`FinishTaskWithApproval` / `AcquireResource` / `ReleaseResource` 六个入口，对
`taskId`、`resultSummary`、`resourceId` 做长度与空值上界；判决先于属主校验。

## 1. 为什么修

CR-024 把令终从 `system(1000)` 提到 `root`，但服务接受并持久化的字符串没有上界：

- `FinishTask.resultSummary` 原样写入 `TaskRecord.evidence` 与 append-only WAL；
- `resourceId` 直接作为租约表的键；
- `taskId` 进入 HiLog 与 WAL 字段。

任意应用可用一条超长 result 撑大令终常驻内存与 WAL，重启回放再吃一遍。root 身份
放大了影响面：原来 system 能做的事，现在 root 服务都替它做。

## 2. 判决规则（纯函数，host 可测）

`lingzhong/services/include/lingzhong_input_policy.h`：

| 字段 | 上界 | 空值 |
| --- | --- | --- |
| `taskId` | 128 B | 拒绝 |
| `resultSummary` | 64 KiB | 允许（收口可以没有摘要） |
| `resourceId` | 64 B | 拒绝 |

三态：`ALLOW` / `DENY_EMPTY` / `DENY_TOO_LONG`；服务层统一映射 `-3`
（`SHUYUAN_ERR_INVALID_PARAM`）。校验放在属主/存在性检查之前，空值与超长都不会
泄露“任务是否存在”。

## 3. 主机测试

`lingzhong/closure/tests/input_policy_test.cpp`：16 项边界用例，覆盖空串、恰好等于
上界、上界 +1、超长 UTF-8/二进制内容。

```
[lingzhong-input] result=PASS total=16 failed=0
```

已接入 `lingzhong/closure/tests/run_host_tests.sh`。

## 4. 设备证据

镜像：`system_input_bounds30.img`
- 大小 104,857,600 B
- SHA-256 `471a395120c6819e02dd5b3e98637b6264c3cbd96c030f69ac732c3635d53ba2`
- 注入校验：`image verification OK (14/14 match)`

userdata：`userdata_input_bounds30.img`
- 跑前 SHA-256 `a3603a9e390f2122f8a6deb1c427217dbb598187e19ae0e5d81009c8f4234e84`
- 跑后 SHA-256 `d9081b201228b8dd98506e28da009c2aa80129e819a09491d22a662e294a0ba8`

QEMU：`timeout 285s`，`QEMU_RC=124`（正常超时杀进程），启动日志无 panic / segfault。

### 4.1 guard（uid 2000，属主自测）

```
resource_id_oversize_ret=-3 units=-1
resource_id_oversize_denied=ok
result=PASS
guard_rc=0
```

50/50 通过。资源 ID 65 B 在属主自测路径上也被拒，说明拒绝来自入参上界，而不是
权限层或任务不存在。

### 4.2 百工（uid 0，root 侧收口）

```
baigong_result_oversize_denied=ok ret=-3
result=PASS
```

26/26 通过。超长 result（64 KiB + 1）在**尚未收口**的任务上被拒，且
`finalState` 为空：失败发生在写账本之前，没有把任务提前推进到终态，后续审批负向
仍按原顺序执行。

## 5. 本轮踩到的两个真问题（均已修）

1. **令终库从未进过注入清单**：`scripts/qemu-inject-shuyuan.sh` 原来只注入灵台/
   和鸣/知止/工具/cfg，没有 `liblingzhong_service.z.so`。设备一直跑基版里的旧
   服务，源码改了也看不到效果。本轮把令终服务库与接口库补进注入与校验清单，
   产物从 12 项增至 14 项。
2. **userdata 清理漏了 CR-024 新增的标记**：`/local/tmp/shuyuan_guard_task.txt`
   与 `/shuyuan_demo_close_probe.txt` 未清理，复用时会读到上一轮的任务 ID，demo
   直接拿旧 ID 去关任务，得到 `-2` 而不是 `-4`。已把两个文件加入
   `scripts/qemu-clean-userdata.sh`。

这两条都属于“测试基础设施说谎”，比业务代码 bug 更危险：如果不修，后续任何
CR-026+ 的设备结论都不可信。

## 6. 文件

- `guard-input-bounds30.log`：设备 guard 原始日志（hex 字段，`\t` 分隔）
- `baigong-input-bounds30.log`：设备百工原始日志
- `host-input-policy.log`：host 16 项边界用例输出
- `qemu-boot-input-bounds30.log`：QEMU 启动与内核日志
- `SHA256SUMS`：以上文件哈希