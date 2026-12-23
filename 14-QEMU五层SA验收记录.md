# QEMU 五层 SA 验收记录（x86_64 与 LoongArch64 实测）

> 本文记录 2026-11-29 在 `qemu-x86_64-linux-min` 与 `qemu-loongarch64-linux-min` 两个产品上完成的全量镜像启动、五层 SA 发布与跨 SA 调用链验证。
> 早期 loongarch/9901 单点验证计划见 [`12-QEMU验证线.md`](12-QEMU验证线.md)；本文是当前实际口径。LoongArch 移植细节另见 [`16-LoongArch64移植记录.md`](16-LoongArch64移植记录.md)。

## 1. 结论

- 完整 `system.img` 在 q35 QEMU 中启动成功，无 `Kernel panic`。
- 五层 SA 全部发布：灵台 9901、监观 9902、和鸣 9903、令终 9904、敬止 9905。
- `param_watcher` 正常启动并写出 `bootevent.param_watcher.started`；`samgr` 的临时 uid 放行补丁已撤销。
- 跨 SA demo 跑通 Agent 注册、任务创建、授权、协作派发、任务关闭与五层 `IsReady` 查询。
- 启动时序采用 `start-mode: condition` + `param:bootevent.samgr.ready=true` job，避免五层在 `samgr` 就绪前被拉起。

## 2. 验收环境与产物

| 项 | 值 |
| :--- | :--- |
| 产品 | `qemu-x86_64-linux-min`（`vendor/ohemu/qemu_x86_64_linux_min`） |
| 架构 | x86_64，standard |
| 内核 | Linux 5.10.210（`bzImage` 11,823,744 B） |
| QEMU | `qemu-system-x86_64` 6.2.0，`-machine q35 -smp 2 -m 1024 -nographic -no-reboot` |
| 镜像目录 | `/root/oh/out/qemu-x86_64-linux/packages/phone/images/` |
| `system.img` | 104,857,600 B；含五层 service/interface、五份 profile、五份 cfg、`param_watcher.cfg`、`shuyuan_token_init.cfg`；不含 `foundation.cfg`、`access_token.cfg` |
| 关键二进制 | `system/bin/sa_main`、`system/bin/samgr`、`system/bin/shuyuan_demo_client`、`system/bin/shuyuan_status`；`system/lib64/liblingtai_service.z.so` 等五层库 |

## 3. 启动参数

`build.sh` 命令：

```bash
./build.sh --product-name qemu-x86_64-linux-min \
  --no-prebuilt-sdk --load-test-config false \
  --gn-args linux_kernel_version="linux-5.10"
```

QEMU 必需 bootargs：

```text
console=ttyS0,115200 init=/bin/init hardware=qemu.x86_64.linux
default_boot_device=a003e00.virtio_mmio root=/dev/ram0 rw
ohos.required_mount.system=/dev/block/vdb@/usr@ext4@ro,barrier=1@wait,required
ohos.required_mount.vendor=/dev/block/vdc@/vendor@ext4@ro,barrier=1@wait,required
sn=0023456789
```

设备顺序：`updater.img`=vda(d0)、`system.img`=vdb(d1)、`vendor.img`=vdc(d2)、`userdata.img`=vdd(d3)。

## 4. 五层 SA 实测结果

| SA | 进程 | profile | 实测日志 | 结果 |
| :--- | :--- | :--- | :--- | :--- |
| 9905 敬止 | `jingzhi_service` | `/system/profile/jingzhi_service.json` | `Publish SA:9905 result:0` | 通过 |
| 9901 灵台 | `lingtai_service` | `/system/profile/lingtai_service.json` | `Publish SA:9901 result:0` | 通过 |
| 9902 监观 | `jianguan_service` | `/system/profile/jianguan_service.json` | `Publish SA:9902 result:0` | 通过 |
| 9904 令终 | `lingzhong_service` | `/system/profile/lingzhong_service.json` | `Publish SA:9904 result:0` | 通过 |
| 9903 和鸣 | `heming_service` | `/system/profile/heming_service.json` | `Publish SA:9903 result:0` | 通过 |

启动日志 `qemu_boot_fullton_demo.log` 中的行号：9905 为 1161、9901 为 1165、9902 为 1170、9904 为 1176、9903 为 1183；`param_watcher` 在 943/944 行启动，1138 行写出 `bootevent.param_watcher.started`。

## 5. 跨 SA demo 输出

`/data/shuyuan_demo.log`（15 行，611 B）核心内容：

```text
[shuyuan-demo] snapshot: {"layer":"jianguan","samples":1}
[shuyuan-demo] agent registered: A-1001
[shuyuan-demo] task created: T-2001
[shuyuan-demo] authorize verdict=0 reason=explicit allow rule
[shuyuan-demo] collab dispatched: C-3001
[shuyuan-demo] task closed, final=done
[shuyuan-demo] task result=demo result
[shuyuan-demo] collab C-3001 status=dispatched
[shuyuan-demo] task T-2001 status=done final=done
[shuyuan-demo] lingtai ready=1
[shuyuan-demo] boot status: lingtai:ready
[shuyuan-demo] jianguan ready=1
[shuyuan-demo] jingzhi ready=1
[shuyuan-demo] heming ready=1
[shuyuan-demo] lingzhong ready=1
```

说明五层 SA 的注册、Proxy 转换、跨 SA 调用、任务闭环和 `IsReady` 均已实际验证，不是仅编译通过。

## 6. 一键冒烟

新增两个入口，便于后续回归：

```powershell
# 普通启动：只检查五层发布、param_watcher、无 panic
pwsh -File scripts/qemu-smoke-test.ps1

# demo 模式：额外检查跨 SA demo 完整链路
pwsh -File scripts/qemu-smoke-test.ps1 -Demo
```

脚本实际内容在 `scripts/qemu-smoke-test.sh`；Windows 入口只负责调 WSL。2026-11-29 实测结果：

- 普通启动：五层 `Publish`、`param_watcher`、无 `Kernel panic` 全部通过。
- demo 模式：五层 + `cross-SA demo completed` 全部通过。
- 注意：WSL 无 `/dev/kvm`，QEMU 走 TCG；本次冒烟启动较慢（9901 发布时间约 70.5s），脚本默认超时 120s，demo 建议 150s。早期 `qemu_boot_fullton_demo.log` 在 8.5s 发布，是另一轮运行，说明耗时受宿主负载影响，不是配置回退。

## 6.1 五层状态查询工具 `shuyuan_status`

最小产品没有构建 `hidumper`，因此新增一个只读状态工具，作为等价的可观测入口：

- 源码：`src/foundation/shuyuan/tools/shuyuan_status/`
- 构建目标：`foundation/shuyuan/tools/shuyuan_status:shuyuan_status`
- 产物：`system/bin/shuyuan_status`（24,872 B，stripped ELF PIE）
- 依赖：五层 interfaces、`samgr_proxy`、`ipc_core`、`c_utils`；不依赖 `hiview`、`hdf_core`、`bundle_framework`

实测输出（`/data/shuyuan_status.log`）：

```text
[shuyuan-status] samgr=ready
[shuyuan-status] sa=9901 name=lingtai present=1 ready=1 ret=0
[shuyuan-status] sa=9902 name=jianguan present=1 ready=1 ret=0
[shuyuan-status] sa=9903 name=heming present=1 ready=1 ret=0
[shuyuan-status] sa=9904 name=lingzhong present=1 ready=1 ret=0
[shuyuan-status] sa=9905 name=jingzhi present=1 ready=1 ret=0
[shuyuan-status] summary=5/5 ready
```

2026-11-29 06:31 在最终全量镜像的测试副本 `system_status2.img` 中启动，`shuyuan_status_test` 在 18.0s 输出上述结果并正常退出（uid 1000，status 0）。该工具已随全量构建安装到 `system/bin/shuyuan_status`；产品配置与 `compile_standard_whitelist.json` 的 WSL 侧登记见 `wsl/validation/README.md`。

## 7. 仍存在的边界

1. `watchdog_service` 每约 10 秒退出并重启（status 256），不触发 critical panic；`ueventd`、`watchdog_service` 仍有 `failed to set access token`，发生在 pre-init token 生成前。
2. `load_access_token_id` 被 startup_guard 标记 `[NOT ALLOWED] ... timeout command`，实际执行约 1721ms 成功；正式认证前需处理该规则。
3. 真正的 `access_token` 服务未构建；最小产品用 init 本地 token 文件满足 `samgr` 的 `AddSystemProcess`。若启用 `accesstoken_manager_service`，会因 `relational_store` 拉入 `file_api:securitylabel`，GN 报 `runtime_core:ani` 缺失。
4. `foundation.cfg` 仅在 `bundle_framework` 存在时安装；本产品无 app framework，因此 foundation 服务不启动。
5. `hidumper` 未安装；本产品用 `shuyuan_status` 提供五层 SA 的 `IsReady` 状态查询，`hidumper -s 9901` 三验仍未做。
6. `qemu-system-x86` 的 dpkg 状态可能仍为 `iU`，但 QEMU 二进制可正常使用。

## 8. 证据路径

- 项目内验证记录：`wsl/validation/README.md`
- 启动日志：`wsl/validation/logs/qemu_boot_fullton_demo.log`
- 无 demo 启动日志：`wsl/validation/logs/qemu_boot_fullton.log`
- demo 输出：`wsl/validation/logs/shuyuan_demo_fulltoken.log`
- 全量构建日志：`wsl/validation/logs/build_full_tokeninit.log`、`wsl/validation/logs/build_status_full.log`
- 状态查询启动日志：`wsl/validation/logs/qemu_status2.log`；输出：`wsl/validation/logs/shuyuan_status.log`
- 本次冒烟日志：`wsl/validation/logs/qemu-smoke-*.log`、`qemu-smoke-demo-*.log`
- WSL 源码：`/root/oh/foundation/shuyuan`；产物：`/root/oh/out/qemu-x86_64-linux/packages/phone/images/`

## 9. LoongArch64 复测（2026-11-29）

产品：`qemu-loongarch64-linux-min`；内核 Linux 5.10.210；QEMU 8.1.5（`-M virt -cpu la464-loongarch-cpu -smp 4 -m 1024`）；EFI 固件 `QEMU_EFI.fd`。

构建：

```text
[OHOS INFO]  qemu-loongarch64-linux-min build success
[OHOS INFO]  Cost Time:  0:04:13
=====build  successful=====
2026-11-29 09:03:01
```

五层发布（同一轮启动，11.8–12.5s）：

```text
SAFWK: Publish SA:9905 result:0,spend:13ms
SAFWK: Publish SA:9902 result:0,spend:8ms
SAFWK: Publish SA:9904 result:0,spend:5ms
SAFWK: Publish SA:9903 result:0,spend:5ms
SAFWK: Publish SA:9901 result:0,spend:16ms
```

`shuyuan_status` 与 demo 的输出与 x86_64 同构：`summary=5/5 ready`、`agent registered: A-1002`、`task created: T-2002`、`collab dispatched: C-3002`、`task closed, final=done`，五层 `ready=1` 全部返回。

架构差异与移植修复（musl、kernel、dsoftbus、Rust libc、Rust std 哈希库、QEMU 盘序）见 [`16-LoongArch64移植记录.md`](16-LoongArch64移植记录.md)。一键复测入口：

```powershell
pwsh -File scripts/qemu-smoke-test-loongarch.ps1
```

正式冒烟已连续两次通过（`/root/oh/out/loong-smoke.mD0aLn`、`TvthZk`），五项判定全 OK。严格冒烟改造后再次连续两次通过（`/root/oh/out/loong-smoke.nK1wjt`、`IfZjxf`）：每层 `ret=0`、`status_rc=0`、`demo_rc=0`、`authorize verdict=0`、`collab dispatched`、`task closed, final=done`、`status=done final=done` 全部校验。审计结论见 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md)。

## 10. LoongArch64 + SELinux permissive 复测（2026-12-01）

产品在 `qemu-loongarch64-linux-min` 上启用 `build_selinux: true` 与 `selinux_adapter` 组件，五层策略经 `scripts/loongarch/sync-sepolicy.sh` 落到 `ohos_product/shuyuan/`，以 `--gn-args selinux_adapter_enforce=false` 构建（装入 `config.permissive`）。

构建与策略：

```text
policy.31                502,186 B   /system/etc/selinux/targeted/policy/policy.31
/system/etc/selinux/config           SELINUX=permissive
load /system/etc/selinux/targeted/policy/policy.31 -> load_policy success
```

五个域（`/proc/<pid>/attr/current` 实测，同一轮启动）：

```text
lingtai_service     pid=128  u:r:lingtai_service:s0
jianguan_service    pid=129  u:r:jianguan_service:s0
heming_service      pid=130  u:r:heming_service:s0
lingzhong_service   pid=131  u:r:lingzhong_service:s0
jingzhi_service     pid=127  u:r:jingzhi_service:s0
```

功能判定与无策略镜像一致：`summary=5/5 ready`、`authorize verdict=0`、`collab dispatched: C-`、`task closed, final=done`、`status=done final=done`、`demo_rc=0`，严格冒烟 `SMOKE OK`（证据 `/root/oh/out/loong-smoke.hxOMpH`）。

三个必须记住的差异：

- 启动变慢：服务启动点从无策略时的 11.8s 推迟到 24.6s（约 +12s，策略加载 + `restorecon /data`）；验证脚本本身还要 `sleep 25`，默认超时因此从 75s 提到 150s 留余量。
- 启用策略后 SA 的 stdout 不再进内核日志，`Publish SA:xxxx result:0` 常常缺失；判定改为“缺失时以 SAMgr 查询 `present=1 ready=1 ret=0` 为准”。
- 系统文件仍是 `unlabeled`（镜像构建期没做 SELinux xattr 标记），**enforcing 下会在 `sa_main` 的 entrypoint 就被拦**。切 enforcing 的前置条件见 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) 第 6.6 节。

