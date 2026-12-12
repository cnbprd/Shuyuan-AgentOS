# 枢元智能体操作系统（Shuyuan AgentOS）白皮书

> 对外开源叙事稿见 [`WHITEPAPER-OPENSOURCE.md`](WHITEPAPER-OPENSOURCE.md)；本文件是工程验证稿，测试证据与未闭环边界以此为准。
>
> 版本：`0.2-draft`  
> 日期：2026-12-10  
> 状态：工程验证稿，不是产品发布稿  
> 范围：说明枢元 OS 的问题定义、架构原则、闭环工程约束、当前实现与验证边界。所有“已完成”均以仓库代码和 QEMU/主机测试证据为准；未实现项不写成已完成。

## 摘要

枢元 OS 的目标不是再做一个“会聊天的应用”，而是把智能体调度做成操作系统底座能力：意图进入系统后，有明确的承接者、执行者、审批者、验收者和收口者；任何动作都不能发出去没有回音。

系统采用 OpenHarmony 部件化架构，以五个自定义 SystemAbility 构成“朝廷架构”：

- 灵台 9901：调度中枢；
- 监观 9902：感知层；
- 和鸣 9903：协作机制；
- 令终 9904：任务闭环；
- 敬止 9905：治理与审批。

第一版把推理循环放在独立 Agent 运行时，不塞进 SA。SA 负责路由、注册、编排、治理和收口，解决“智能如何被可靠地组织”，而不是“模型如何思考”。

本稿的核心结论是：**Agent OS 的难点不在模型能力，而在动作闭环。** 没有唯一任务账本、没有终态、没有超时、没有资源回执、没有审计，系统就只是演示；只有每个动作都能被追踪、收口和追责，才称得上底座。

## 1. 问题定义：Agent 系统的“断头路”

传统 Agent 应用常见五类断头路：

1. 用户下达任务后，应用崩溃或模型卡死，任务永远停在“处理中”；
2. 任务被转交给子 Agent 或工具，子任务失败，主任务不知道；
3. 高风险动作弹了审批框，但审批结果没有回执，执行进程继续裸奔；
4. 远端节点接了任务但不回传结果，算力被僵尸任务占住；
5. 进程被杀后，内存、显存、文件句柄、端口没有回收，系统越跑越慢。

这些问题的共同点不是“模型不够聪明”，而是**动作没有生命周期**。枢元 OS 把这类问题统一收敛为一条工程定律：无闭环，不动作。

## 2. 第一性原理：组织智能，而不是自身推理

枢元 OS 的第一性原理是“可靠地组织智能”：

- 系统自身不承担 ReAct 推理循环；
- 系统负责把意图变成任务，把任务交给合适的 Agent/Skill；
- 系统负责边界、审批、超时、重试、死信、资源回收和审计；
- 推理运行时可以替换，底座契约不能随模型变化。

这条边界避免把“模型能力”和“系统可靠性”混为一谈。模型可以失败，系统不能失忆；模型可以超时，任务不能悬空。

## 3. 朝廷架构：五层 SA 的职责

| 层 | 工程标识 | SA ID | 职责 | 不做什么 |
| :--- | :--- | :--- | :--- | :--- |
| 灵台 | `lingtai` | 9901 | 意图路由、Agent 注册发现、任务调度、状态视图 | 不执行具体 Skill，不替 Agent 推理 |
| 监观 | `jianguan` | 9902 | 环境与任务状态感知、快照供给 | 不做调度决策 |
| 和鸣 | `heming` | 9903 | 多 Agent、多 Skill 协同编排 | 不做安全审批 |
| 令终 | `lingzhong` | 9904 | 唯一任务账本、状态机收口、终态证据、资源回执 | 不规划任务 |
| 敬止 | `jingzhi` | 9905 | 权限边界、动作审批、审计 | 不执行业务动作 |

依赖方向保持单向：维岳/载阳提供底座与启动，灵台做调度，监观供数，和鸣编排，令终收口，敬止横切所有执行出口。

## 4. 系统工程第一定律：无闭环，不动作

> **“无闭环，不动作”（No Action Without Closure）**  
> 在枢元 OS 中，任何由用户、大模型或系统内部发出的指令，必须遵循“发令—执行—反馈—审计”的完整生命周期。

这条定律不是口号，而是五条可验收的闭环链路。

### 4.1 业务流闭环：简书生命周期

