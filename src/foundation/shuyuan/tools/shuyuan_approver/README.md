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

# root：读申请单并批准，写 /data/shuyuan_approval_ok.txt
/system/bin/shuyuan_status --approve-cross-owner --log /data/shuyuan_v2_approver.log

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

## 边界（必须一起读）

- 本工具以 **root（uid 0）** 运行，`--approval-probe` 是 **root 自请自批**，只能证明 IPC 往返、效果绑定与一次性在设备上成立；**不能当作“跨 UID 审批”证据**。
- 跨 UID 正向链路已由 V2 三段式覆盖（system 申请 → root 批准 → system 消费），2026-12-13 在 `system_CR10` + `userdata_CR10_clean2` 上六项全 `ok`。但审批人仍只有 root；独立 `approver_service`（示例 uid 1050）与专属 SELinux 域未做。
- 已接线的执行点只有和鸣 `DispatchPlanWithApproval` 与令终 `FinishTaskWithApproval`；灵台 `SubmitIntent` 的状态机宏观拦截未接。
- 仍未覆盖：`shell.exec` 伪装 `file.read` 的降级伪造用例、审批存储持久化、审批 UI。审批 TTL 300 秒过期已在 CR11 clean10 设备侧验证（等 320 秒后消费 `deadline:T4` 返回 `-4`）。
- `ApprovalToken` 的任务绑定靠 `action` 串（`dispatch:<planId>` / `finish:<taskId>`）；敬止内部 `taskId` 仍是 `legacy-task-<uid>` 占位。这是当前协议的已知妥协。

## init 接线

- `etc/init/shuyuan_approver.cfg`：以 `uid: root`、`once` 在 boot 阶段拉起。
- `etc/init/shuyuan_cross_owner.cfg`：以 `uid: 1000`、`once` 在 boot 阶段拉起。
- 对应延时脚本：`shuyuan_approver_delay.sh`（20 秒建 root 任务 → 轮询申请单 → 批准 → 跑审批自检）、`shuyuan_cross_owner_delay.sh`（32 秒跑无凭证负向 → 申请 → 消费）。
- 镜像注入有两个坑：cfg 里的 `path` 必须指向 `/system/bin/`（放 `/system/etc/init/` 会报 `pathArgs invalid`）；`/data/local/tmp` 属主是 2000，system 写不进去，所以 system 侧日志与申请单落 `/data/` 根。
- 第三个坑：`debugfs -R "write <src> <dst>"` 的 `<src>` 含空格会被截断并静默失败；先把文件 `cp` 到 `/tmp` 再写，写完用 `debugfs ls -l` 复核。
- 目前 cfg 与脚本是镜像级注入（`debugfs write`），源码留在本目录作为唯一事实来源；后续应改成 `ohos_prebuilt_etc` 随部件安装。