## 11. enforcing 对照实验（2026-12-01）

不重跑全量构建，直接对已构建镜像做“补标签 + 切 enforcing”，用来把“镜像没打标签”和“策略写错”分开。

做法：`debugfs rdump /` 导出 `system.img`/`vendor.img` 的完整目录树，用构建产物的 `file_contexts.bin` 重新打包（`system` 用 `-a /`，`vendor` 用 `-a /vendor`），`SELINUX=` 改 `enforcing`，其余镜像原样。

结果：**策略在 enforcing 下正常加载，五个 SA 全部注册**。

```text
load_policy success（7 条 policy capability）
SAMGR: insert SA:9901_6   9902_3   9905_4   9904_5   9903_7
```

- 该轮 `avc` 仅 16 条，没有一条落在五层域的 entrypoint 或 SAMgr 注册路径上；均为 `hilogd`/`init` 读 `/dev/console`、`/dev/kmsg`、`param_watcher` 读参数文件一类既有噪声。
- 证据：`/root/oh/out/loong-smoke.osyvPg/qemu.log`。

失败与修正过程也值得记：

- 第一次 enforcing 启动 `Kernel panic`：重打包丢了根层符号链接（`/bin -> /system/bin`），报 `Failed to exec "/bin/init", err = 2`。改用 rdump 导出完整树后解决。
- 第二次仍起不来：`vendor.img` 根目录 `unlabeled`，`/vendor/etc/fstab` 读取 `err=13`，`/data` 挂载 `err=30`。给 vendor 补 `-a /vendor` 的标签后正常（抽样 `/vendor/etc/fstab... -> vendor_etc_file`）。
- 结论：`file_contexts` 与 `e2fsdroid` 都没问题，缺口只在“构建期没写 xattr”。

enforcing 下的验收缺口：验证客户端跑不起来。基础策略 `neverallow` 禁止一般域执行 `sh_exec`、禁止写 `data_file`、禁止非 sadomain 对 `samgr` 做 `binder transfer`；改用 `secon: u:r:shell:s0` 也被拒（`failed to set secon ... error 22`）。所以 **`SMOKE OK` 目前只在 permissive 下成立**，enforcing 的严格验收要等原生二进制验证客户端。

## 12. enforcing 闭环：原生客户端（2026-12-01）

接着第 11 节，把验证方式从“shell 脚本”换成仓库里已有的两个原生二进制：`shuyuan_status`（五层 `IsReady`，全就绪返回 0）、`shuyuan_demo_client`（跨 SA 全链路，成功返回 0）。退出码由 `init` 写进内核日志，不依赖 shell 重定向。

新增：`sepolicy/te/shuyuan_client.te`（`sadomain` 客户端域 + `shuyuan_client_exec` 类型）、`sepolicy/file_contexts`（两个二进制 → `shuyuan_client_exec`）、`scripts/loongarch/shuyuan_native.cfg`（挂在 `bootevent.samgr.ready` 上，`sleep 8` 后拉起）。

```text
SAMGR: insert SA:9901_7 … 9905_3
ServiceExec shuyuan_status_native  → exit with code : 0
ServiceExec shuyuan_demo_native    → exit with code : 0
```

证据 `/root/oh/out/loong-smoke.8PWt49/qemu.log`。`shuyuan_status` 仅在 5/5 就绪时返回 0，`shuyuan_demo_client` 仅在全链路成功时返回 0，因此这两个 0 合起来说明：**`u:r:shuyuan_client:s0` 在 enforcing 下完成了五层查询与跨 SA 调用**。

三轮复现的结论：连续三轮 `exit 0`，但时序参数改过一次。第三轮（`loong-smoke.FOPtrZ`）`samgr.ready` 在 11.9s 触发、五层 22.8s 才注册，`sleep 8` 让状态查询抢跑返回 1；改为 `sleep 20` 后重跑（`loong-smoke.eiR7ex`）两个客户端均返回 0。**事件触发解决“启动早晚”，不解决“ready 到 SA 注册的间隔”**——该间隔实测 2.7–11s，等待值按上界取。

整条流程已固化为 `scripts/loongarch/relabel-images.sh`（`rdump` + `e2fsdroid` 重打标签，可选 `--enforce` 切 enforcing、`--native-cfg` 预置客户端 cfg），产物目录可直接喂给冒烟脚本：`SKIP_INJECT=1 OUT_DIR=<DST> bash scripts/qemu-smoke-test-loongarch.sh`。

## 13. 构建期打标签（根治，2026-12-01）

第 11、12 节都靠事后重打包。根因这一轮找到了：`device/qemu/loongarch64_virt/linux/images/{system,vendor}_image_conf.txt` 漏了 `--file_context`，而 `mkextimage.py` 只在收到该参数时才给 `e2fsdroid` 加 `-S`。同目录的 `updater_image_conf.txt` 本来就有这一行，机制一直是通的。

修复只需两行配置（`scripts/loongarch/enable-image-file-contexts.sh` 固化，幂等加备份）：

```text
--file_context obj/base/security/selinux_adapter/file_contexts.bin
```

验证不必全量构建，只重建镜像（1090 步）：

```bash
./build.sh --product-name qemu-loongarch64-linux-min --no-prebuilt-sdk --load-test-config false \
  --build-target build/ohos/images:system_image \
  --build-target build/ohos/images:vendor_image \
  --gn-args linux_kernel_version="linux-5.10" --gn-args selinux_adapter_enforce=true
```

结果：镜像自带 `samain_exec` / `init_exec` / `vendor_etc_file`，`config` 直接是 `SELINUX=enforcing`；起机后五层注册、两个客户端 `exit 0`（证据 `loong-smoke.gCqznQ`）。`relabel-images.sh` 因此降级为旧镜像的回退手段。

三个必须记住的约束（都是踩出来的）：

- `init` 拉起前要 `getattr` 目标二进制（缺则 `pathArgs invalid`），`execve` 的 `execute` 也记在 `init` 域（缺则 `execv 0 13`）。两条都要在策略里给 `init` 开。
- 一般域不能把 `system_bin_file` 当 entrypoint，执行类文件必须有自己的 `*_exec` 标签 + `file_contexts` 登记。
- 通用域不能执行 `sh`、不能写 `data_file`，所以验证客户端只能是原生二进制；想保留文本明细，得再补专用 `data_file` 类型与 `type_transition`（尚未做）。

## 14. 时序不再靠 sleep：客户端自己轮询（2026-12-01）

第 12 节的 `sleep 20` 只活了一轮就被打回。`loong-smoke.p1CvUV` 这一轮：`samgr.ready` 22.9s 置位，状态客户端 28.0s 启动并当场查询、返回 1（33.3s 退出），而五层到 30.1–30.3s 才 `ServiceStart`——**客户端查询窗口和启动抖动完全错位，多等几秒只是换一种错位方式**。历史上 `ready` 到首个 `insert SA` 的间隔测到过 2.7s、7s 级、11s，没有稳定上界。

改法是让等待发生在客户端内部：`shuyuan_status` 增加重试循环（每 2s 一轮，默认 90s 超时，`SHUYUAN_STATUS_TIMEOUT` 可覆盖），五层全部 `IsReady` 才返回 0，成功和超时各打一份逐层明细。cfg 里的等待降到 `sleep 5`，只当粗闸门。

```text
loong-smoke.OL0FfT：status 起 31.5s → SA 9901 36.1s / 9905 37.3s → status exit 0 (40.1s)，demo exit 0 (38.1s)
loong-smoke.ght6ji：status 起 42.8s → demo exit 0 (46.8s) → status exit 0 (48.9s)
```

两轮都是“客户端先起来、五层后到”，重试把这种错位吃掉了；换成固定 sleep 则必然有一轮踩空。

判定口径也一起改了，写进 `qemu-smoke-test-loongarch.sh` 的 enforcing 分支：**只认 `load_policy success` + 两个客户端 `exit code : 0`**，`insert SA` 降为 `INFO`。理由是 `ght6ji` 这一轮 SAMGR 打点整轮静默、`OL0FfT` 却五条齐全——同镜像换个轮次就变，拿它判定必然出假失败。

客户端域的 AVC 也清零了：`persist_param:file { open read map getattr }`、`dev_unix_socket:dir search`、`dev_console_file:chr_file { read write }` 三条补齐后，`ght6ji` 里 `scontext=u:r:shuyuan_client:s0` 的拒绝为 0（其余 27 条都是 dsoftbus/`init`/`param_watcher` 等系统域的既有噪声）。**至此本域任何一条新 AVC 都可以直接当回归信号看。**

另一个必须记的坑：装机策略不是 `obj/base/security/selinux_adapter/policy.31`（478 KB），而是 `obj/base/security/selinux_adapter/developer/policy.31`（503 KB），落到镜像的 `/system/etc/selinux/targeted/policy/policy.31`。另外二进制策略的 allow 位图定长，加规则不会改变文件大小，用体积比对新旧策略是无效方法。

## 15. P0-2 强制边界验收（2026-12-01）

同一个 `shuyuan_status` 二进制加 `--guard` 后以 UID 2000 运行，做六件事：两次授权请求（自填 `allow:rm-rf`、合法动词但非特权身份）必须被拒；查 demo 任务属主（应为 0）；对属主为 root 的任务改状态、挂接、收口必须全部返回 `-4`；原任务状态必须仍是 `done`。任一不满足即非 0 退出，退出码按失败项编号。

```text
loong-smoke.7ezQ55（enforcing）
ServiceStart started info shuyuan_guard_native(pid 179 uid 2000)
Child process shuyuan_status_native(pid 172) exit with code : 0
Child process shuyuan_demo_native(pid 175)   exit with code : 0
Child process shuyuan_guard_native(pid 179)  exit with code : 0
```

`uid 2000` 由 init 日志直接确认，不是推断；本域 AVC 为 0。三个 0 同时成立意味着：正向链路没被安全改动打断，越权路径确实被服务端挡住。设计细节与残留风险见 `17-漏洞与Bug审计.md` 6.12。

> **2026-12-12 和鸣 plan 归属补充**：`system_X`/`userdata_X4` 中 guard 以 uid 2000 跑新增四项：非属主派发返回 `-4`、缺失任务返回 `-2`、属主本人派发返回 0、协作状态为 `dispatched`，四项均 PASS；`shuyuan_demo_test`、`shuyuan_closure_test`、`shuyuan_closure_typed_test` 仍 `exit code : 0`。该轮两项旧授权检查 FAIL，经查明不是源码策略缺失：镜像里的 `libjingzhi_service.z.so` 仍是 11-29 的旧包，不含 12-01 已落地的服务端动词白名单。证据 `/root/oh/qemu_X4.log`、`userdata_X4.img` 的 `/local/tmp/shuyuan_guard.log`。
>
> **2026-12-12 guard 全绿修正**：从 `out/qemu-x86_64-linux/shuyuan/jingzhi/libjingzhi_service.z.so` 取 12-12 重建的敬止库注入 `system_Y.img`，配新 staged `userdata_Y.img` 重跑。guard 12 项全部 PASS、`guard_rc=0`：`allow:rm-rf` → `verb not in server allowlist: rm-rf`；`allow:query:demo` → `untrusted caller uid=2000`；`victim_owner=1000` 且非自己；update/attach/finish 均 `-4`；非属主 dispatch `-4`、缺失任务 `-2`、属主本人派发 0、协作 `dispatched`、原任务仍 `done`。demo/closure/typed 三条仍 `exit code : 0`。证据 `/root/oh/qemu_Y2.log`、`userdata_Y.img` 的 `/local/tmp/shuyuan_guard.log`。**部署约束**：`packages/phone/system/lib64/libjingzhi_service.z.so` 是旧打包副本，增量 `ninja` 只更新 `out/.../shuyuan/jingzhi/` 下的库，不自动回写 `packages/phone`；注入镜像必须用前者。

## 16. 干净全量构建（2026-12-02）

此前所有结论都建立在增量构建上。这一轮把 `out/qemu-loongarch64-linux` 整个挪走，从零跑全量：10834 个目标，约 40 分钟，`FULL_BUILD_RC=0`。

从零产出的镜像直接满足三件事，不需要任何事后处理：

```text
/system/bin/sa_main            → samain_exec
/system/bin/init               → init_exec
/system/bin/shuyuan_status     → shuyuan_client_exec
/system/bin/shuyuan_demo_client→ shuyuan_client_exec
vendor /etc/fstab.qemu...      → vendor_etc_file
/system/etc/selinux/config     → SELINUX=enforcing
策略体积                        → 502,971 B（developer/policy.31）
```

**但这轮起机先失败了一次，值得记下来。** 全量镜像第一次启动时 `demo exit 11`、`guard exit 27`：这轮五层到 41.5s 才 `ServiceStart`，demo 36.5s 就起，`iface_cast<IJianguanService>` 拿到空代理，直接退出；guard 等不到 demo 创建的 `T-2001`，120s 后超时。**问题不在构建，而在客户端仍靠固定延时启动**——`shuyuan_status` 早就改成自己轮询，demo 和 guard 没有。

两处修复：

- demo 开跑前先轮询等五个 SA 全部可见（2s 一轮，120s 超时）；拿不到就带着阶段码 10 退出。
- guard 的等待条件从“任务存在”改成“任务存在且状态为 `done`”——只等存在会在任务还是 `pending` 时读状态，把正常中间态误判成“被污染”（第一次修完就是这样拿到 37 的）。

修完重建（增量）再起机，证据 `/root/oh/out/loong-smoke.yDyp6Z`：

```text
samgr.ready 94.5s → lingtai 94.7s → status 99.9s → demo 101.9s → guard 107.0s
status exit 0 (107.0s) / demo exit 0 (107.0s) / guard exit 0 (107.6s)
本域 AVC：0
```

