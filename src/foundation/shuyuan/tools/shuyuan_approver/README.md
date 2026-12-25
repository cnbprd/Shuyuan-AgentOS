# shuyuan_approver（审批人工具与 CR-005 三段式探针）

给敬止（9905）做“审批人”角色的最小可执行入口，外加一组验证 CR-005 执行层放行通道的跨属主探针。
**其中 V2 三段式会真实调用 `DispatchPlanWithApproval` / `FinishTaskWithApproval`，只应在验收镜像里跑。**

## 用法

```sh
# 完整自检：申请 -> 未确认消费 -> root 确认 -> 消费 -> 重复消费
/system/bin/shuyuan_status --approval-probe

# 指定日志
/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log

# 确认一张已存在的凭证（供将来的 UI / 人工审批入口复用）
/system/bin/shuyuan_status --approve apr_xxxxxxxxxxxxxxxx

# root：建两个任务，T1 留给 system 越权/放行、T2 已由 root 收口（用于 digest 不匹配）
/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log

# system(1000)：读 root 写的任务 ID，做跨属主派发/收口，两者都必须 -4（无凭证负向）
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log

# system(1000)：申请 dispatch/finish 两张凭证，写 /data/shuyuan_approval_ids.txt
/system/bin/shuyuan_status --request-cross-owner-approvals --log /data/shuyuan_v2_probe.log

# root：读申请单 → 逐张 GetApprovalInfo 核对申请事实 → 只批 root 自己任务上的 6 张预期申请（D1070 / CR-043 审批门）→ 写 /data/shuyuan_approval_ok.txt
# D1071 / CR-044：--expect-tasks 必填——传 root 在 --create-root-task stdout 里用 $() 捕获的那一行；
# 审批时不再读 /data/local/tmp/shuyuan_root_task.txt（属主 2000 可写）；缺参数 / 解析不过直接 rc=86 拒批
root_tasks=$(/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log)
/system/bin/shuyuan_status --approve-cross-owner --expect-tasks "$root_tasks" --log /data/shuyuan_v2_approver.log

# system(1000)：持凭证放行 + 三项负向（错配/重放×2）
/system/bin/shuyuan_status --consume-cross-owner-approvals --log /data/shuyuan_v2_probe.log
```

## 自检覆盖

| 检查 | 期望 |
| :--- | :--- |
| `request_pending` | `dispatch` 返回 `PENDING`，`approvalId` 非空，效果摘要 64 字节 |
| `unconfirmed_still_pending` | 未确认前消费仍是 `PENDING` |
| `approve_ok` | root 确认返回 `SHUYUAN_OK` |
| `consume_allow` | 确认后消费拿到 `ALLOW` |
| `replay_denied` | 同一凭证再消费被拒（一次性） |

跨属主探针（`--create-root-task` + `--cross-owner-probe`）：

| 检查 | 期望 |
| :--- | :--- |
| `owner_finish_ok` | root 收口自己创建的任务仍返回 0（属主路径不受影响） |
| `cross_owner_dispatch_denied` | system 派发 root 的任务返回 `-4` |
| `cross_owner_finish_denied` | system 收口 root 的任务返回 `-4` |

V2 三段式（`--request-…` + `--approve-…` + `--consume-…`）：

| 检查 | 期望 |
| :--- | :--- |
| `v2_digest_mismatch_denied` | 拿 T1 的凭证打 T2 返回 `-4`（效果摘要不匹配） |
| `v2_dispatch_ok` | 持凭证派发 T1 返回 `0`，产生 collabId |
| `v2_dispatch_replay_denied` | 同一派发凭证重放返回 `-4` |
| `v2_finish_ok` | 持凭证收口 T1 返回 `0`、`state=done` |
| `v2_finish_replay_denied` | 同一收口凭证重放返回 `-4` |
| `approve_expected_complete` | 6 张预期申请（`dispatch:T1` / `finish:T1` / `attach:T3` / `deadline:T1` / `transition:T3` / `deadline:T4`）全部批到才算过；少一张 fail-closed，不写放行标记（D1070 / CR-043）；任务表从 D1071 / CR-044 起由 `--expect-tasks` 交回，不再读 2000 可写文件 |

## D1070 / CR-043：root 审批前核对申请事实（`GetApprovalInfo` + 审批门）

背景：`--approve-cross-owner` / `--structured-approver-approve` 以前看到 `/data/shuyuan_approval_ids.txt`（`/data` 根属主 system(1000) 可写）里的 `apr_` 前缀行就直接 `Approve`——任何 uid 1000 进程都能把自签的凭证塞进申请单让 root 盖章。现在：

