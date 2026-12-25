# shuyuan_baigong（百工 · 首个受治理能力执行器）

这一版只做一件事：把一次真实的 `file.read` 放进枢元治理链。

```
灵台 SubmitIntent/AttachTask
  -> 知止 AuthorizeToolCall（taskId/action/resource/argsDigest/label 绑定）
  -> 和鸣 DispatchPlan（属主本人派发）
  -> 百工 受限读取（/data/shuyuan/baigong/、O_NOFOLLOW、<=64 KiB）
  -> 令终 FinishTask（回执 = 路径 + 字节数 + 内容 SHA-256）
  -> 知止审计链（结构化授权逐条入链）
```

## 为什么不是“读文件工具”

- 知止的审批效果摘要绑定 `taskId + action + resource + argsDigest + dataLabel + provenance`。
  换路径、换标签、换参数摘要，凭证都会失效。
- `shell.exec` / `process.exec` 在策略层是 `DENY`，审批不能把它升级成 `ALLOW`。
- 执行器在真正读取前按实际参数重算 `argsDigest`；请求头写 `file.read`、参数摘要却
  绑定 shell 命令的伪装，会在消费凭证时因效果不匹配被拒绝。
- 读取路径限制在 `/data/shuyuan/baigong/` 下；`O_NOFOLLOW` 防符号链接，`fstat`
  只接受普通文件，单次最多 64 KiB。CR-038（D1065）起不再只防最终组件：dirfd 锚定 +
  逐级 `openat(O_NOFOLLOW)`，`/data/shuyuan/baigong` 须 root 属主且组/其他不可写，
  详见下文「路径解析加固」。

## 镜像内自检

`etc/init/shuyuan_baigong.cfg` 以 root、`once`、boot 阶段拉起 `/system/bin/shuyuan_baigong`。
二进制无参数时执行 `--probe`：

1. 等五层 SA 就绪；
2. 建任务、挂接、和鸣派发；
3. 公开文件 `file.read` 直接放行；
4. 私有文件申请审批 -> 未确认仍 PENDING -> root 确认 -> 持凭证执行并读文件；
5. 回执交给令终收口；
6. 负向：无审批、重放、`shell.exec`、错配、`shell.exec` 伪装 `file.read`；
7. 结果经 dirfd + `openat(O_NOFOLLOW|O_CREAT|O_TRUNC)` 写 `/data/shuyuan/baigong/result.log`
   （CR-038 起不再按路径 `fopen("w")`），并 `sync`。

## 路径解析加固（CR-038，D1065，2026-12-25）

- 旧版 `ReadFile` 只对最终组件 `O_NOFOLLOW`，中间目录符号链接可绕过 `/data/shuyuan/baigong/` 前缀；`EnsureFixtures` 与 `result.log` 以 root `fopen("w")` 跟随符号链接。
- 现全部改为 **dirfd 锚定 + `openat` 逐级 `O_NOFOLLOW`**：`/data/shuyuan` 必须是真目录（按设备 init 口径 `0775 system:system`，不倒查属主）；`/data/shuyuan/baigong` 必须是 root 属主、组/其他不可写的真目录；读取逐段 `openat(O_DIRECTORY|O_NOFOLLOW)` + `fstat`，空段 / `.` / `..` / 结尾 `/` 一律拒；末级 `openat(O_NOFOLLOW|O_NONBLOCK)` + `fstat` 只认 root 属主普通文件；写入 `openat(dirfd, leaf, O_WRONLY|O_CREAT|O_TRUNC|O_NOFOLLOW, 0644)` + `fstat` `S_ISREG && st_uid == 0` + `fchmod 0644`。
- 验证见 WSL 主机模型 26 条（`d1065_verify.sh`），未在 OHOS 工具链/QEMU/真机验证；`/data/shuyuan` 仍对 system(1000) 可写，system 仍可删除/替换 `baigong` 导致 fail-closed 的 DoS，根治需把父目录收归 root。

## 构建归属（不是独立 SA）

百工是自检执行器，不是独立 SA，也不注册独立产品 component。`BUILD.gn` 的
`part_name = "shuyuan_status"`，由 `shuyuan_status/bundle.json` 的 `sub_component`
带入产品；产品侧只要启用已有的 `shuyuan_status` 即可。不要给百工单独加
`bundle.json` 或产品 `config.json` 条目，否则 GN 会因 part/component 不一致报
`subsystem name error`。

## 边界（必须同时读到）

- `--probe` 是 root 单进程自检，root 自己确认自己的审批。它证明的是治理链和
  执行器闭环，**不证明多用户审批人分离**；审批人分离见既有 CR-010 跨 UID 探针。
- 这不是完整“百工”能力目录：没有写文件、删除、网络、进程执行，也没有
  审批持久化、独立审批人 UI、审计 WORM。
- 回执目前写入令终 `resultSummary`；跨进程的 typed receipt 结构留给下一版。