**必须说清的边界**：全量构建验证的是“从零能产出正确镜像”，这一条成立；而三客户端端到端通过，是在同一源码树上增量重建后的镜像里拿到的。**修复后的代码没有再跑一次 40 分钟全量**，严格意义上“最终代码的全量镜像端到端”仍差一次复跑。

## 17. P1 专用日志类型 enforcing 落盘（2026-12-03）

P1 的目标不是“能打印”，而是让客户端在 enforcing 下有一个**自己的、可审计的**数据落盘点。实现拆成四块：两个新类型（`shuyuan_log_dir` / `shuyuan_log_file`）、init 在 `samgr.ready` 后 `mkdir /data/shuyuan 0775 root root` 并 `restorecon`、客户端 `AppendRunLog()` 追加写、`file_contexts` 两条标签。

策略踩了三次才过，都是本基线特有的约束：

- `file_type` 属性在本基线**没有声明**，直接写 `type x, file_type` 会报 `attribute file_type is not declared`。
- 裸类型也过不了 `domain.te:157/163` 的两层 neverallow：所有 dir 类型必须挂 `file_attr`，域可访问的文件类型还必须在 `data_file_attr` / `log_file_attr` 等白名单里。最终用 `file_attr, data_file_attr`——注意不是具体类型 `data_file`，`domain.te:257` 只禁写后者。
- `ioctl` 不能只给裸权限：`selinux_check` 要求按 xperm 白名单收敛，补 `allowxperm shuyuan_client shuyuan_log_file:file ioctl { 0x5413 }` 后才通过。

enforcing 冒烟（`SKIP_INJECT=1`，证据 `/root/oh/out/loong-smoke.dWboGu`）：

```text
policy load_policy success
shuyuan_status_native exit code 0
shuyuan_demo_native    exit code 0
shuyuan_guard_native   exit code 0
本域 AVC（scontext 含 shuyuan_client / shuyuan_log_*）：0
```

userdata 镜像里读回的真实落盘内容（root 对应 `/data`）：

```text
/shuyuan/status.log  ts=1796248746 rc=0 present=5 ready=5
```

`/data/shuyuan` 目录 `40775 root root`、文件 `100644 root root`，标签分别是 `shuyuan_log_dir` / `shuyuan_log_file`。总 AVC 46 条全部来自基线服务域（`param_watcher`、`heming/lingtai/jingzhi/lingzhong` 的 console/persist_param/socket 噪声），本次新增类型没有一条拒绝。

**一个刻意保留的边界**：`guard.log` 没有生成。guard 以 UID 2000 运行（这是 P0-2 越权测试的前提），而 `/data/shuyuan` 是 `root:root 0775`，DAC 直接挡住；`AppendRunLog` 失败按设计不影响退出码。也就是说 P1 的落盘证据由 root 身份的 `status` 提供，guard 的证据仍是它的退出码与内核日志，不是日志文件。

## 18. 令终闭环账本与资源清退（2026-12-10）

本轮把 `27-全链路闭环工程约束.md` 的令终部分继续落到代码，验证对象是 `src/foundation/shuyuan/lingzhong/closure/` 与 `lingzhong_service`。

**已验证事实**：