- 敬止新增 root-only 只读 IPC `GetApprovalInfo`（`GET_APPROVAL_INFO = 10`，追加在 `IJingzhiService` 末尾；非 root → `-4`，reason `approver uid not allowed: <uid>`；`approvalId` 空或超 128 B → `-3`）；桥 `DescribeApproval` 返回凭证绑定的申请事实（`requesterUid` / `subject` / `action` / `taskId` / `resource` / `argsDigest` / `dataLabel` / `state`：0 未找到 / 1 待确认 / 2 已确认 / 3 已过期），不消费、不清理、不写审计。
- `approver_gate.h` 的纯函数 `ExpectedCrossOwnerApprovals(rootTasks)` 用 root 自己写的 `ROOT_TASK_FILE`（T1 / T3 / T4）生成 6 张预期申请（`dispatch:T1`、`finish:T1`、`attach:T3`、`deadline:T1`、`transition:T3`、`deadline:T4`）；`CheckCrossOwnerApproval` 要求 `state=PENDING`、`requesterUid=1000`、`subject=uid:1000`、`taskId=legacy-task-1000`、`resource=ipc:preauthorize`，且动作 + `LegacyArgsDigest(subject, lower(action))` 命中清单（否则 `not in root expected system request set`）；`CheckStructuredApproval` 只认 uid 1000 对 `/data/shuyuan/baigong/private.txt` 的 `file.read`（`label=2`、规范摘要 `sha256:…`、`taskId` 与申请单第一行一致）。
- 过门才 `Approve`；6 张预期申请没全部批到则 `approve_expected_complete` 失败（不写 `/data/shuyuan_approval_ok.txt`）；结构化通道门不过 `CrossCheck("structured_root_approve_gate", false, 109)` 并 `return 109`。
- 探针族（`cross_owner_probe.cpp` / `approval_probe.cpp` / `status_client.cpp`）全部改用 `shuyuan_safe_file.h` 的 `OpenOwnedRegularFile` / `ReadOwnedLines`（`O_NOFOLLOW` + `fstat` 属主 / 普通文件 / `nlink==1` + 复核后才 `ftruncate`；读侧有界 64 KiB / 64 行），`std::fopen` 清零；`shuyuan_approver_delay.sh` 改 `set -C`（noclobber）+ `rm -f` 后 `>`，删除 `echo ... >>`，`create_root_task_rc` / `approve_cross_owner_rc` / `approver_rc` 由工具写进各自 `--log`。
- 边界（必读）：敬止服务端仍允许 root 批任意凭证（root 是审批人）；本门只约束**自动审批脚本**按清单批。期望清单的任务表由 root 自己的 stdout / shell 变量经 `--expect-tasks` 交回（D1071 / CR-044 起不再读 `/data/local/tmp/shuyuan_root_task.txt`）；2000 换表现在只会让 system 的申请对不上真清单（`approve_expected_complete` 失败、不写 OK 标记，DoS）；`/data` 根 system 可写仍可塞满 64 张待审批表做 DoS；`--approve <id>` 单张确认路径不走本门。

## D1071 / CR-044：期望清单的任务表改由 root 的 stdout / shell 变量交回（`--expect-tasks`）

背景：D1070 的审批门把 6 张期望清单锚在 `ROOT_TASK_FILE=/data/local/tmp/shuyuan_root_task.txt`——该目录属主 2000 可写，shell(2000) 换表 + system(1000) 按换后的表申请（如 `finish:T3` / `dispatch:T3` / `deadline:T3`），root 按同一张被换的表生成清单 → 6 张全过盖章（D1070 残留）。现在：