任何意图必须生成带唯一 ID 的任务，经历明确状态：

```text
CREATED -> ADMITTED -> PLANNING -> AWAITING_APPROVAL
        -> EXECUTING -> VERIFYING -> SUCCEEDED
```

失败与收敛分支：

```text
FAILED / REJECTED / CANCELLED / EXPIRED / DEAD_LETTERED / UNKNOWN
```

硬约束：

- 终态唯一且不可覆盖；重复写同一终态幂等，写不同终态冲突；
- `UNKNOWN` 不是终态，必须带 `reconcileDeadlineEpoch`，超时后由对账器收口；
- 每次状态转移带 `expectedVersion` 做 CAS，禁止旧版本覆盖新状态；
- 任务终态必须能通过 `GetTaskFinalState` / `GetTaskResult` 查询；
- 任务生命周期必须落 WAL，崩溃恢复从账本重放，不靠内存猜测。

### 4.2 安全审批闭环：知止的零信任

高风险动作不能“默认放行”，也不能“批了不管”：

1. 知止拦截动作，登记待审批记录；
2. 审批令牌绑定请求摘要、主体、策略、过期时间和 nonce；
3. 用户批准或拒绝后，向执行进程发送明确指令；
4. 无论批准还是拒绝，审批结果、发起者、底层接口调用都必须写入审计；
5. 审批消费必须幂等、防重放，不能永久停在 `PENDING`。

当前仓库只完成 P0 安全核心与 `PreAuthorize` 放行路径，审批持久化、审批消费 IPC、执行回执和 WORM 审计仍未完成，不能宣称“审批已闭环”。

### 4.3 执行流闭环：百工的死信处理

发给百工（执行进程）的指令不能石沉大海：

- 每个 Skill 调用或百工进程分配最大存活时间（TTL）；
- 超时先取消、再优雅终止、最后强制杀，杀完回收资源；
- 消息总线保证至少一次送达；没有 ACK 就重试，重试失败进入死信；
- 死信记录原因、attempt、首次/最后出现时间、payload 摘要；
- 死信不是垃圾桶，必须能被令终接管、重放或补偿。

当前仓库已有 TTL 扫描、`DEAD_LETTERED` 终态和列表查询，但还没有可重放死信队列与 attempt 记录。

### 4.4 分布式协同闭环：太仓算力网络

跨设备调度必须双向确认：

- 调鼎把任务切片发给远端，远端回传“已接单”；没有接单就重新分配；
- 远端计算完成，回传带哈希签名的结果；和鸣校验完整性，不通过则退回重算；
- 本地和远端的内存、显存必须双向确认释放，防止僵尸任务占满算力池。

当前仓库的和鸣仍是本地协作编排，没有远端租约、fencing、结果签名和僵尸任务清退。

### 4.5 资源管理闭环：造梁的防泄漏

资源账本必须可查、可回收、可追责：

- 借还账本记录 `taskId + resourceId + units + acquiredAt`；
- 申请登记，释放销账；超量释放冲突，未知租约拒绝；
- 任务进入终态、TTL 过期、对账超时，都必须自动清退；
- 进程崩溃或被杀后，由造梁/HDF 回收句柄、内存、显存、端口；
- 启动时扫描上一轮未销账资源，标记孤儿并隔离。

当前仓库已实现 `ResourceLedger` 与服务接线；类库支持可选追加式 WAL 与 4 MiB 快照压缩，服务启动尝试 `/data/shuyuan/resource.wal` 等路径，QEMU 单探针已完成跨重启重放与显式释放；启动对账已用 QEMU fixture 验证终态残留与孤儿租约释放；周期对账代码已接，未单独注入验证。QEMU `system_V` 启动压缩把 4,480,000 B 的资源 WAL 重写为空账本；typed 客户端随后写入 7 条，最终 701 B。仍未做真实掉电/内核崩溃和真实 GPU/显存回收；WAL 路径级与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败已做主机注入。

## 5. 当前实现：闭环账本与资源回执

### 5.1 令终任务账本

`src/foundation/shuyuan/lingzhong/closure/` 已实现：

- `TaskState` 状态机、转移表、终态幂等与证据校验；
- `expectedVersion` CAS；
- 追加式 WAL：`SHUY1 + 15 个十六进制字段 + FNV-1a 校验`；
- `write + fsync` 成功才返回；写失败回滚内存；
- WAL 超过 4 MiB 时按当前任务记录生成快照、`fsync` 后原子替换，历史版本被收敛；
- 启动重放，同一 `taskId` 以最后一条有效记录为准；
- `deadlineEpoch`、`ExpireOverdue`、`ReconcileUnknown`；
- `DEAD_LETTERED` 终态与 `ListDeadLetters`。