- `TaskLedger`：追加式 WAL、启动重放、TTL 扫描、`UNKNOWN` 超时对账、`DEAD_LETTERED` 终态与列表、4 MiB 快照压缩、压缩前保留 `.archive.1/.archive.2` 两代；主机测试 **182/182 PASS**，17 个 WAL 故障注入模式共 138 项检查全 PASS（含 `ReadArchive` 只读校验、复制归档后重放与 `RestoreWalFile` 离线恢复；`lingzhong/closure/tests/run_host_tests.sh`）。
- `ResourceLedger`：按 `taskId + resourceId` 借还、部分/全量释放、超量冲突、固定回执；类库已加可选追加式 WAL（2026-12-12），服务启动尝试 `resource.wal`；任务终态、TTL 过期、对账超时自动 `ReleaseAll`，终态后的新租约被拒绝。
- x86_64 与 LoongArch64 构建树均编译链接通过；LoongArch64 未跑 QEMU，只到链接。
- QEMU x86_64 `system_Q.img` 同一 userdata 启动两次，demo/raw/typed 六条均 `exit 0`；固定探针从 WAL 读回 `version=4 / executing`，二次启动后 `/data/shuyuan/closure.wal` 为 8,470 B、56 条记录。
- QEMU x86_64 `system_S.img`（资源/TTL 最终版本）三条均 `exit 0`，证据 `/root/oh/qemu_S1.log` 第 1222、1248、1274 行；typed 客户端验证终态释放 16 单位 `gpu-mem`、显式释放 4 单位 `cpu-core` 的回执、持有 8 单位 `gpu-mem` 的 TTL 任务到期后余额归零。
- QEMU x86_64 资源 WAL 单探针跨重启（2026-12-12，`system_T.img` 为 `system_S.img` 替换新 `liblingzhong_service`、`liblingtai_service` 与 typed client 后的测试镜像）：首次启动 typed 客户端创建 `qemu-resource-wal-persist` 并借 7 单位 `gpu-mem`，QEMU 被 `timeout` 终止；第二次启动同一 `userdata_T.img`，服务从 `resource.wal` 重放该租约，typed 客户端读回 7、显式释放、余额归零。两次 demo/raw/typed 三条均 `exit 0`；WAL 记录为 `A -> R`，释放后 `/shuyuan/resource.wal` 1,402 B。证据 `/root/oh/qemu_T4.log`、`/root/oh/qemu_T5.log`。
- QEMU x86_64 启动资源对账 fixture（2026-12-12，`system_U.img` / `userdata_U.img`）：预置 `T-TERM`（任务账本中为 `SUCCEEDED`，持有 5 单位 `gpu-mem`）与 `T-ORPHAN`（任务账本无记录，持有 3 单位 `cpu-core`）。启动后 `resource.wal` 出现两条 `X` 记录，两条租约均被启动对账释放；typed 客户端仍 `exit code : 0`。证据 `/root/oh/qemu_U.log`、`/tmp/resource_U_after.wal`（本地测试产物，未入库）。
- QEMU x86_64 资源 WAL 自动压缩 fixture（2026-12-12，`system_V.img` / `userdata_V.img`）：预置 `T-COMPACT` 的 70,000 条 `A` 记录，`resource.wal` 4,480,000 B；启动时按孤儿租约释放，`ReleaseAll` 追加 `X` 后越过 4 MiB 阈值，按空账本重写并原子替换；typed 客户端随后写入 7 条记录，最终 `resource.wal` 701 B；typed 客户端 `exit code : 0`。证据 `/root/oh/qemu_V.log`、`/root/oh/resource_V_after.wal`（本地测试产物，未入库）。
- QEMU x86_64 任务 WAL 自动压缩 fixture（2026-12-12，`system_W.img` / `userdata_W.img`）：预置 `T-BIG` 的 45,365 条历史记录、`closure.wal` 4,480,029 B；服务加载后由 typed 客户端首次追加越过 4 MiB 阈值，按当前任务记录重写并原子替换，最终 `closure.wal` 5,326 B、36 条；`T-BIG` 仍在，version=45365；`shuyuan_demo_test`、`shuyuan_closure_test`、`shuyuan_closure_typed_test` 均 `exit code : 0`。证据 `/root/oh/qemu_W3.log`、`/root/oh/closure_W3_after.wal`（本地测试产物，未入库）。提交 `db15eeb`；`compliance` #142、`host-tests` #6 均 success、0 annotations。
- QEMU x86_64 父目录 `fsync` 回归（2026-12-12，`system_Z.img` / `userdata_Z.img`）：`system_Z` 注入 12-12 重建的 `liblingzhong_service.z.so`；全新 userdata 上 demo/closure/typed/guard 四条均 `exit code : 0`，guard 12 项全 `ok`、`guard_rc=0`；运行后 `closure.wal` 5,353 B、`resource.wal` 701 B。证据 `/root/oh/qemu_Z2.log`。
- QEMU x86_64 压缩路径回归（2026-12-12，`system_Z.img` / `userdata_W2.img`）：预置 `T-BIG` 45,365 条、4,616,124 B；typed 首次追加越过 4 MiB 后最终 `closure.wal` 5,329 B、36 条，`T-BIG` version=45365；demo/closure/typed/guard 四条均 `exit code : 0`，guard 12 项全 `ok`。证据 `/root/oh/qemu_Z3.log`、`/root/oh/closure_Z3_after.wal`（本地测试产物，未入库）。这证明新库在 QEMU ext4 上实际执行了压缩并收缩 WAL；父目录 `fsync` 的失败语义由主机 `LD_PRELOAD` 注入验证，QEMU 侧没有单独捕获 `fsync` 返回值。
- QEMU x86_64 任务读授权与 steps 边界（2026-12-13，`system_CR01.img` / 干净 `userdata_CR01_clean.img`）：`system_CR01` 由 `system_Y.img` 替换本轮重建的 `liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`libheming_service.z.so`、`libheming_interfaces.z.so` 与 `shuyuan_status`；干净 userdata 上 demo/closure/typed/guard 四条均 `exit code : 0`，guard 16 项全 `ok`、`guard_rc=0`。关键负向：非属主 `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 均为 `-4`，`victim_state_intact=ok`；非属主 update/attach/finish/dispatch 均 `-4`，缺失任务 dispatch `-2`；属主本人派发 `0`；`steps` 超过 64 KiB 返回 `-3` 且未产生 collabId。证据 `/root/oh/qemu_CR01_clean.log`、`userdata_CR01_clean.img` 的 `/local/tmp/shuyuan_guard.log`。边界：只证明系统内 uid 2000 的跨属主拒绝，不证明 LAN/多租户隔离；`LingtaiService::GetTaskOwner` / `GetTaskStatus` 仍公开。
- QEMU x86_64 资源授权与终态并发回归（2026-12-13，`system_CR04.img` / 由 `userdata.img` 新复制的 `userdata_CR04_clean2.img`）：`system_CR04` 由 `system_CR01.img` 仅替换重建的 `shuyuan_status`；demo/closure/typed/guard 四条均 `exit code : 0`，guard 21 项全 `ok`、`guard_rc=0`。新增负向：非属主 `AcquireResource` / `GetResourceUnits` 均 `-4`；新增并发：4 轮双线程 `FinishTask` 与 `AcquireResource` 同时起跑，`race_task_setup=ok`、`terminal_acquire_race=ok`、`terminal_race_units_zero=ok`，终态 `done`、余额 0。证据 `/root/oh/qemu_CR04_clean2.log`、`userdata_CR04_clean2.img` 的 `/local/tmp/shuyuan_guard.log`。边界：只覆盖 x86_64 QEMU 4 轮短并发，不是真机长时间压力；`ReleaseResource` 未单独负向；另一次用已使用过的 `userdata_CR01_clean` 复制出的 `userdata_CR04_clean` 运行，typed 因旧 WAL 状态 `exit 32`，不作为 clean 验收。
- QEMU x86_64 资源释放授权回归（2026-12-13，`system_CR05.img` / 由 `userdata.img` 新复制的 `userdata_CR05_clean.img`）：`system_CR05` 由 `system_CR04.img` 仅替换含 `resource_release_denied` 的 `shuyuan_status`；demo/closure/typed/guard 四条均 `exit code : 0`，guard 22 项全 `ok`、`guard_rc=0`。新增负向：非属主 `ReleaseResource` 返回 `-4`；资源借入/查询/释放三项均被属主校验拦住；CR-004 并发三项仍 `ok`。证据 `/root/oh/qemu_CR05_clean.log`、`userdata_CR05_clean.img` 的 `/local/tmp/shuyuan_guard.log`。边界：仍只覆盖 QEMU 4 轮短并发，不是真机长时间压力；`LingtaiService::GetTaskOwner` / `GetTaskStatus` 仍公开。
- QEMU x86_64 task.* 控制动作 fail-closed（2026-12-13，`system_CR06.img` / 由 `userdata.img` 新复制的 `userdata_CR06_clean.img`）：`system_CR06` 由 `system_CR05.img` 替换重建的 `libjingzhi_service.z.so`；`PolicyEngine` 对 `task.dispatch` / `task.finish` 返回 `NEEDS_APPROVAL`，旧桥映射为 PENDING。demo/closure/typed/guard 四条均 `exit code : 0`，guard 22 项全 `ok`、`guard_rc=0`；知止安全核心 `44/44 PASS`。QEMU 进程在 100 秒被 timeout 终止，原因是 `watchdog_service` 重启循环（四条测试在 41 秒前均已退出 0），不是测试失败。证据 `/root/oh/qemu_CR06_clean.log`、`userdata_CR06_clean.img` 的 `/local/tmp/shuyuan_guard.log`、`/tmp/jingzhi_security_cr003.log`。边界：没有审批令牌签发/消费 IPC 与 UI，`task.*` 现在停在 PENDING，不可执行；不是完整 CR-003 闭环。
- QEMU x86_64 CR-010 统一写网关（2026-12-13，`system_CR11.img` / 由 `userdata.img` 新复制的 `userdata_CR11_clean7.img` + `clean8`）：`system_CR11` 由 `system_CR10.img` 复制后替换 `liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`libjingzhi_service.z.so`、`shuyuan_status`。令终新增 `EnforceWriteOwnership(taskId, verb, approvalId)`，`AttachTask` / `SetTaskDeadline` / `TransitionTask` / `AcquireResource` / `ReleaseResource` 全部先过网关；接口尾部追加 `ATTACH_TASK_WITH_APPROVAL=13` / `SET_TASK_DEADLINE_WITH_APPROVAL=14` / `TRANSITION_TASK_WITH_APPROVAL=15`，旧主体抽 `*Internal` 复用。敬止白名单与 `task.*` 映射扩到 `attach` / `deadline` / `transition` / `resource`，host 56/56。clean7 六项：`cr010_attach_no_token_denied=ok`（`-4`）、`cr010_action_mismatch_denied=ok`（`-4`）、`cr010_attach_ok=ok`（`0`）、`cr010_attach_replay_denied=ok`（`-4`）、`cr010_deadline_ok=ok`（`0`）、`cr010_deadline_replay_denied=ok`（`-4`）；clean8 补四项：`cr010_transition_no_token_denied=ok`（`-4`）、`cr010_transition_mismatch_denied=ok`（`-4`）、`cr010_transition_ok=ok`（`0`、`state=PLANNING`）、`cr010_transition_replay_denied=ok`（`-4`）；十项全 `ok`，V2 六项仍全 `ok`、`result=PASS`；approver 五条批准 `ret=0`；demo/closure/typed/guard/approver/cross_owner 六条 `exit code : 0`，guard 25 项全 `ok`。边界：资源动作无 `*WithApproval` 变体，特权跨属主恒 `-4`；灵台未登记任务对特权放行是受信管理面边界（2026-12-23 已补洞：灵台 `NOT_FOUND` 回查令终本地账本属主，跨属主/不可解析走审批，灵台不可达 `SHUYUAN_ERR_IPC` fail-closed；见 `SECURITY_MODEL.md` INV-46）。曾临时写 `/data/shuyuan_transition_debug.log` 定位 typed `exit 28`，clean7 已移除并复验不存在。证据 `/root/oh/qemu_CR11_clean7.log`、`/root/oh/qemu_CR11_clean8.log`、`userdata_CR11_clean8.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/local/tmp/shuyuan_guard.log`、`/local/tmp/shuyuan_cross_owner.log`。
- QEMU x86_64 审批 TTL 过期（2026-12-13，`system_CR11.img` / 由 `userdata.img` 新复制的 `userdata_CR11_clean10.img`）：root 建 T4 并挂接，system 申请 `deadline:T4`、root 批准；system 等 320 秒后再消费，`SetTaskDeadlineWithApproval(T4)` 返回 `-4`，`ttl_expired_approval_denied=ok`、`[shuyuan-ttl] result=PASS`。同轮十项 CR-010、六项 V2 仍全 `ok`，approver 六条批准 `ret=0`，demo/closure/typed/guard/approver/cross_owner 六条 `exit 0`（cross_owner 365 秒）。首轮 clean9 因 `status_client` 未转发 `--ttl-expiry-probe` 被当普通状态查询（`ttl_probe_rc=0` 但无断言）；同轮 root 批准循环从下标 4 起步，T4 加入后把 `subject` 当凭证（`ret=-2`），改为按 `apr_` 前缀筛选后通过。证据 `/root/oh/qemu_CR11_clean10.log`、`userdata_CR11_clean10.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_diag.log`。
- QEMU x86_64 CR-005 V2 放行通道（2026-12-13，`system_CR10.img` / 由 `userdata.img` 新复制的 `userdata_CR10_clean2.img`）：`system_CR10` 由 `system_CR09.img` 替换重建的 `libheming_service.z.so`、`libheming_interfaces.z.so`、`liblingzhong_service.z.so`、`liblingzhong_interfaces.z.so`、`shuyuan_status`，并更新 `shuyuan_approver_delay.sh` / `shuyuan_cross_owner_delay.sh`。接口尾部追加 `DISPATCH_PLAN_WITH_APPROVAL=4`、`FINISH_TASK_WITH_APPROVAL=12`；服务在“特权且非属主”时按 `uid:<caller>` + `dispatch:<planId>` / `finish:<taskId>` 调敬止消费凭证。设备三段式（root 20s 建 T1/T2；system 32s 先跑无凭证负向，再申请两张凭证；root 轮询批准；system 消费）：`no_token_probe_rc=0`（派发/收口各 `-4`）、`request action=dispatch:… verdict=2` 与 `finish`、`approve ret=0` ×2、`mismatch dispatch T2 ret=-4`、`approved dispatch T1 ret=0 collab=C-3003`、`replay dispatch ret=-4`、`approved finish ret=0 state=done`、`replay finish ret=-4`，六项全 `ok`、`result=PASS`；approver 自检五项 `ok`；demo/closure/typed/guard 四条 `exit code : 0`，guard 25 项全 `ok`、0 `FAIL`、`own_dispatch_ret=0`。边界：只覆盖和鸣派发与令终收口，灵台状态机宏观拦截未接；审批人仍只有 root；审批存储仅内存；TTL 过期与降级伪造的设备侧负向未跑。复用 `userdata_CR09_clean5.img` 时 typed `exit 32`，换新复制 userdata 后全 0。证据 `/root/oh/qemu_CR10_clean2.log`、`userdata_CR10_clean2.img` 的 `/local/tmp/shuyuan_guard.log`、`/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_diag.log`。
- QEMU x86_64 执行层特权跨属主收窄（2026-12-13，`system_CR09.img` / 由 `userdata.img` 新复制的 `userdata_CR09_clean5.img`）：`system_CR09` 由 `system_CR08.img` 替换重建的 `liblingzhong_service.z.so`、`libheming_service.z.so`、`shuyuan_status`，并注入 `shuyuan_cross_owner.cfg`（`uid: 1000`、`once`）与两个延时脚本。结果：root `--create-root-task` 输出 `owner_finish_ok=ok`（收口自己的任务 `ret=0 state=done`）；system `--cross-owner-probe` 对 root 的任务 `cross dispatch ret=-4`、`cross finish ret=-4`、`result=PASS`；demo/closure/typed/guard 四条 `exit code : 0`，guard 25 项全 `ok`、无 `FAIL`；approver 五项仍全 `ok`、`approver_rc=0`。边界：这是 fail-closed，带凭证放行通道未实现，不能写成“审批已生效”。注入踩坑：init 的 `path` 必须落 `/system/bin/`（放 `/system/etc/init/` 报 `pathArgs invalid`）；`/data/local/tmp` 属主 2000，system 写不进去，system 侧日志落 `/data` 根。证据 `/root/oh/qemu_CR09_clean5.log`、`userdata_CR09_clean5.img` 的 `/local/tmp/shuyuan_cross_owner.log`、`/data/shuyuan_cross_owner_probe.log`。
- QEMU x86_64 审批人工具与正向探针（2026-12-13，`system_CR08.img` / 由 `userdata.img` 新复制的 `userdata_CR08_clean2.img`）：`system_CR08` 由 `system_CR07.img` 替换重建的 `shuyuan_status`，并注入 `shuyuan_approver.cfg`（`uid: root`、`once`）与 `shuyuan_approver_delay.sh`。root 下 `shuyuan_status --approval-probe` 跑完整回路：`request_pending`、`unconfirmed_still_pending`、`approve_ok`、`consume_allow`、`replay_denied` 五项全 `ok`，`approver_rc=0`；demo/closure/typed/guard 四条 `exit code : 0`，guard 25 项全 `ok`、无 `FAIL`。证据 `/root/oh/qemu_CR08_clean2.log`、`userdata_CR08_clean2.img` 的 `/local/tmp/shuyuan_approver.log`、`/tmp/shuyuan_approver_cr08b.log`。边界：root 自请自批，不是跨 UID 审批；只证明审批 IPC 与一次性凭证在设备上成立，不证明执行路径已强制审批（CR-005 仍开放）。首版探针从 `argv[1]` 扫描参数，漏掉 `--approval-probe` 返回 `rc=69`，改为从 `argv[0]` 扫描后通过。
- QEMU x86_64 task.* 审批 IPC（2026-12-13，`system_CR07.img` / 由 `userdata.img` 新复制的 `userdata_CR07_clean.img`）：`system_CR07` 由 `system_CR06.img` 替换重建的 `libjingzhi_service.z.so`、`libjingzhi_interfaces.z.so`、`shuyuan_status`、`shuyuan_demo_client`；接口新增 `REQUEST_APPROVAL` / `APPROVE` / `PRE_AUTHORIZE_WITH_APPROVAL`，审批方法追加在 `IJingzhiService` 末尾以保持既有虚表槽位。demo/closure/typed/guard 四条均 `exit code : 0`；guard 25 项全 `ok`、无 `FAIL`：`approval_request_untrusted_denied=ok`、`approve_ret=-4`（`approval_approve_non_root_denied=ok`）、`approval_consume_untrusted_denied=ok`；知止安全核心 `56/56 PASS`。证据 `/root/oh/qemu_CR07_clean.log`、`userdata_CR07_clean.img` 的 `/local/tmp/shuyuan_guard.log`、`/tmp/shuyuan_guard_cr07.log`。边界：设备侧只验证非特权身份的负向路径；root 审批 → system 消费的正向链路只在主机测试跑通，未在 QEMU 里跑；审批存储仅内存、无审批 UI。首轮试跑 `shuyuan_demo_test exit 139` 是接口方法插在中间导致旧 demo 虚表错位，重排为尾部追加并重建后消除。
- QEMU x86_64 任务 WAL 归档（2026-12-12，`system_Zarch.img` / `userdata_Zarch.img`）：预置 4,480,759 B 任务 WAL（45,365 条 `T-BIG` 加 6 条重启探针记录）与 701 B `resource.wal`；typed 客户端追加越过 4 MiB 后，`/shuyuan/closure.wal` 4,806 B、`/shuyuan/closure.wal.archive.1` 4,480,885 B、`.archive.2` 不存在；demo/closure/typed/guard 四条均 `exit code : 0`，guard 整体 PASS。证据 `/root/oh/qemu_Zarch_final.log`、首次启动后的 `userdata_Zarch_evidence.img`。2026-12-13 用含 `ReadArchive` 的新库在 `system_Zrestore` / `userdata_Zrestore` 上复跑同一 fixture，尺寸复现为 4,806 B / 4,480,885 B / 无 `.archive.2`，`resource.wal` 1,402 B，四条测试仍 exit 0（`/root/oh/qemu_Zrestore.log`）。这证明归档在 QEMU ext4 上实际生成并保留，且新库未破坏归档路径；但不能替代服务级自动恢复或掉电/崩溃恢复演练，归档也不参与启动重放。

**必须保留的边界**：

- 资源账本类库已有可选 WAL、服务接线与主机测试；启动时对“终态残留租约”和“任务账本中已不存在的孤儿租约”做一次扫描释放，并已用 QEMU fixture 验到两条 `X` 记录；TTL 线程每约 30 秒做一次周期对账。WAL 部分写、追加/压缩 `fsync`、`rename`、父目录 `fsync` 已做主机注入；QEMU `system_Z` 验到压缩实际执行并收缩，但父目录 `fsync` 返回值未在 QEMU 单独观测。真实掉电/内核崩溃仍未做；资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败已做主机注入；“服务重启归零”不再是当前事实。
- 任务 WAL 归档已在主机侧补 `ReadArchive` 只读校验、“复制 `.archive.1` 为 `.recovered` 后由新账本重放”的恢复演练，以及 `RestoreWalFile` 离线替换 API；QEMU 只证明 ext4 上生成 `.archive.1` 并保留两代。归档不是审计链，不参与启动重放；服务级自动替换和真实掉电/崩溃后的恢复仍未做，不能把“有归档副本 + 主机离线恢复”写成“可任意自动恢复”。
- QEMU 镜像仍是“复制既有 `system_P/S` 镜像 + `debugfs` 替换库/二进制”的手工路径，不是完整 `system.img` 构建产物；完整构建仍被 `faultloggerd` 的 Rust `rustc_demangle` 版本不兼容挡住。
- typed 客户端仍手动推进 `PLANNING -> EXECUTING -> VERIFYING -> SUCCEEDED`，没有接知止审批、百工执行回执、和鸣结果校验。
- 3A6000 真机未运行；LoongArch64 结论只覆盖编译链接。

## 19. 首个受治理能力闭环：百工 file.read（2026-12-13）

- 产品/架构：`qemu-x86_64-linux-min`，q35 QEMU；`system_baigong3.img` 由 `system_CR15_wg3d.img` 复制，替换知止服务/接口库，注入 `shuyuan_baigong` 与 init cfg；userdata 从 `userdata_CR15_clean0.img` 新复制。
- 主链路：灵台建任务/挂接 → 知止 `AuthorizeToolCall` → 和鸣属主派发 → 百工受限 `file.read` → 令终 `FinishTask` → 知止审计；最终 `result=PASS`，任务 `T-1797179011818660-151-1`，approval `apr_1a0d7c4b0e0a5c1e`，私有文件 34 B、内容 SHA-256 `26a0da88...`。
- 负向全部在设备上出现：无审批 `PENDING`、未确认 `PENDING`、重放 `DENY`、`shell.exec` `DENY`、路径/摘要错配 `DENY`、`file.read` 头 + shell 摘要伪装 `DENY`。
- 主机安全核心 `total=70 failed=0`；`shuyuan_guard_test` 在保留旧 `shuyuan_status` 二进制的镜像上 `exit code : 0`，不再 segfault。
- ABI 回归：首版把 `AuthorizeToolCall` 插在 `IsReady` 后，旧 `shuyuan_status` 虚表槽位错位并在 `libutils.z.so` segfault；移到 `IJingzhiService` 末尾并重建后消除。证据 `qemu-baigong-prefix.log` vs `qemu-baigong-fix.log`。
- 基线对照：`qemu-base-check.log`（未替换知止库）仍有 `shuyuan_closure_typed_test exit 32`；`qemu-baigong-fix.log` 同样有，说明该退出码不是本轮引入，而是旧 userdata 状态污染。百工本身 `uid=0 failed=0`、`result=PASS`。
- 完整说明、命令、哈希与边界见 [`42-百工首个受治理能力闭环.md`](42-百工首个受治理能力闭环.md)；证据目录 [`evidence/2026-12-13-baigong-file-read/`](evidence/2026-12-13-baigong-file-read/)。
- 未证明：跨 UID 审批人分离、审批持久化/UI、审计 WORM、完整百工目录、真实掉电/崩溃、3A6000 真机。不得把本轮写成“AgentOS 真机完成”。

## 20. 结构化授权任务属主绑定（2026-12-14）

- 产品/架构：`system_baigong5.img` 从 `system_baigong4.img` 复制，替换带 `TaskOwnerLookup` + fail-closed 默认的 `libjingzhi_service.z.so`（133,648 B，SHA-256 `edf3e630...`）、修正日志路径的 `shuyuan_owner_system.sh`；userdata 从 `userdata_CR15_clean0.img` 新复制为 `userdata_baigong_owner4.img`（运行前 `ad226f73...`，运行后含日志 `762a7e67...`）。
- 正向：百工 `file.read` 主链路仍 `[shuyuan-baigong] result=PASS`，任务 `T-1797181595664726-157-2`，approval `apr_e529e8e757db29eb`，私有文件 34 B。
- 负向：system(1000) 对 root 的 T1 调 `AuthorizeToolCall(file.read,T1)`，`ret=0 verdict=1 reason=task owner mismatch`；断言 `structured_cross_owner_denied=ok`。
- 同轮 `cross_owner_dispatch_denied=ok`、`cross_owner_finish_denied=ok`、`owner-root rc=0`、`owner-system rc=0`、`shuyuan_guard_test exit code : 0`；日志 `qemu-owner4.log`，证据目录 [`evidence/2026-12-14-structured-task-owner/`](evidence/2026-12-14-structured-task-owner/)。
- 主机 `73/73`：在 owner missing/mismatch 之外新增 `structured_task_owner_unconfigured_denied`，证明未注入 `TaskOwnerLookup` 时不会静默跳过。
- 提交 `0451c03`、`04dc9c6`、`74ab2d2`、`8dcd3a8`、`2986792`；CI `compliance` #172/#173 success、`host-tests` #16/#17 success。最新 #173（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49138986061`）、#17（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49138986125`，security + closure）。
- 边界：root 自批、审批持久化/UI、审计 WORM、`subject` 强身份、3A6000 真机仍未证明；审批人分离已由 §21 补强，但仍只有 root 一个审批 UID。详见 [`42-百工首个受治理能力闭环.md`](42-百工首个受治理能力闭环.md) §5.1 与 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) CR-012。

