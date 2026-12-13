# shuyuan_approver（审批人工具与 CR-005 探针）

给敬止（9905）做“审批人”角色的最小可执行入口，外加一组验证 CR-005 执行层收窄的跨属主探针。
**只用于验收，不改变任何业务执行路径。**

## 用法

```sh
# 完整自检：申请 -> 未确认消费 -> root 确认 -> 消费 -> 重复消费
/system/bin/shuyuan_status --approval-probe

# 指定日志
/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log

# 确认一张已存在的凭证（供将来的 UI / 人工审批入口复用）
/system/bin/shuyuan_status --approve apr_xxxxxxxxxxxxxxxx

# root：建两个任务，T1 留给 system 越权、T2 自己收口（验证属主路径不受影响）
/system/bin/shuyuan_status --create-root-task --log /data/local/tmp/shuyuan_cross_owner.log

# system(1000)：读 root 写的任务 ID，做跨属主派发/收口，两者都必须 -4
/system/bin/shuyuan_status --cross-owner-probe --log /data/shuyuan_cross_owner_probe.log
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

## 边界（必须一起读）

- 本工具以 **root（uid 0）** 运行，`--approval-probe` 是 **root 自请自批**，只能证明 IPC 往返、效果绑定与一次性在设备上成立；**不能当作“跨 UID 审批”证据**。
- 跨 UID 正向链路（uid 1000/2000 申请、root 审批、同 UID 消费）尚未实现；当前只有“特权跨属主被拒”这一条负向证据。
- 和鸣 `DispatchPlan` / 令终 `FinishTask` 对“特权身份跨属主”已 fail-closed；**放行通道（带凭证的 V2 方法）还没实现**，所以 CR-005 仍是“拒绝优先、审批未通”，不算关闭。
- 审批存储仅内存、无审批 UI、无独立 approver UID / SELinux 域。

## init 接线

- `etc/init/shuyuan_approver.cfg`：以 `uid: root`、`once` 在 boot 阶段拉起。
- `etc/init/shuyuan_cross_owner.cfg`：以 `uid: 1000`、`once` 在 boot 阶段拉起。
- 对应延时脚本：`shuyuan_approver_delay.sh`（20 秒后先建 root 任务、再跑审批自检）、`shuyuan_cross_owner_delay.sh`（40 秒后跑跨属主探针）。
- 镜像注入有两个坑：cfg 里的 `path` 必须指向 `/system/bin/`（放 `/system/etc/init/` 会报 `pathArgs invalid`）；`/data/local/tmp` 属主是 2000，system 写不进去，所以 system 侧日志落 `/data/` 根。
- 目前 cfg 与脚本是镜像级注入（`debugfs write`），源码留在本目录作为唯一事实来源；后续应改成 `ohos_prebuilt_etc` 随部件安装。
