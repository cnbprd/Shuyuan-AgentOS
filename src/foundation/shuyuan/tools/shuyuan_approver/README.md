# shuyuan_approver（审批人工具）

给敬止（9905）做“审批人”角色的最小可执行入口。**只用于验收，不改变任何业务执行路径。**

## 用法

```sh
# 完整自检：申请 -> 未确认消费 -> root 确认 -> 消费 -> 重复消费
/system/bin/shuyuan_status --approval-probe

# 指定日志
/system/bin/shuyuan_status --approval-probe --log /data/local/tmp/shuyuan_approver.log

# 确认一张已存在的凭证（供将来的 UI / 人工审批入口复用）
/system/bin/shuyuan_status --approve apr_xxxxxxxxxxxxxxxx
```

## 自检覆盖

| 检查 | 期望 |
| :--- | :--- |
| `request_pending` | `dispatch` 返回 `PENDING`，`approvalId` 非空，效果摘要 64 字节 |
| `unconfirmed_still_pending` | 未确认前消费仍是 `PENDING` |
| `approve_ok` | root 确认返回 `SHUYUAN_OK` |
| `consume_allow` | 确认后消费拿到 `ALLOW` |
| `replay_denied` | 同一凭证再消费被拒（一次性） |

## 边界（必须一起读）

- 本工具以 **root（uid 0）** 运行，`--approval-probe` 是 **root 自请自批**，只能证明 IPC 往返、效果绑定与一次性在设备上成立；**不能当作“跨 UID 审批”证据**。
- 跨 UID 正向链路（uid 1000/2000 申请、root 审批）需要申请方与审批方的协调（共享 approvalId、轮询确认），尚未实现。
- 工具不拦截任何执行动作。`lingtai` / `lingzhong` / `heming` 仍未调用 `PreAuthorize*`，CR-005 未关闭。

## init 接线

- `etc/init/shuyuan_approver.cfg`：以 `uid: root`、`once` 在 boot 阶段拉起。
- `etc/init/shuyuan_approver_delay.sh`：`sleep 20` 后跑 `--approval-probe`，结果写 `/data/local/tmp/shuyuan_approver.log`。
- 目前 cfg 与脚本是镜像级注入（`debugfs write /system/etc/init/...`），源码留在本目录作为唯一事实来源；后续应改成 `ohos_prebuilt_etc` 随部件安装。