## 21. 结构化授权审批人分离（2026-12-14）

- 产品/架构：`system_baigong8.img` 从 `system_baigong7.img` 复制，替换 `shuyuan_status`（94,256 B，SHA-256 `28fa1ca2...`）和 `shuyuan_baigong`（51,744 B，SHA-256 `49e767e1...`，仅注释修正后重建）；`libjingzhi_service.z.so` 仍为 5.1 的 fail-closed 版（133,648 B，SHA-256 `edf3e630...`）；userdata 由 `scripts/qemu-clean-userdata.sh` 从 `userdata_CR15_clean0.img` 生成 `userdata_baigong_owner10.img`（删除旧 WAL/marker；运行前 `c75bbc5f...`，运行后含日志 `0357b223...`）。
- 正向：system(1000) 建自己所属任务 `T-1797187728770524-158-7`，申请私有 `file.read` 得到 `PENDING` + `apr_c0c444a363a6d7e9`；system 自批返回 `-4`；root 独立 `Approve` 返回 `0`；system 消费返回 `verdict=ALLOW reason=approval consumed, approver uid=0`，读取 `private.txt` 34 B、SHA-256 `26a0da88...`；重放返回 `DENY reason=unknown approval id`。
- 负向：root 用自己 UID 消费 system 的已批准凭证，返回 `verdict=DENY reason=task owner mismatch`；root 不能替 system 执行，证明“审批人不等于执行人”。
- 百工同一轮复跑：`shuyuan_baigong exit code : 0`、`result=PASS`、`baigong_shell_denied=ok`、`baigong_disguise_denied=ok`；干净 userdata 下 `shuyuan_closure_typed_test exit code : 0`（不再因旧 WAL 报 exit 32）。
- 断言：`structured_request_pending=ok`、`structured_system_self_approve_denied=ok`、`structured_root_approve_ok=ok`、`structured_root_cannot_consume_other_task=ok`、`structured_cross_uid_approval_allow=ok`、`structured_cross_uid_read_ok=ok`、`structured_cross_uid_replay_denied=ok`；`owner-root rc=0`、`owner-system rc=0`、guard exit 0；跨属主负向 `structured_cross_owner_denied=ok`。
- 证据 [`evidence/2026-12-14-structured-approver-separation/`](evidence/2026-12-14-structured-approver-separation/)（`qemu-owner10.log`、`baigong-result.log`、三段式日志、`SHA256SUMS`）。
- CI：`compliance` #175（run `49149636679`）success；`host-tests` 未因本提交触发（workflow 路径不含 `jingzhi/security/**`），本地 `73/73`。
- 边界：只证明 system 申请 / root 批准 / system 消费；未证明多级审批、双人规则、审批 UI、持久化/外部锚定，root 仍是唯一审批 UID。

## 22. 灵台 PENDING 锁（2026-12-14）

- 产品/架构：`system_pending_lock12.img` 从 `system_pending_lock11.img` 复制，替换 `liblingtai_service.z.so`（51,968 B，SHA-256 `ced66555...`）、`shuyuan_baigong`（51,816 B，`ddc2d355...`）、`shuyuan_closure_typed_client`（30,224 B，`7d5f6d7e...`）、`libjingzhi_service.z.so`（135,024 B，`34735fd6...`）；`libheming_service.z.so` 57,520 B、`e5c442e0...`；`shuyuan_status` 95,576 B、`bdb11981...`。
- 状态锁：知止 `AuthorizeToolCall` 在 `PENDING` 时回写灵台 `pending_approval`；只有“持凭证消费后的 `ALLOW`”回写 `approved`，公开 `file.read` 的 `ALLOW` 不落 `approved`，不会清掉其他待批申请的锁；回写失败 fail-closed。和鸣 `DispatchPlan` / `DispatchPlanWithApproval` 在属主校验后查询任务状态，`pending_approval` 返回 `-4`，查询失败也拒绝；灵台 `UpdateTaskStatus` 对 `pending_approval` 加锁，只允许转为 `approved` 或终止态，重复置 `pending_approval` 幂等。
- 正向/负向：system(1000) 申请 `file.read` 得到 `PENDING` + `apr_1c54bb38e70f498e`；system 自批 `-4`；此时 `DispatchPlan` 返回 `-4`（`structured_pending_dispatch_denied=ok`）；root 批准 `0`、root 消费 `DENY task owner mismatch`；system 消费 `ALLOW` 后读取 34 B、SHA-256 `26a0da88...`，`DispatchPlan` 返回 `0` / `collab=C-3003`（`structured_post_approval_dispatch_ok=ok`）；重放 `DENY unknown approval id`。
- 百工同一轮：`shuyuan_baigong exit code : 0`、`result=PASS`、`failed=0`、`baigong_shell_denied=ok`、`baigong_disguise_denied=ok`；`shuyuan_closure_typed_test exit code : 0`、`shuyuan_guard_test exit code : 0`、`owner-root/owner-system rc=0`；无 `Kernel panic`。
- 证据 [`evidence/2026-12-14-lingtai-pending-lock/`](evidence/2026-12-14-lingtai-pending-lock/)（`qemu-owner11.log`、`baigong-result.log`、三段式日志、`guard.log`、`SHA256SUMS`）。
- 边界：第一版只封 `pending_approval`；未申请审批的 `pending` 普通任务仍可派发，公开 `file.read` 的 `ALLOW` 不落 `approved`，完整能力声明/白名单未做；root/system 特权管理面仍可置 `approved`；审批人仍只有 root 一个 UID；状态查询与派发是两次独立 IPC，存在 TOCTOU 窗口；无多级审批、双人规则、审批 UI、持久化/外部锚定。另修了两处测试启动时序（百工就绪 60 秒重试、typed 等待 SA 60 秒），不是安全策略变更。

## 23. 灵台派发预占：TOCTOU 收口（2026-12-14）

- 产品/架构：`system_dispatch_atomic14.img` 由 `system_pending_lock12.img` 复制，用 `scripts/qemu-inject-shuyuan.sh` 注入 7 个产物（写后 `dump` 回读 `cmp` 逐字节校验）：`liblingtai_service.z.so` 57,560 B `ac972922...`、`liblingtai_interfaces.z.so` 27,336 B `f2457ca9...`、`libheming_service.z.so` 58,520 B `4bfd8275...`、`libheming_interfaces.z.so` 21,544 B `2be02360...`、`shuyuan_status` 97,216 B `e7e847b1...`、`shuyuan_baigong` 51,816 B `66d144f6...`、`shuyuan_closure_typed_client` 30,224 B `fb61757b...`。userdata `userdata_dispatch_atomic20.img`（运行前 `cc44db6e...`、运行后 `aa223d50...`）由 `scripts/qemu-clean-userdata.sh` 从 `userdata_CR15_clean0.img` 生成。
- 接口：`ILingtaiService` 尾部追加 `BEGIN_DISPATCH=9` / `ABORT_DISPATCH=10`，不改既有槽位；两个方法只对 root / system 开放。灵台在同一 `mutex_` 内完成“校验 + 置 `dispatched` + 记 `collabId` + 记预占前状态”，`AbortDispatch` 按 `collabId` 精确回滚。
- 判定：任务不存在 `-2`；`pending_approval` `-4`；终态 `-7`；同一 `collabId` 重试 `0`；不同 `collabId` `-7`。和鸣删除状态预检，改为“本地占位 → 原子预占 → 失败撤回”，派发资格的唯一判定点变成灵台；带审批路径先消费凭证再预占，预占失败即作废该凭证且不派发。
- 设备断言（全部 `ok`）：`structured_pending_dispatch_denied`（`-4`）、`dispatch_reserve_ok`（`0`）、`dispatch_double_reserve_denied`（`-7`）、`dispatch_wrong_abort_denied`（`-7`）、`dispatch_abort_ok`（`0`）、`structured_post_approval_dispatch_ok`（`0` / `C-3005`）、`structured_redispatch_denied`（`-7`）。
- 同轮回归：任务 `T-1797236774193692-182-1`、凭证 `apr_df49e21926817a9e`；读取 34 B、SHA-256 `26a0da88...`；`v2-probe` CR-010 十项 + V2 全部 `ok`；百工 `T-1797237127901443-182-4` / `C-3002` / `failed=0` / `result=PASS`；`shuyuan_baigong`、`owner-root`、`owner-system`、`approver`、`typed`、`guard`、`demo` 均 `exit 0`；无 `Kernel panic`。旧版 `shuyuan_closure_test`（uid 1100）`exit 10`，与上一轮基线一致，未计入通过项。
- 证据 [`evidence/2026-12-14-lingtai-dispatch-reservation/`](evidence/2026-12-14-lingtai-dispatch-reservation/)（`qemu-dispatch-atomic.log`、三段式日志、`cross-owner-probe.log`、`v2-probe.log`、`baigong-result.log`、`guard.log`、`SHA256SUMS`）。
- 边界：审批消费与派发预占仍是两次跨 SA 调用，无两阶段提交；预占失败只作废凭证、不误放行，但无事务回滚。`AbortDispatch` 仅被探针覆盖。任务表与预占状态在内存，重启清空。未申请审批的 `pending` 任务仍可派发。仍是 QEMU x86_64。

## 24. 派发锚定：执行前校验派发归属（2026-12-14）

- 起因：第 23 节关的是“派发资格怎么判”，没管“派发是否必须存在”。核对 `shuyuan_baigong` 发现 `PrepareTask` 把 `DispatchPlan` 返回的 `collabId` 丢掉了，执行路径只调知止——**和鸣派发对执行没有任何约束力**，拿到有效凭证即可跳过派发直接读。
- 产品/架构：`system_dispatch_verify15.img` 由 `system_dispatch_atomic14.img` 复制，用 `scripts/qemu-inject-shuyuan.sh` 注入 7 个产物（写后 `dump` 回读 `cmp`）：`liblingtai_service.z.so` 59,152 B `f92c9b95...`、`liblingtai_interfaces.z.so` 28,296 B `c24dcc36...`、`libheming_service.z.so` 58,520 B `5294329c...`、`libheming_interfaces.z.so` 21,544 B `2be02360...`、`shuyuan_status` 97,656 B `8181869d...`、`shuyuan_baigong` 56,224 B `bb63ad3f...`、`shuyuan_closure_typed_client` 30,224 B `249853de...`。userdata `userdata_dispatch_verify21.img`（运行前 `77d487dd...`、运行后 `4557b611...`）由 `scripts/qemu-clean-userdata.sh` 从 `userdata_CR15_clean0.img` 生成。
- 接口：`ILingtaiService` 尾部追加 `VERIFY_DISPATCH=11`，判定为“`dispatchCollab` 与入参一致且任务未进终态”；不存在 `-2`、`collabId` 空 `-3`、非特权 `-4`、不匹配或已收口 `-7`、匹配 `0`。
- 实现陷阱：第一版按 `status == "dispatched"` 判，会在“先派发、后消费审批”的百工路径上把合法执行拒掉——知止消费后会把状态改写成 `approved`。改为看独立字段 `dispatchCollab` + 终态判断，**在构建前改掉，没有靠设备撞出来**。
- 执行顺序：百工收敛到 `ExecuteRead`，固定为 `VerifyDispatch` → 知止授权 → 读取；错 `collabId` 在第一道闸返回（stage=1），不会消耗刚批准的凭证。
- 设备断言（全部 `ok`）：`baigong_undispatched_execute_denied`（只立案+挂接不派发，`-7` stage=1，任务 `T-1797241646102687-183-8`）、`baigong_wrong_collab_denied`（`-7` stage=1）、`baigong_execute_allow`（随后仍读到 34 B、`26a0da88...`）、`dispatch_verify_ok`（`0`，`T-1797241642249107-183-1` / `C-3004`）、`dispatch_verify_wrong_denied`（`-7`）。
- 同轮回归：百工 17 项全 `ok`、`failed=0`、`result=PASS`；`structured-consume` / `cross-owner-probe` / `v2-probe` 全 `ok`；`baigong`、`owner-root`、`owner-system`、`approver`、`typed`、`guard`、`demo`、`closure_test` 均 `exit 0`；无 `Kernel panic`。
- 镜像完整性：另跑本地脚本把镜像内 7 个产物 `dump` 到临时目录与构建目录逐字节比对，7/7 `match`——不依赖注入脚本自己的打印。
- 本轮未覆盖：QEMU 以 `timeout 285s` 截断，停在 `ttl-expiry-probe` 的 320 秒 `sleep` 上，**TTL 过期没有在本轮重跑**，沿用 `c05d9ca` 的 clean10 证据。
- 证据 [`evidence/2026-12-14-dispatch-verify-anchor/`](evidence/2026-12-14-dispatch-verify-anchor/)（`qemu-dispatch-verify.log`、三段式日志、`cross-owner-probe.log`、`v2-probe.log`、`baigong-result.log`、`SHA256SUMS`）。
- 边界：`VerifyDispatch` 只回答派发归属，不放行也不消费凭证；`collabId` 是 `C-30xx` 顺序值、可猜，动作门槛仍靠知止的 action+resource+digest 绑定；派发关系在内存；只覆盖百工这一个执行入口，新增执行器必须同样接入；`subject` 仍是自报值（CR-014）。仍是 QEMU x86_64。