服务启动时打开 `/data/shuyuan/closure.wal`，启动 500ms 周期 TTL 扫描线程；默认任务 TTL 300 秒。任务 ID 使用 `T-<microseconds>-<pid>-<seq>`，避免重启后 `T-2001` 与 WAL 旧任务撞 ID。

### 5.2 资源账本

`Closure::ResourceLedger` 已实现：

- 按 `taskId + resourceId` 累加登记；
- 部分释放、全量释放；
- 超量释放返回 `SHUYUAN_ERR_CONFLICT`；
- 全量释放返回带 task/resource/units 的回执；
- 任务终态、TTL 过期、`UNKNOWN` 对账超时自动 `ReleaseAll`；
- 终态后的新租约请求返回 `SHUYUAN_ERR_STATE_INVALID`；
- 可选追加式 WAL：`SHUYR1` 记录族（`A`/`R`/`X`），FNV-1a 校验，写失败回滚，启动重放；
- WAL 超过 4 MiB 时按当前租约生成快照、`fsync` 后原子替换，失败保留旧 WAL。

服务通过 IPC 9/10/11 暴露 `AcquireResource` / `ReleaseResource` / `GetResourceUnits`，并新增 `LingzhongClosureProxy` 类型化入口。旧 `ILingzhongService` 的五个纯虚方法不变，新方法下沉到 `LingzhongServiceStub`，避免破坏 vtable。

### 5.3 知止安全核心

`jingzhi_security_core` 已有 44/44 主机测试；旧 `PreAuthorize` 的放行路径已接 `PolicyEngine`，`Audit` 已接 SHA-256 审计链。但身份仍是 UID 占位，审批/审计仍在内存，没有 broker/LSM 强制出口。

## 6. 验证与证据

| 验证项 | 结果 | 证据 |
| :--- | :--- | :--- |
| 闭环状态机主机测试 | `182/182 PASS` | `lingzhong/closure/tests/run_host_tests.sh` |
| x86_64 构建 | `EXIT=0` | `/root/oh/x86_resource_final.log` |
| LoongArch64 构建 | `EXIT=0` | `/root/oh/loong_resource_final.log`、`/root/oh/loong_client_final.log` |
| QEMU `system_Q` 双启动 | demo/raw/typed 两轮均 `exit 0` | `/root/oh/qemu_Q1.log`、`/root/oh/qemu_Q2.log` |
| WAL 跨重启 | 固定探针读回 `version=4 / executing`；WAL 8,470 B、56 条 | `qemu_Q2.log` |
| QEMU `system_S` 资源/TTL | 三条测试均 `exit 0` | `/root/oh/qemu_S1.log` 第 1222、1248、1274 行 |
| 资源清退 | 终态 16 单位归零；TTL 持有 8 单位到期归零；终态后借资源被拒 | `shuyuan_closure_typed_client` |
| 资源 WAL 跨重启 | 首次借 7 单位 `gpu-mem`，第二次启动重放读回 7 并显式释放；两次三条测试均 `exit 0` | `/root/oh/qemu_T4.log`、`/root/oh/qemu_T5.log` |
| 资源 WAL 快照压缩 | `system_V` 预置 4,480,000 B 的 70,000 条 `A`，启动压缩重写为空账本；typed 客户端随后写入 7 条，最终 701 B，`exit 0` | `/root/oh/qemu_V.log`、`/root/oh/resource_V_after.wal` |
| 任务 WAL 快照压缩 | `system_W` 预置 45,365 条、4,480,029 B；最终 36 条、5,326 B，`T-BIG` version=45365 保留，三条测试 `exit 0` | `/root/oh/qemu_W3.log`、`/root/oh/closure_W3_after.wal` |
| WAL 路径故障注入与归档 | 任务/资源各 5 个模式（部分写、追加 fsync、压缩 fsync、rename、父目录 fsync），另加资源 `ReleaseAll` 的 X 追加/fsync 失败、任务归档/轮转/归档复制失败、归档只读校验、复制归档后重放与离线恢复 API，17 模式 138 项检查全 PASS；任务 WAL 压缩前保留 `.archive.1/.archive.2`；`system_Zarch` 预置 4,480,759 B，最终主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在；`system_Zrestore` 用新库复跑得到相同尺寸 | `tests/run_host_tests.sh`、`/root/oh/qemu_Zarch_final.log`、`/root/oh/qemu_Zrestore.log` |