- `--create-root-task` 写完任务表后把 `shuyuan_root_tasks=<T1>,<T2>,<T3>,<T4>` 打到 stdout（`approver_gate.h` 的 `ROOT_TASKS_MARKER`）；`shuyuan_approver_delay.sh` 用 `root_tasks=$(/system/bin/shuyuan_status --create-root-task … 2>&1)` 收进 root 自己的 shell 变量（不落盘），`printf '%s\n' "$root_tasks" > /data/local/tmp/shuyuan_root_task_stdout.log 2>/dev/null || true` 另存一份只为诊断（`set -C`，写失败不阻断），再 `--approve-cross-owner --expect-tasks "$root_tasks" --log …`。
- `approver_gate.h` 新增 `IsSafeTaskIdToken`（非空、≤128、仅 `[0-9A-Za-z._:-]`）与 `ParseRootTaskList(text, out)`：在参数字符串里找标记行，要求恰好一条、逗号分隔恰好 4 个合法且互不相同的 token，否则清空 out 返回 false（fail-closed）。
- `RunApproveApprovals(const std::string& expectTasks)`：先 `ParseRootTaskList(expectTasks, rootTasks)`，失败即 `refuse approve: missing or invalid --expect-tasks …` 并 `return 86`（不批任何一张）；`WaitLines(ROOT_TASK_FILE, 4, 10, rootTasks)` 已删除，审批时不再读 2000 可写文件；`--expect-tasks` 为 CLI 新开关（usage 同步）。
- 换表后果：system 的申请对不上 root 捕获的真清单（`not in root expected system request set`）→ `approve_expected_complete` 失败（rc 87）、不写 `/data/shuyuan_approval_ok.txt`（只剩 DoS）；`ROOT_TASK_FILE` 仍写、仍被 system 侧读取作为申请来源，但不再是 root 的信任锚。
- 验证见工作区 `d1071_verify.sh`（84 PASS / 0 FAIL ×3）：旧头主机模型复现 6/6 盖章；新头拒 `finish:T3` / `dispatch:T3` / `deadline:T3`（只过同时也在真清单的 3 张）；`ParseRootTaskList` 14 例；dash 模型（真实脚本改路径 + 桩）验证换表后 argv 仍是真任务表、诊断副本符号链接竞态不阻断审批；host 回归 232/232 等。

## 边界（必须一起读）

- 本工具以 **root（uid 0）** 运行，`--approval-probe` 是 **root 自请自批**，只能证明 IPC 往返、效果绑定与一次性在设备上成立；**不能当作“跨 UID 审批”证据**。
- 跨 UID 正向链路已由 V2 三段式覆盖（system 申请 → root 批准 → system 消费），2026-12-13 在 `system_CR10` + `userdata_CR10_clean2` 上六项全 `ok`。但审批人仍只有 root；独立 `approver_service`（示例 uid 1050）与专属 SELinux 域未做。
- 已接线的执行点只有和鸣 `DispatchPlanWithApproval` 与令终 `FinishTaskWithApproval`；灵台 `SubmitIntent` 的状态机宏观拦截未接。
- 仍未覆盖：`shell.exec` 伪装 `file.read` 的降级伪造用例、审批存储持久化、审批 UI。审批 TTL 300 秒过期已在 CR11 clean10 设备侧验证（等 320 秒后消费 `deadline:T4` 返回 `-4`）。
- `ApprovalToken` 的任务绑定靠 `action` 串（`dispatch:<planId>` / `finish:<taskId>`）；敬止内部 `taskId` 仍是 `legacy-task-<uid>` 占位。这是当前协议的已知妥协。

## init 接线

- `etc/init/shuyuan_approver.cfg`：以 `uid: root`、`once` 在 boot 阶段拉起。
- `etc/init/shuyuan_cross_owner.cfg`：以 `uid: 1000`、`once` 在 boot 阶段拉起。
- 对应延时脚本：`shuyuan_approver_delay.sh`（20 秒建 root 任务 → 轮询申请单 → 批准 → 跑审批自检）、`shuyuan_cross_owner_delay.sh`（32 秒跑无凭证负向 → 申请 → 消费）。D1070 起 `shuyuan_approver_delay.sh` 用 `set -C`（noclobber）且每个 `>` 目标先 `rm -f`（`/data/local/tmp/*stdout.log`），不再用 `echo ... >>` 追加 rc 行（由 `shuyuan_status` 写进各自 `--log` 的 `O_NOFOLLOW` 句柄）。
- 镜像注入有两个坑：cfg 里的 `path` 必须指向 `/system/bin/`（放 `/system/etc/init/` 会报 `pathArgs invalid`）；`/data/local/tmp` 属主是 2000，system 写不进去，所以 system 侧日志与申请单落 `/data/` 根。
- 第三个坑：`debugfs -R "write <src> <dst>"` 的 `<src>` 含空格会被截断并静默失败；先把文件 `cp` 到 `/tmp` 再写，写完用 `debugfs ls -l` 复核。
- 目前 cfg 与脚本是镜像级注入（`debugfs write`），源码留在本目录作为唯一事实来源；后续应改成 `ohos_prebuilt_etc` 随部件安装。