## 25. 审计入口身份盖章 + 旧客户端 ABI 回归（2026-12-14）

- 起因：核 CR-014 时读源码，发现上一版的结论是错的——`AuthorizeToolCall` 对非特权调用方直接 `VERDICT_DENY`（`reason="untrusted caller uid=..."`），**非特权根本走不到 `subject` 使用点**；真正没有门的是 `Audit(const std::string&)`，它只做空串检查，任何 uid 都能往哈希链追加任意文本，且不留调用方身份。
- 产品改动：`JingzhiService::Audit` 拒绝 `uid:` 自报前缀（`-4`），再由服务端按 `IPCSkeleton::GetCallingUid/Pid` 盖章成 `uid:<uid> pid:<pid> <原文>`；`IJingzhiService` 尾部追加 `GET_AUDIT_TAIL = 8` / `GetAuditTail(limit, lines)`，只接受 root，`limit<=0` → `-3`，上限 64 条，返回 `<hash 前 16 位> <decision> <resource>` 按行拼接。
- 注入脚本同步修正：`scripts/qemu-inject-shuyuan.sh` 与 `scripts/qemu-verify-image.sh` 原先都不含 `jingzhi` 两个产物——**知止的改动根本没进镜像**，只是靠上一版镜像里恰好是同期构建。本轮补进两份脚本，产物数 7 → 9。
- 镜像：`system_audit_stamp17.img` 104,857,600 B `8ede3770...`（由 `system_dispatch_verify15.img` + 9 个产物注入，`qemu-verify-image.sh` 9/9 `match`）；`userdata_audit17.img` 运行前 `1e13a062...`。ABI 轮用 `system_abi_regress16.img` 104,857,600 B `f3d351b7...`（同上，仅把 `/system/bin/shuyuan_status` 换回 `system_dispatch_atomic14.img` 里的旧二进制 97,216 B `e7e847b1...`，写后 `dump` + `cmp` 校验一致）；`userdata_abi16.img` 运行前 `86d4532e...`。
- 全量轮断言：`baigong_audit=ok`、`baigong_audit_stamped=ok ret=0 lines=8`；`audit_tail` 末行原文 `598b91b5412d2a9b recorded uid:0 pid:135 baigong probe task=T-1797243114383767-181-3 result=PASS`；百工其余 17 项全 `ok`、`failed=0`、`result=PASS`；`structured-consume` / `cross-owner-probe` / `v2-probe` 全 `ok`；`baigong`、`owner-root`、`owner-system`、`approver`、`typed`、`guard`、`demo`、`closure_test`、`wg3d-smoke` 均 `exit 0`；无 `segfault`、无 `Kernel panic`。
- guard 侧：失败项按编号返回退出码，57 = `audit_forged_uid_denied`、58 = `audit_write_allowed`、59 = `audit_tail_non_root_denied`；`shuyuan_guard_test exit 0` 即三项全过（stdout 不进内核日志，故以退出码为准）。
- ABI 轮（旧 10 槽客户端 + 新 11 槽库）：`structured` / `cross-owner` / `v2` 三份探针 `result=PASS`，`shuyuan_baigong`、`shuyuan_closure_typed_test`、`shuyuan_guard_test` 等七个进程 `exit 0`，无 `segfault`。这一轮补上了上一版明确标注“只按只追加规则推断、没做旧客户端回归”的空缺。
- 构建侧备注（非本仓改动）：本次 `gn gen` 在 `out/qemu-x86_64-linux/toolchain.ninja` 里生成了一条自指 stamp 边（`build obj/base/security/access_token/.../permission_definition_check.stamp: stamp <自身>`），ninja 报 `multiple rules generate`。确认全图仅此一条、语义为空依赖后删掉该行再构建；源码与 BUILD.gn 未改。
- 证据 [`evidence/2026-12-14-audit-identity/`](evidence/2026-12-14-audit-identity/)（`qemu-audit-stamp.log`、`qemu-abi-regress.log`、`baigong-result.log`、`abi-*.log`、`SHA256SUMS`）。
- 边界：盖章解决“归属”不解决“内容真实”，调用方仍可写任意文本；审计链仍是内存实现，无 WORM/外部锚定（**落盘与启动回放已在第 26 节补上**）；`GetAuditTail` 只对 root 开放，UI 侧取证入口未做；`subject` 仍自报（CR-014 已收窄，仅受信面内）。仍是 QEMU x86_64。

## 26. 审计链落盘 + 启动回放 + 篡改即拒（2026-12-14）

- 起因：第 25 节之后还剩一条最容易被利用的边界——**审计链在内存，重启即归零**。攻击者不需要删任何文件，重启一次，“谁在什么时候读过私有文件”的记录自己就没了。本轮把它补成“落盘 + 启动校验回放 + 审计不可信即拒授权”。
- 产品改动（`jingzhi/security/`）：`AuditLog`（`O_APPEND|O_CREAT|O_WRONLY`、`0600`、每条 `fdatasync`）；`SerializeAuditRecord` / `ParseAuditRecord`（14 字段各十六进制编码、`\t` 分隔单行，分隔符与换行进不了记录边界）；`AuditChain::Restore`（先 `VerifyRecords` 再替换内存链）；桥接层 `ConfigureAuditLog` / `AuditFaulty` / `AuditRecordCount`；服务 `OnStart` 建 `/data/shuyuan/jingzhi`（`0700`）并配置 `/data/shuyuan/jingzhi/audit.log`；`GetAuditTail` 行格式加 `seq`，变成 `<seq> <hash 前 16 位> <decision> <resource>`。
- fail-closed 语义：文件不存在 = 全新设备（清链，正常）；文件存在但读不了或校验不过 = `auditFaulty_ = true`，**不覆盖原文件**，`PreAuthorize` / `RequestApproval` / `PreAuthorizeWithApproval` / `AuthorizeToolCall` 一律 `DENY reason="audit log unavailable"`。
- host 测试：新增 `TestAuditPersistence` 15 项（落盘行数与内存一致、最后一行是原文记录、回放后链仍有效且仍可授权、回放后继续追加、篡改一字节即 `faulty` 且拒授权、路径不可写即 `faulty` 且拒授权），`result=PASS total=89 failed=0`。
- 镜像：`system_audit_persist19.img` 104,857,600 B `51eea88c...`（由 `system_dispatch_verify15.img` + 9 个产物注入，`qemu-verify-image.sh` 9/9 `match`）；三次启动各自用一份从 `userdata_CR15_clean0.img` 重做的干净 userdata，绝不复用。
- boot1（全新设备）：`userdata_persist19_boot1.img` 运行前 `de9d23df...`；`audit_boot_seq=0`、`baigong_audit_boot_read=ok`、百工 19 项全 `ok`、`result=PASS`；`/shuyuan/jingzhi/audit.log` 37,026 B、55 行（seq 0–54）。
- boot2（原样回填 boot1 的 `audit.log`，uid/gid 1000、`0600`、写入后 `cat` 回读 `cmp` 字节一致）：`audit_boot_seq=55`、`baigong_audit_boot_read=ok`、百工 19 项全 `ok`、`result=PASS`；`audit.log` 续到 74,206 B、110 行。`55` 正好是 boot1 最后一条 54 的下一条，证明回放的是磁盘上那条链，而不是重启后又从 0 起一条。
- boot3（把第 1 条 `resource` 字段首字符改掉一位，保持字段合法）：`audit_boot_seq=-1`、`baigong_audit_boot_read=FAIL`、首条授权 `baigong_public_read_allow=FAIL ret=-4 v=1 bytes=0 reason=audit log unavailable`、`baigong_private_request_pending=FAIL audit log unavailable`、`result=FAIL`——这轮的 `FAIL` 是**预期结果**，判定看那行 `reason` 而不是退出码；篡改文件 `sha256` 在 boot3 后未变（服务没有“顺手覆盖”掉现场）。
- 三次运行的 QEMU 进程退出码均为 `124`（`timeout` 正常收尾），无 `Kernel panic`、无 `segfault`。
- 证据 [`evidence/2026-12-14-audit-persistence/`](evidence/2026-12-14-audit-persistence/)（三轮 `qemu-*.log`、三份 `baigong-result.*.log`、两份 `audit.log`、`SHA256SUMS`）。
- 边界：无签名、无 WORM、无外部锚定，本地 root 可整链重算重写（哈希链只防“改中间不改后面”，不防“整条重写”）；`fdatasync` 不覆盖目录项，异常掉电可能截断最后一条，`Load` 只容忍最后一行无换行；仍是 QEMU x86_64。

## 27. 审计限流 + 有界日志 + 跨轮转校验（CR-016，2026-12-14）

- 起因：第 26 节把审计落了盘，但**没给它上界**。`JingzhiService::Audit` 只拒空串与 `uid:` 前缀，桥接层只限单条 512 字节，`AuditLog` 没有总量上限、没有轮转、没有限流。任何 uid（如 2000）循环写就能把 userdata 写满 → `fdatasync` 失败 → `auditFaulty_` → 四个授权入口全 `DENY`：一个普通进程就能把治理面拖瘫，或者用高频噪声把真实证据挤出窗口。
- 产品改动：`AuditLog` 增 `maxBytes`（默认 4 MiB，`fstat` 初始化实长）与 `Rotate()`（`unlink .1` → `rename` → 重开新段），磁盘上界 `2 × maxBytes`；`LoadBoundary()` 读 `.1` 末尾 64 KiB 取最后一条；`AuditChain::RestoreFromBoundary` + `VerifySegment` 让“跨轮转”仍是一条连续链；新增 `AuditRateLimiter`（8 桶，默认 60 条 / 60 秒 / uid，uid `0`/`1000` 豁免），超限由 `JingzhiService::Audit` 返回 `-4`（**不入链、不落盘**）；单条上限 512 → 1024。
- host 测试：`result=PASS total=115 failed=0`（`TestAuditRotation` 15 项 + `TestAuditThrottle` 7 项）。
- 镜像：`system_audit_throttle21.img` 104,857,600 B `eec8b754...`，由 `system_dispatch_verify15.img` + **10 个产物**注入，`qemu-verify-image.sh` `10/10 match`；userdata 从 `userdata_CR15_clean0.img` 重做为 `userdata_throttle21.img`（运行前 `3306794e...`），单次启动 285 s，`QEMU_RC=124`（超时收尾，正常）。
- 设备断言（guard，uid 2000）：`flood_allowed=59 first_denied_at=59 unexpected=0`、`audit_flood_throttled=ok`、`audit_tail_ret=-4`、`result=PASS`、`guard_rc=0`。59 条洪水 + 前一条 `plain_audit_ret=0` 正好 60 条配额，第 61 条即 `-4`。
- 同轮 9 个服务全部 `exit 0`（含此前无退出码的 `shuyuan_guard_test` 与 `exit 12` 的 `shuyuan_closure_test`）；`/shuyuan/jingzhi/` 只有 `audit.log`（114 行、74,204 B），无 `.1`——80 条探针远达不到 4 MiB，轮转不该触发。
- 同轮修掉两个“源码改对、设备没变”的坑：① guard 单次读 `/data/shuyuan_demo_task.txt` 的启动竞态（改为 `WaitTaskIdFromFile(90)`），closure 的 `lingzhong SA null` 加 60 s `waitRemote` 重试；② 注入清单缺 `shuyuan_closure_client`（设备由 `shuyuan_closure_delay.sh` `exec` 它），此前镜像里一直跑 2026-12-10 的旧二进制，现补成 10 产物。
- 证据 [`evidence/2026-12-14-audit-throttle/`](evidence/2026-12-14-audit-throttle/)。
- 边界：轮转只在 host 触发过（设备 4 MiB 需 6000+ 条，60 条/分钟要跑一小时以上，单次 QEMU 300 s 做不到）；轮转后历史只剩“边界段末条 + 当前段”，是刻意有界，但取证窗口变短；限流只能减缓证据稀释（约 45 分钟仍可挤掉 4 MiB 窗口），每主体独立流未做。

## 28. 审计分道：受信证据与非特权洪水物理隔离（CR-017，2026-12-14）