`system_S` 验证的是“资源账本 + TTL 清退”的最终版本；QEMU 镜像仍采用“复制 `system_P.img` + `debugfs` 替换库/二进制”的手工路径，不是完整 `system.img` 构建产物。

## 7. 边界：现在还不能宣称什么

- **资源 WAL 已到单探针跨重启 + 启动对账（周期兜底）+ 4 MiB 快照压缩 + 路径级故障注入**：类库已支持可选 WAL，服务启动尝试 `resource.wal`，QEMU 已验证一次借还跨重启重放；启动对账已用 fixture 验证终态残留/孤儿租约释放，TTL 线程每约 30 秒再扫一次；`system_V` 已验证 4,480,000 B 启动压缩为空账本、typed 写入 7 条后 701 B；主机侧已注入部分写、追加/压缩 `fsync`、`rename`、父目录 `fsync`。但还没有真实掉电/内核崩溃和真实句柄/显存回收；资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败已做主机注入，不能宣称“任意掉电已闭环”。
- **任务 WAL 已到 4 MiB 快照压缩 + 两代归档 + 路径级故障注入 + 离线恢复 API**：`system_W` 把 45,365 条任务历史记录、4,480,029 B 收敛到 36 条、5,326 B，`T-BIG` 仍可读回；`system_Z`/`userdata_W2` 把 4,616,124 B 收敛到 5,329 B、36 条；`system_Zarch`/`userdata_Zarch` 预置 4,480,759 B，压缩后主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在；`ReadArchive` 只读校验、复制归档后重放与 `RestoreWalFile` 离线替换已做主机验证；归档不参与启动重放，服务级自动恢复与真实掉电/崩溃恢复仍未做。
- **死信不可重放**：`DEAD_LETTERED` 只有终态和列表，没有 attempt 记录、毒消息隔离和重放策略。
- **审批未闭环**：没有待审批持久化、审批消费 IPC、执行回执和 WORM 审计。
- **业务编排未闭环**：typed 客户端仍手动推进 `PLANNING -> EXECUTING -> VERIFYING -> SUCCEEDED`，没有接知止审批、百工 ACK、和鸣结果校验。
- **真机未验证**：3A6000 只到 LoongArch64 编译链接；完整系统镜像仍被 `faultloggerd` 的 Rust `rustc_demangle` 版本不兼容挡住。

## 8. 路线图

1. **P1 资源闭环**：资源/任务 WAL 的真实掉电/内核崩溃、任务 WAL 服务级归档自动恢复（主机侧复制归档重放已做）、真实句柄/显存回收、资源释放审计。
2. **P1 执行闭环**：通政最小消息总线、ACK/重试、可重放死信队列、attempt 记录。
3. **P1 审批闭环**：知止待审批持久化、审批消费 IPC、执行回执、审计 WAL/WORM。
4. **P2 业务编排闭环**：typed 客户端串起知止审批、百工执行回执、和鸣结果校验、令终收口。
5. **P2 真机验证**：3A6000 刷入、启动、五层 SA、资源回收与长时间稳定性。

## 9. 文档地图

| 文档 | 作用 |
| :--- | :--- |
| [`08-设计基线-组织智能.md`](08-设计基线-组织智能.md) | 第一性原理与底座/运行时边界 |
| [`27-全链路闭环工程约束.md`](27-全链路闭环工程约束.md) | 五条闭环链路、状态机与验收用例 |
| [`14-QEMU五层SA验收记录.md`](14-QEMU五层SA验收记录.md) | QEMU 启动、SA 发布与闭环账本证据 |
| [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) | 真实缺陷、修复与残留风险 |
| [`src/foundation/shuyuan/lingzhong/closure/README.md`](src/foundation/shuyuan/lingzhong/closure/README.md) | 任务账本、WAL、TTL、资源账本实现说明 |

---

**一句话结论**：枢元 OS 已经把“任务不会悬空、资源终态清退”做成了可编译、可测试、可跨重启验证的代码；但“审批—执行—验收—审计”的完整业务闭环还没有接完。白皮书必须同时写下这两句话，才算诚实。