- 起因：第 27 节的日志上界是**所有主体共用一个窗口**。非特权进程只要肯花约 45 分钟就能把 `audit.log` 推满、触发轮转，把 root 的证据一起删掉；限流只是减速，没有改变“谁都能挤掉谁”。另外限流表只有 8 个桶且“复用最旧桶”，换 8 个 uid 轮一圈就能把已限流 uid 的配额清零。
- 产品改动：`LegacyPreAuthorizeBridge` 拆成两条道——`auditChain_/auditLog_`（不受信）与 `trustedChain_/trustedLog_`（受信，路径 `<path>.trusted`），按调用方 UID（0/1000 → 受信）路由；`ConfigureAuditLog` 一次配置两道、各自回放/轮转/校验；`ToolCallRequest` 增 `callerUid`（只用于分道，不进效果摘要）；`AuditTail` 两道合并输出，行格式加 `lane`；`VerifyAudit` 双道校验；限流桶 8 → 64 且只回收过期桶、满则拒绝新 uid；超长记录由静默截断改为拒绝（服务层 `-3`）。
- host 测试：`result=PASS total=145 failed=0`（`TestAuditLanes` + 桶表满两项 + 超长拒绝两项）。
- 镜像：`system_audit_lane22.img` 104,857,600 B `85ad7118...`（`system_dispatch_verify15.img` + 10 产物，`qemu-verify-image.sh` `10/10 match`）；`userdata_lane22.img` 运行前 `e040a4c6...`（由 `userdata_CR15_clean0.img` 重做），单次 285 s，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：百工 20/20 `ok`，含 `baigong_audit_lane_routed=ok lane=trusted`；guard 29/29 `ok`，`flood_allowed=59 first_denied_at=59 unexpected=0`、`guard_rc=0`；9 个服务全 `exit 0`。
- 落盘结果（`debugfs` 取出后离线解码）：`audit.log` 37,640 B / 60 条（seq 0–59）/ 59 条洪水，全部 `uid:2000`；`audit.log.trusted` 36,402 B / 54 条 / **0 条洪水**，主体为 `uid:1000` 31、`baigong` 14、`approver` 5、`legacy.audit` 2、`A-1001` 1。
- 证据 [`evidence/2026-12-14-audit-lanes/`](evidence/2026-12-14-audit-lanes/)。
- 边界：只有两条道，非特权之间仍互相淹没；受信文件仍可被 root 改写、无 WORM；空文件与被删不可区分；轮转仍未在设备触发；磁盘上界变为 16 MiB（两道各 4 MiB × 当前段+历史段）。

## 29. 任务表上界：任意应用无界建任务的拒绝服务（CR-018，2026-12-14）

- 起因：第 28 节把**审计**这条写入路径上了界，但灵台的 `SubmitIntent` 仍然对任何 uid 无条件插入，任务表没有上界。任意应用循环提交就能让 9901 的内存无界增长，不需要 root、不需要审批。
- 产品改动：新增纯函数准入策略 `lingtai_task_capacity.h`（四态：准入 / 回收自己的终态 / 回收全表最旧终态 / 拒绝），`SubmitIntent` 先统计属主占用与可回收终态再决定；`TaskRecord` 增插入序 `seq`，回收按最旧终态挑；上界全局 4096、单属主 64；拒绝返回 `SHUYUAN_ERR_CONFLICT(-6)`。
- host 测试：新增 `lingtai` 作业与 `task_capacity_test`，`result=PASS total=14 failed=0`（四态、两个上界、自定义上界、边界值、枚举名完备）。既有 `security` `145/145` 与 `closure` 仍全绿。
- 镜像：`system_task_quota23.img` 104,857,600 B `6561b9b1...`（`system_dispatch_verify15.img` + 10 产物，`qemu-verify-image.sh` `10/10 match`）；`userdata_quota23.img` 运行前 `8ead49fb...`（由 `userdata_CR15_clean0.img` 重做），单次 285 s，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：guard 31/31 `ok`、`guard_rc=0`，关键是 `intent_quota_allowed=63 denied_at=63 unexpected=0`（进循环前已有 5 条、其中 4 条终态；若没有回收会在第 59 次就拒，第 63 次才拒说明 4 条终态各被回收一次）与 `task_table_still_serves=ok`（一个属主压满配额后，别人的任务仍可查）。百工 20/20 `ok`、`result=PASS`；9 个服务全 `exit 0`。
- 证据 [`evidence/2026-12-14-task-quota/`](evidence/2026-12-14-task-quota/)。
- 边界：只限条数不限单条大小（意图正文不入表）；全局 4096 仍可被 64 个 uid 各占 64 条填满；回收只在插入时发生，无后台清理；令终 `TaskLedger`/WAL 仍无条数上限，非特权侧被灵台配额间接限住，特权侧不受限。

## 30. 代理注册表：属主、长度与条数配额（CR-019，2026-12-14）

- 起因：第 29 节修的是任务表，同一个服务里的 `agentRegistry_` 仍是 `map[id] = name + ":" + capabilities`——没有属主、没有条数、没有长度；`UnregisterAgent` 不校验属主，任何应用都能注销别人的代理。
- 产品改动：`AgentRecord{name, capabilities, ownerUid}` 替换纯字符串；`RegisterAgent` 先做长度校验（名称 ≤64 B、能力串 ≤1024 B，超长 `-3`），再按属主 16 / 全局 256 配额拒绝（`-6`）；`UnregisterAgent` 校验属主或 root/system（跨属主 `-4`）。策略仍是 `lingtai_capacity.h` 里的纯函数，主机可穷举。
- host 测试：`result=PASS total=24 failed=0`（新增 10 项：长度边界、属主配额优先于全局余量、表满、枚举名完备）。
- 镜像：`system_task_agent24.img` 104,857,600 B `5c29399d...`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`）；`userdata_agent24.img` 运行前 `e34447cc...`，单次 285 s，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：guard 35/35 `ok`、`guard_rc=0`——`agent_oversize_ret=-3`、`agent_long_name_ret=-3`、`agent_quota_allowed=16 denied_at=16 unexpected=0`、`agent_cross_owner_ret=-4`（注销 demo 的 `A-1001`）；百工 20/20 `ok`、`result=PASS`；9 个 shuyuan 服务全 `exit 0`。
- 证据 [`evidence/2026-12-14-agent-quota/`](evidence/2026-12-14-agent-quota/)。
- 边界：注册表无淘汰（256 满后只能注销腾位）；不限注册频率；注销不回滚在途任务；注册/注销不进审计链，只有 HiLog。

## 31. 审计第三道：root 与 system 拆开（CR-020，2026-12-14）

- 起因：第 28 节把审计拆成两条道，但受信道是 `uid 0` 与 `uid 1000` 共用的 `<path>.trusted`，且限流只作用于不受信道。system（1000）进程可无限写满 4 MiB 触发轮转，`unlink .1` 会把 root 的审批记录一起删掉——判责的两端住在同一个可被其中一方覆盖的窗口里。
- 产品改动：`AuditLane` 三档（`ROOT` / `SYSTEM` / `UNTRUSTED`），`AuditLaneForUid` 按 0 / 1000 / 其余划分；三道各自 `AuditChain` + `AuditLog`（`<path>`、`<path>.trusted`、`<path>.root`），各自回放、轮转、校验；`AuditRecordCount()` 三道求和 + 新增 `RootAuditRecordCount()`；`VerifyAudit` 逐道校验（reason 前缀 `untrusted lane:` / `system lane:` / `root lane:`）；`AuditTail` 三道合并、`lane` ∈ `untrusted/system/root`；`Audit` 只对 `UNTRUSTED` 走限流，受信两道不限流；`ConfigureAuditLogMaxBytes` 三道同时生效。
- host 测试：`result=PASS total=175 failed=0`（较 CR-019 的 145 增 30 项）——`TestAuditLanes` 15 项改 system 语义，新增 `TestRootAuditLane` 30 项（三文件创建、root 路由与计数、system 洪水后 root 文件字节不变、三道回放、三道链校验、尾读三标签、轮转期 `.root.1` 不存在且 root 文件不变、root 篡改即 `faulty`）。
- 镜像：`system_audit_root25.img` 104,857,600 B `707483e3...`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`）；`userdata_root25.img` 运行前 `39e53f12...`，单次 285 s、连跑两次，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：boot1（干净 userdata）guard 35/35 `ok`、`guard_rc=0`，百工 20/20 `ok`（`baigong_audit_lane_routed=ok lane=root`），三道 60 / 33 / 21 条；boot2（同 userdata 副本）guard 35/35 `ok`、百工 20/20 `ok`，三道 120 / 48 / 42 条——三道都完成了“回放 → 验链 → 继续追加”（任一道失败会置 `auditFaulty_`，此后全拒，guard 不可能全绿）。落盘主体：root 道 = `baigong` 14 + `approver` 5 + `uid:0` 1 + `legacy.audit` 1；system 道 = `uid:1000` 31 + `A-1001` 1 + `legacy.audit` 1；不受信道 = `legacy.audit` 60。三道纯净性断言 11/11 `PASS`（root 道 0 条 `uid:1000`/`uid:2000`；system 道 0 条 `baigong`/`approver`/`uid:0`；不受信道 0 条受信记录）。
- 事实暴露：百工以 root 运行，14 条记录落在 root 道；要让它进 system 道需把百工改成以 1000 运行（本轮未做）。
- 证据 [`evidence/2026-12-14-audit-root-lane/`](evidence/2026-12-14-audit-root-lane/)。
- 边界：分道是**服务层逻辑分道，不是文件权限隔离**——三个文件均为 `0600 uid 1000`（目录 `0700`），以 1000 运行的进程仍可绕过知止直接改写/删除 `audit.log.root`；受信两道不限流（可自伤轮转）；磁盘上界 24 MiB（三道 × 4 MiB 当前段 + 4 MiB 历史段）；仍按身份类别而非每主体分道；轮转隔离只在 host 触发。

## 32. 灵台状态写入门禁：闭集、权限分档与迁移表（CR-021，2026-12-14）

- 起因：`LingtaiService::UpdateTaskStatus` 只校验“属主或特权 uid”，状态字符串直写落库（注释自述“第一版只做状态字符串回写”）。任意 system(1000) 进程可把别人的任务改成 `done`（派发被终态拒绝，任务死在半路），或把 `pending_approval` 改成 `approved` 让 `BeginDispatch` 放行；任意字符串（如 `hacked`）也能落库。
- 产品改动：新增纯函数头 `lingtai_status_policy.h`——`IsKnownTaskStatus`（11 个状态的闭集）、`IsLegalStatusTransition`（终态不可迁出，`dispatched/running → pending_approval` 保留 A 主线真实路径）、`EvaluateTaskStatusWrite(callerUid, ownerUid, from, to)`；判定顺序**权限(-4) → 闭集(-3) → 迁移表(-7)**。服务层只做取状态与落库，不再接受任意字符串。
- 权限白名单：root 全部；属主执行态（不可写审批三态）；system 非属主 = 审批三态 + 终态；其他非属主一律拒绝。
- host 测试：`lingtai` 从 24 项增到 24 + 32（新增 `status_policy_test`：闭集、终态集合、属主不能自批、system 只能写审批态与终态、root 受状态机约束、关键迁移边、枚举名完备）。
- 镜像：`system_status_policy26.img` 104,857,600 B `7ea042e4...`（`system_dispatch_verify15.img` + 10 产物，`10/10 match`）；`userdata_status26.img` 运行前 `23f9fe4a...`，单次 285 s，`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：guard `40/40 ok`、`guard_rc=0`——新增 `status_unknown_rejected=-3`、`status_self_approve_denied=-4`、`status_dispatched_to_running=0`、`status_running_to_done=0`、`status_terminal_reopen_denied=-7`；既有 `update_denied=-4` 保持；配额 `intent_quota_prior=5 allowed=64 denied_at=64 unexpected=0`。百工 `21/21 ok`、`result=PASS`（新增 `baigong_negative_task_prepared`）。
- 首跑两次失败（已修）：① 第一版白名单只放审批三态，令终以 uid 1000 回写 `done` 时被拒（`baigong_finish_done=-4`、`terminal_acquire_race=FAIL`、配额 `allowed=60`）→ 终态加入 system 白名单；② 终态收紧后百工三条审批负向用例复用已 `done` 的任务 → 改为新建任务，而非放宽终态。
- 证据 [`evidence/2026-12-14-task-status-policy/`](evidence/2026-12-14-task-status-policy/)。
- 边界：system 非属主仍可把别人的任务标成终态（令终依赖 + uid 1000 共享身份）；两步伪造（先 `pending_approval` 再 `approved`）仍可绕过 PENDING 锁，但百工执行前仍要真实凭证；只覆盖灵台，令终 `TaskLedger` 状态机未合并；状态写入不进审计链。

## 33. 审批凭证 TTL 的设备级证伪与过期语义（CR-022，2026-12-15）

- 起因：① 默认 TTL 300 秒装不进一次 QEMU 前台运行（单次约 285 秒），“过期即拒”此前只有 host 证据；② `IssueApprovalLocked` 签发前会 `PruneExpiredApprovalsLocked`，过期条目被直接 `erase`，之后拿同一凭证来消费只能命中 `unknown approval id`——审计里分不清“过期重放”和“伪造 ID”。
- 产品改动：新增 `LegacyPreAuthorizeBridge::ConfigureApprovalTtl(seconds)`（夹到 `[1, 86400]`，只影响此后签发的凭证，`IssueApprovalLocked` 入表前改写 `ttlSeconds`）；新增过期墓碑 `expiredApprovals_`（`deque<pair<id, expiredAt>>`，上限 256），清理/过期判定先记墓碑，`ConsumeApprovalForRequest` 与 `Approve` 在查表失败后先查墓碑，命中返回 `policy.approval.expired` / `EXPIRED`；消费路径补显式 TTL 判定，过期优先命中 `policy.approval.expired`（此前混在 `consume_failed` 里）。IPC 在 `IJingzhiService` 尾部追加 `CONFIGURE_APPROVAL_TTL = 9`，只接受 `uid 0`，非 root `-4`、越界 `-3`。
- host 测试：`security` `result=PASS total=188 failed=0`（较 CR-021 的 175 增 13 项，新增 `TestApprovalTtl`：1 秒 TTL 签发→等 2 秒→`DENY + "approval expired"`；过期后 `Approve=EXPIRED`；清理后再消费仍 `expired`；伪造 ID 仍 `unknown`；恢复 300 秒后批准并消费；`0` 夹到 1 秒、`1000000` 夹到 86400 秒；过期路线入链且 `VerifyAudit` 通过）。
- 镜像：`system_approval_ttl27b.img` 104,857,600 B `63e7eae4...`（`system_status_policy26.img` + 10 产物，`10/10 match`）；干净 `userdata_ttl27b.img` 运行前 `f20155a4...`，单次 285 s、`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：guard `41/41 ok`、`guard_rc=0`，新增 `configure_ttl_non_root_denied`（`configure_ttl_ret=-4`，失败码 72）；百工 `25/25 ok`、`result=PASS`，新增 `baigong_ttl_configured`（`ret=0`）、`baigong_ttl_issued`（`verdict=2`）、`baigong_ttl_expired`（`v=1 reason=approval expired`）、`baigong_ttl_restored`（`ret=0`）。审计尾读仍为 root 道（`baigong_audit_lane_routed=ok lane=root`），本轮新增记录落 root 道。
- 首跑失败（测试自身，已修）：`system_approval_ttl27.img`（`5cc7d8dc...`）上百工 24/25，唯一失败是 `baigong_audit_boot_read=FAIL ret=0`——旧断言要求 `bootSeq >= 0`，等价于“读尾之前已有别的进程写过审计”；本轮百工先到，读到空链。空链在首启是合法状态，断言改为“尾读接口可用”，链健康仍由后续授权能否 `ALLOW` 证明（`INV-12` 的 faulty 会一律 DENY，百工不可能全绿）。
- 证据 [`evidence/2026-12-15-approval-ttl/`](evidence/2026-12-15-approval-ttl/)。
- 边界：TTL 只约束新签发凭证（改小不追溯已批准，改大不延长已发出）；墓碑 256 条，超出后过期凭证重新退化为 `unknown`（有界内存优先）；`ConfigureApprovalTtl` 认 `uid 0`，root 可把 TTL 调到 1 秒制造审批饥饿（root 本就是审批人，既有信任假设）；降级伪造仍只有 `baigong_disguise_denied` 一项，未扩成矩阵。

## 34. 灵台读侧属主门禁（CR-023，2026-12-15）

- 起因：`LingtaiService::GetTaskStatus` / `GetTaskOwner` 只判“任务是否存在”，不看调用者。任务 ID 可枚举（`T-<时间戳>-<pid>-<序号>`），读侧开放等于交出“谁在跑什么、跑到哪一步”；令终的 `GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 早已按属主拒绝，灵台两个接口与那条口径不一致。
- 产品改动：新增纯函数头 `lingtai_read_policy.h`（`ReadDecision{ALLOW, DENY_PERMISSION, DENY_NOT_FOUND}`、`EvaluateTaskRead(callerUid, found, ownerUid)`、`IsReadPrivilegedUid`）。规则：不存在时 root/system 拿 `-2`、其余拿 `-4`（不给存在性探针）；属主本人永远可读；root(0)/system(1000) 可读全部——知止属主查询、令终属主校验、和鸣派发判定均以 uid 1000 发起。服务层按判决返回 `0`/`-2`/`-4`，打 `LingRead` Warn。
- 测试拓扑改动：guard 此前靠跨属主轮询 demo 任务状态判断“受害者就绪”，读侧一关就整段失效。改为属主自己写 `/data/shuyuan_demo_done.txt`（`"%s uid:%d state:%s"`，`0644`），guard 用 `VictimMarker` / `ReadVictimMarker` / `WaitVictimReady` 读标记；`victim_owner_not_self`(33) 用标记里属主自报的 uid，`victim_state_intact`(37) 改为标记旁证（已收窄）。
- 注入缺口：`shuyuan_demo_client` 此前不在 `scripts/qemu-inject-shuyuan.sh` 的 10 项清单里，镜像里是基版冻结二进制（与 CR-014 的 `shuyuan_closure_client` 同类问题）。本轮纳入注入与校验，产物 10 → 11，`qemu-verify-image.sh` 计数改为按 `check` 行动态统计。
- host 测试：`lingtai` 新增 `read_policy_test` `result=PASS total=17 failed=0`（属主/特权放行、陌生 uid 拒绝、不存在时的 `-2`/`-4` 分档、枚举名映射），既有 `task_capacity 24`、`status_policy 32` 仍全绿；`security 188/188`、`closure checks=9`。
- 镜像：`system_read_acl28.img` 104,857,600 B `639d4adb...`（`system_approval_ttl27b.img` + 11 产物，`11/11 match`）；干净 `userdata_read_acl28.img` 运行前 `45ea7eb2...`（运行后 `bf536aee...`，QEMU 改写属预期）；单次 285 s、`QEMU_RC=124`，`Kernel panic` 0、`segfault` 0。
- 设备断言：guard `47/47 ok`、`guard_rc=0`，新增六条（失败码 73–78）：`read_owner_cross_denied`（`-4`、`owner=-1`）、`read_status_cross_denied`（`-4`、空串）、`read_status_missing_denied`（`-4`）、`read_owner_missing_denied`（`-4`）、`read_owner_own_ok`（`0`、`owner=2000 self=2000`）、`read_status_own_ok`（`0`）；百工 `25/25 ok`、`result=PASS`；demo 属主标记实测 `T-1797311532061899-172-9 uid:1000 state:done`。
- 证据 [`evidence/2026-12-15-lingtai-read-acl/`](evidence/2026-12-15-lingtai-read-acl/)。
- 边界：只覆盖灵台两个读接口；root/system 仍可读全部任务（A 主线依赖，且 uid 1000 是共享身份）；读拒绝只打 HiLog 不落审计；状态写入与注册表读写仍不进审计链；降级伪造矩阵未扩。

## 35. 跨属主终态写：令终 root 化与 system 终态豁免撤销（CR-024，2026-12-15）

- 起因：CR-021 给 system(1000) 留了终态白名单，因为 `LingzhongService::FinishTaskInternal` 以令终自己的 uid(1000) 通知灵台写 `done`，而属主可能是 root 或 2000。代价是任何 system 进程都能绕过令终，直接把别人的任务标成 `done`/`cancelled`（DoS、状态不一致；不能推进到 dispatched/running，也不能伪造 approved）。
- 产品改动：① `lingzhong_service.cfg` 的 `uid/gid` 改为 `root`，令终的收口身份变成 root；② `lingtai_status_policy.h` 撤掉 system 的终态豁免，system 非属主只能写审批三态；能写终态的只剩属主与 root。若 cfg 被改回 `uid: system`，A 主线收口会立刻 `-4`（有意留下的绊线）。
- 镜像注入：`uid` 在 init cfg 里，只换二进制不改身份。本轮把 `/system/etc/init/lingzhong_service.cfg` 一并注入并校验，产物 10 → 12（CR-023 已加 demo，本轮再加 cfg）。
- 负向探针：demo(1000) 完成闭环后等 guard 写出自有任务 ID，调用 `UpdateTaskStatus(guardTask,"done")`，结果写 `/data/shuyuan_demo_close_probe.txt`；guard 断言 `guard_task_marker_ok`(79) 与 `system_terminal_cross_denied`(80)。
- host 测试：`lingtai` `status_policy 32`（system 写终态改为 `DENY_PERMISSION`，覆盖 `approved→done` 与 `running→done` 两条路径）、`task_capacity 24`、`read_policy 17`；`security 188/188`；`closure checks=9`。
- 镜像：`system_close_acl29.img` 104,857,600 B `cbce901c...`（`system_read_acl28.img` + 12 产物，`12/12 match`）；干净 `userdata_close_acl29.img` 运行前 `c7ecb3b4...`（运行后 `6a7fd1e1...`）；单次 285 s、`QEMU_RC=124`，panic 0、segfault 0。
- 设备断言：guard 49 项全 `ok`、`guard_rc=0`（`guard_task_marker_ok`、`system_close_probe ret=-4 task=T-1797337864981975-165-20`、`system_terminal_cross_denied=ok`）；百工 `25/25 ok`、`result=PASS`——百工任务属主是 root，若令终仍是 1000，新策略会拒绝其收口通知，百工不可能 PASS，因此这条同时证明令终身份已切换。
- 首跑失败（已修）：guard(2000) 不能写 `/data` 根目录，第一版任务标记 `/data/shuyuan_guard_task.txt` 创建失败、`guard_rc=79`；改到 `/data/local/tmp/shuyuan_guard_task.txt` 后通过。
- 证据 [`evidence/2026-12-15-system-close-acl/`](evidence/2026-12-15-system-close-acl/)。
- 边界：令终 root 化放大该进程自身缺陷的影响面（未做内存安全加固）；root 仍是唯一审批人；终态写入不进审计链；system 仍可写审批三态，两步伪造仍可骗过 PENDING 锁但执行仍要真实凭证；令终先落本地账本再通知灵台，通知失败靠重试幂等。

## 36. 令终入参上界：单条字符串不再能撑大内存与 WAL（CR-025，2026-12-15）

- 起因：CR-024 把令终提升到 root 后，`FinishTask.resultSummary` 原样进 `TaskRecord.evidence` 与 append-only WAL，`resourceId` 直接做租约表键，`taskId` 进 HiLog 与 WAL；任意应用可用一条超长 result 撑大常驻内存与 WAL，重启回放再吃一遍。
- 产品改动：`lingzhong_input_policy.h` 定义 `taskId` 128 B、`resultSummary` 64 KiB、`resourceId` 64 B（taskId/resourceId 空值拒绝，result 空值允许）；服务层三个检查函数统一映射 `-3`，接入 Attach/Finish/Acquire/Release 六个入口；判决先于属主/存在性检查，长度与空值不泄露任务是否存在。
- host 测试：`input_policy_test` 16 项（空串、等于上界、上界 +1、超长内容），`result=PASS total=16 failed=0`，已接入 closure `run_host_tests.sh`。
- 镜像：`system_input_bounds30.img` 104,857,600 B `471a3951...`（`system_close_acl29.img` + 14 产物，`14/14 match`）；干净 userdata 跑前 `a3603a9e...`（跑后 `d9081b20...`）；285 s、`QEMU_RC=124`，panic 0、segfault 0。
- 设备断言：guard 50 项全 `ok`、`guard_rc=0`，其中 `resource_id_oversize_ret=-3 units=-1`（失败码 81）；百工 `26/26 ok`、`result=PASS`，其中 `baigong_result_oversize_denied=ok ret=-3`，失败发生在写账本之前。
- 测试基础设施修复：① 注入清单漏了 `liblingzhong_service.z.so` 与接口库，设备一直跑基版旧服务；本轮补入，产物 12 → 14。② userdata 清理漏了 `/local/tmp/shuyuan_guard_task.txt` 与 `/shuyuan_demo_close_probe.txt`，复用时会拿上一轮任务 ID 去关任务，得到 `-2` 而非 `-4`；已补入清理清单。
- 证据 [`evidence/2026-12-15-lingzhong-input-bounds/`](evidence/2026-12-15-lingzhong-input-bounds/)。
- 边界：只加单条字符串上界，令终 `TaskLedger` 记录总数与 WAL 总量仍无上界；root 仍是唯一审批人；终态写入不进审计链。

## 37. 资源租约的单位数与条数上界（CR-026，2026-12-15）

- 起因：CR-025 只卡 `resourceId` 长度，`AcquireResource.units` 仍只校验 `>0`；一次 `INT64_MAX` 可借空资源池，同一任务不断换 `resourceId` 可让租约表无界增长，跨任务也无全局条数上界。
- 产品改动：新增 `shuyuan_resource_policy.h`——单次 units ≤1,000,000、单条累计 ≤1,000,000、单任务 32 条、全局 4096 条、int64 溢出保护；非正/单次超限 `-3`，累计/配额/溢出 `-6`。`ResourceLedger::AcquireLocked` 改为**先判决、再插入**，失败申请不留空节点（旧实现先 `leases_[taskId][resourceId]` 再判溢出）。
- host：`resource_policy_test` 30 项（纯函数 17 + 账本 13），`result=PASS total=30 failed=0`；覆盖幽灵节点、32/33、累计 1,000,000、全局 4096/4097、释放后重开。
- 镜像：`system_resource_quota31.img` 104,857,600 B `7598978b...`（`system_input_bounds30.img` + 14 产物，`14/14 match`）；干净 userdata 跑前 `99462cd4...`（跑后 `3bdf93c0...`）；285 s、`QEMU_RC=124`，panic 0、segfault 0。
- 设备断言：百工 `28/28 ok`、`result=PASS`（`baigong_units_oversize_denied=ok ret=-3`、`baigong_task_lease_quota_denied=ok ret=-6 at=32`）；`at=32` 同时证明超限申请未留下空节点。guard `50/50 ok`、`guard_rc=0`，无回归。
- 构建记录：`AcquireResource` 在 `ILingzhongClosure` 上，百工用 `LingzhongClosureProxy` 调用；改 `BUILD.gn` 触发 GN 重生成后 `toolchain.ninja` 又出现自指 `permission_definition_check.stamp` 边，删行后通过。
- 证据 [`evidence/2026-12-15-resource-lease-quota/`](evidence/2026-12-15-resource-lease-quota/)。
- 边界：全局 4096 与累计 units 上限只有 host 证据；设备只证单次超限与单任务 32 条；资源借还不进审计链。
