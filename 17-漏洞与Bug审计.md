# 枢元 AgentOS · 漏洞与 Bug 审计（阶段一收口后）

> 审计时间：2026-11-29
> 范围：LoongArch64 QEMU 阶段一产物、五层 SA 源码、IPC/授权链、SELinux 策略接线、构建脚本与冒烟判定。
> 方法：源码静态审查 + 构建日志核对 + 镜像内容检查 + QEMU 严格冒烟复跑。只记录能定位到文件/日志的问题；推断项单独标注。

## 0. 结论

阶段一的“能跑通”成立，但“可验收、可复现、可安全上线”还不成立。

最严重的不是业务代码，而是三个基础问题：

1. **SELinux 策略根本没有进入产品构建**。仓库里的 `.te` / `service_contexts` 是死文件，镜像里没有策略；阶段三如果直接切 enforcing，大概率不是“补几条 avc”，而是系统起不来或 SA 全部无标签。
2. **授权层目前不是安全边界**。`allow:` 前缀由调用方自己填写，和鸣/令终也没有强制校验；任何能发起 binder 调用的进程都可以绕过敬止，或直接把任务标记完成。
3. **原来的冒烟判定存在假通过**。旧 demo 在授权拒绝、派发失败、灵台通知失败时仍返回 0，旧脚本又只检查 `final=done`；这些已在本次修掉，并用严格冒烟复跑通过。

## 1. P0：阶段三门禁

### 1.1 SELinux 策略未构建、未安装

证据：

- `vendor/loongson/ls3a5000/config.json`：`"build_selinux": false`。
- `vendor/ohemu/qemu_loongarch64_linux_min/config.json`：security 子系统只有 `huks`、`access_token`，没有 `selinux_adapter`，也没有 `build_selinux`。
- `base/security/selinux_adapter/selinux.gni`：`selinux_adapter_build_path` 默认只包含默认策略目录和产品目录，没有 `foundation/shuyuan/sepolicy`。
- 在现有产品配置、`foundation/shuyuan` 与 `selinux_adapter` 的构建路径中未发现对 `foundation/shuyuan/sepolicy` 的引用；`service_contexts` 只出现在文档里。未做全树穷举，结论以“当前构建路径未接线”为准。
- 实测镜像：`grep -ra "sa_lingtai" /mnt/loongsys/system` 无结果；`/system` 下没有 `selinux` 策略或 `config` 文件。

后果：

- 当前 QEMU 能跑，是因为 `build_selinux=false`，不是策略正确。
- 阶段三把 `SELINUX` 改成 `permissive`/`enforcing` 之前，必须先让产品构建 SELinux、把五层策略放进实际扫描路径；否则 `secon` 里的域和 `service_contexts` 里的标签都不存在。
- 这不是“补 avc”能解决的，是构建接线缺失。

### 1.2 授权可被调用方自证

证据：

- `jingzhi/services/src/jingzhi_service.cpp`：`PreAuthorize()` 只检查 `subject` 非空、`action` 是否以 `allow:` / `deny:` / `pending:` 开头；没有调用方 UID、Agent 归属、能力或令牌校验。
- `heming/services/src/heming_service.cpp`：`DispatchPlan()` 没有授权参数，任何客户端可直接调用。
- `lingtai/services/src/lingtai_service.cpp`：`UpdateTaskStatus()` 对任意 taskId 接受任意状态；`UnregisterAgent()` 不校验归属。
- `lingzhong/services/src/lingzhong_service.cpp`：`AttachTask()` 可为任意 taskId 建状态，`FinishTask()` 不校验调用方是否拥有该任务。
- 五层 Stub 的 `OnRemoteRequest()` 只校验接口 token，没有 caller UID / access token 校验。

后果：

- “敬止放行”只是 demo 客户端自愿遵守的约定，不是强制边界；直接调 `DispatchPlan` 或 `UpdateTaskStatus("T-2001","done")` 即可绕过。
- 审计记录 `Audit()` 也接受任意字符串，无法防伪造/防抵赖。
- 这属于第一版占位设计，代码注释已承认；但在阶段二真机、阶段三 SELinux 之前必须明确：**当前不能把它当安全边界**。

### 1.3 冒烟假通过（已修）

旧行为：

- `demo_client.cpp` 在敬止拒绝、和鸣派发失败、令终失败时仍继续执行，最后无条件 `return 0`。
- `FinishTask()` 在灵台通知失败时仍返回 `SHUYUAN_OK`。
- `status_client.cpp` 只看 `ready`，不看 `IsReady` 的返回码。
- 冒烟脚本只检查 `final=done`，且不清除 `userdata` 里的旧日志。

已修：

- demo 现在要求快照、注册、提交、授权 `verdict=0`、审计、派发、挂接、收口、结果回读、协作状态、灵台任务状态、五层 `IsReady` 全部成功，任一失败返回非 0。
- `FinishTask()` 在灵台通知失败时返回错误码，不再“本地 done、对外成功”。
- `status_client.cpp` 要求 `ret == SHUYUAN_OK && ready`。
- 冒烟脚本启动前删除旧 `shuyuan_status.log` / `shuyuan_demo.log`，并校验每层 `ret=0`、`status_rc=0`、`demo_rc=0`、授权/派发/收口/任务状态全部出现。

验证：2026-11-29 11:47 构建成功（4:08），严格冒烟 `nK1wjt`、`IfZjxf` 连续两次全部 OK；状态日志和 demo 日志均带 `rc=0`。

## 2. P1：高优先级缺陷

### 2.1 跨 SA SELinux 规则缺失（已在源码补，但尚未生效）

`lingzhong_service` 收口后要调用灵台 `UpdateTaskStatus`，但原 `.te` 只允许 `sa_lingzhong` 和 `samgr`：

```text
allow lingzhong_service sa_lingzhong:samgr_class { get add };
```

没有：

```text
allow lingzhong_service sa_lingtai:samgr_class get;
allow lingzhong_service lingtai_service:binder { call transfer };
```

enforcing 下 `GetSystemAbility(9901)` 或 binder 调用会被拒，表现为“令终本地 done、灵台仍 pending”。已在 `lingzhong_service.te` 补上这两条，但因 1.1 策略未构建，当前仍不生效。

### 2.2 构建不可复现

- `/root/oh` 不是 git 仓库；musl、kernel、dsoftbus、Rust libc、`build/rust/BUILD.gn` 的修改没有 patch 文件、没有提交基线。
- Rust 工具链是手工把 `current-20240813` 改名为 `current`，并手工建 `libstd.dylib.so` / `libtest.dylib.so` 符号链接；这些不在任何构建脚本里。
- `build/rust/BUILD.gn` 硬编码哈希 `libstd-f1636c2f209c4a8e.so`；工具链一换，哈希名变化，构建会失败或运行期再次缺库。
- `libtest` 的哈希文件没有对应的 `libtest-hash` 目标；root variant 构建可能重演同一问题。
- `16-LoongArch64移植记录.md` 只有修复表，没有可 apply 的 diff。

结论：当前 WSL 目录可用，但换机、清空 WSL 或 `repo sync` 后不能保证重建出同一镜像。

### 2.3 构建告警中的真实隐患

来自 `build_loong_fix1.log`：

- 五层 SA 库均告警：`sa module lib*.z.so has no shlib_type="sa"`。SAMgr 目前能加载，但元数据不完整，真机打包/扫描行为未验证。
- 五层 `start-mode: condition` 服务被 `shuyuan_boot.cfg` 用 `start` 命令拉起，startup_guard 告警 `cannot be started in conditional mode`；QEMU 运行时能起，但这是“运行时容忍”，不是正确语义。
- `lingzhong_service is not in start cmd list` 与 cfg 中明明有 `start lingzhong_service` 矛盾，说明静态 guard 解析与实际 init 解析不一致，不能把 guard 结果当可靠验收。
- `device/qemu/loongarch64_virt/linux/ohos.build` 的 subsystem 名与产品配置不一致，构建只告警未失败。

### 2.4 资源耗尽面

- `Lingtai` 的 `agentRegistry_`、`taskStatus_`，`Heming` 的 `collabStatus_`，`Lingzhong` 的 `taskState_`/`taskResult_` 都是无上限 `std::map`。
- `RegisterAgent` 的 `capabilities`、`FinishTask` 的 `result` 都是任意长度字符串；没有配额、TTL、淘汰。
- `Jingzhi` 审计队列上限 1024，但满了直接丢最旧记录，且只在内存；审计可丢失。

一个能反复调用 binder 的进程可以持续分配内存，或让审计丢失关键记录。真机上应加每调用方配额、总容量上限和持久化审计。

### 2.5 状态一致性

- `FinishTask()` 现在会把灵台通知失败返回给调用方，但本地 `taskState_` 已经是 `done`；调用方重试会看到本地 done，无法自动回滚/对账。
- `Heming.DispatchPlan()` 只登记 `dispatched`，不绑定 taskId 的完成状态；令终失败时协作记录会悬挂。
- `agentSeq_`/`taskSeq_`/`collabSeq_` 都是进程内计数器，SA 重启后从 0 开始，ID 会复用；旧客户端持有的 ID 可能指向新对象。
- `AttachTask()` 不验证 task 是否真实存在，任意 ID 都能建立终态记录。

## 3. P2：中优先级

### 3.1 IPC 输入硬化不足

- Stub 里 `data.ReadString()` 的返回值没有检查；截断/畸形 parcel 会得到空串，至少是错误参数，最坏取决于 Parcel 实现。
- 没有字符串长度上限；`RegisterAgent`、`FinishTask` 可传超大字符串。
- 客户端 `SendRequest` 没有超时；某个 SA 的 `OnRemoteRequest` 卡住，`shuyuan_status` / demo 会一直等。
- `OnRemoteRequest()` 对已处理请求统一返回 `SHUYUAN_OK`，真实错误只在 reply 里；调用方必须每次检查 reply err，漏检就会把失败当成功。

### 3.2 QEMU 冒烟工具本身

- `debugfs` 直接读 ext4 镜像，不重放 journal；QEMU 被 `timeout` 杀死后立刻读，存在读到旧数据/空文件的可能。清旧日志解决了假通过，但没有完全解决“真写入读不到”的假失败。
- `shuyuan_verify.sh` 仍是固定 `sleep 25`，没有轮询 `summary=5/5 ready`；宿主负载高或启动变慢时会假失败。
- `shuyuan_verify` 测试服务没有 `secon`，在 SELinux enforcing 下会被拦；它只适合当前无策略的 QEMU。
- 官方 `vendor/ohemu/.../qemu_run.sh` 的磁盘添加顺序/索引与项目脚本不同；只有项目脚本经过验证，直接跑 vendor 脚本仍可能盘符错位。
- `debugfs` 注入路径含空格曾导致静默失败，已修；init 单参数长度上限曾导致 cfg 解析失败，已改为注入 `shuyuan_verify.sh`。

### 3.3 架构相关遗留

- `softbus_adapter_cpu.h` 只补了 `DMB()` 的 `dbar 0`；同文件的 `DSB()` 仍是 ARM `dsb`，`ISB()` 仍是 ARM `isb`。当前代码没实例化，但一旦被使用就是编译错误。
- `libstd.dylib.so` 和 `libstd-f163...so` 在镜像里是两份独立文件，且都没有 SONAME；如果同时存在依赖稳定名和哈希名的消费者，可能加载两份 Rust std，造成重复全局状态。当前镜像中 `grep` 未发现稳定名消费者，属于潜在风险，未做全量 DT_NEEDED 穷举。
- `device/board/loongson/3a6000` 目录不存在；实际板级目录是 `ls3a5000`。阶段二计划里的 `device_build_path: device/board/loongson/3a6000` 不能直接照抄。

## 4. 建议修复顺序

1. **阶段三前必须做**：给产品加 `selinux_adapter`、`build_selinux=true`，把 `foundation/shuyuan/sepolicy` 放进实际策略扫描路径；先 permissive 起，再收集 avc。否则不要切 enforcing。
2. **阶段二前必须做**：确定 caller 身份/令牌模型；至少让 `DispatchPlan`、`UpdateTaskStatus`、`FinishTask` 校验调用方与任务归属；否则真机上的“授权”仍是装饰。
3. **阶段二并行做**：把 WSL 里的移植修改导出成 patch 集，补 `libtest-hash` 或去掉硬编码哈希；在干净源码树上重跑一次构建。注：当前工作树无 per-component git，patch 体无法生成，只能以文件指纹校验，详见 6.3。
4. **低风险先做**：给五层库补 `shlib_type="sa"`；把 `start-mode: condition` 改成与启动方式一致的语义；清掉构建告警。
5. **验收工具再加固**：QEMU 冒烟改为轮询就绪 + `e2fsck`/journal replay 后再读日志；增加授权拒绝、派发失败、灵台通知失败的负向用例。

## 5. 本次已落地的代码/脚本改动

- `src/foundation/shuyuan/tools/shuyuan_demo_client/demo_client.cpp`：严格断言全链路，失败返回非 0。
- `src/foundation/shuyuan/tools/shuyuan_status/status_client.cpp`：校验 `IsReady` 返回码。
- `src/foundation/shuyuan/lingzhong/services/src/lingzhong_service.cpp`：灵台通知失败返回错误。
- `src/foundation/shuyuan/sepolicy/te/lingzhong_service.te`：补 `sa_lingtai` get 与 `lingtai_service` binder call（待策略接线后生效）。
- `scripts/loongarch/shuyuan_verify.sh`：把验证命令从 init cfg 挪到脚本，规避 init 参数长度上限。
- `scripts/loongarch/shuyuan_verify.cfg`：改为调用验证脚本；保留 `once`。
- `scripts/qemu-smoke-test-loongarch.sh`：清除旧日志、校验每层 `ret=0`、`status_rc`/`demo_rc` 与完整链路标记。
- `scripts/README.md`、`16-LoongArch64移植记录.md`：同步说明。

复跑证据：`/root/oh/out/loong-smoke.nK1wjt`、`/root/oh/out/loong-smoke.IfZjxf`（严格冒烟两次全部 OK）。

## 6. 修复进展与接线前置核对（2026-11-30）

### 6.1 当前状态

| 缺陷 | 状态 | 说明 |
| :--- | :--- | :--- |
| P0-1 SELinux 未进入产品构建 | **已接线（permissive）** | 策略编译进镜像、五层各自进入独立域、5/5 与 demo 通过；enforcing 未验证，见 6.6 |
| P0-2 敬止授权非强制边界 | **已修（第一版强制）** | 授权改由服务端动词白名单 + 特权 UID 判定；任务加属主，跨属主改状态/挂接/收口返回 `-4`，非特权验证器实测全拒，见 6.12 |
| P0-3 冒烟假通过 | 已修 | 严格判定随 `7426cc6` 入库并两次跑通 |
| P1 移植补丁不可复现 | **部分** | 8 个文件的指纹已入库，补丁体本身无法生成（见 6.3） |
| P1 五层库缺 `shlib_type="sa"` 等构建告警 | 未修 | 低风险，未动 |

### 6.2 SELinux 接线：已核实的前置条件

1. **策略扫描根只有两处**：`base/security/selinux_adapter/sepolicy/base` 与 `.../sepolicy/ohos_policy`，`scripts/build_policy_api.py:302` 和 `scripts/build_contexts.py:312` 都只认这两个路径并递归收集（当前树内 1310 个 `.te`）。仓库里的 `src/foundation/shuyuan/sepolicy` 不在其中，**原地保留永远不会被编译**；要落到 `ohos_policy/shuyuan/<component>/system/` 这种层级。
2. **产品开关是两处，缺一不生效**：`vendor/ohemu/qemu_loongarch64_linux_min/config.json` 顶层没有 `build_selinux` 字段，`security` 子系统只有 `huks`、`access_token`；`vendor/loongson/ls3a5000/config.json` 有 `build_selinux=false`、`build_seccomp=false`。只加组件不加 `build_selinux`，或反之，都不会产出策略。
3. **有一个干净注入点**：`selinux.gni` 暴露 `selinux_adapter_special_build_selinux_gni_path`，可在不改基础组件树的前提下追加策略目录，比把五层策略拷进 `base/security` 更可取。
4. **类型可达性抽查通过**：五层 `.te` 引用的 `sadomain`、`sa_service_attr`（`sepolicy/base/public/attributes`）、`samgr`（`base/public/type.te`）、`samain_exec`（`ohos_policy/distributedschedule/safwk/public/sa_main.te`）、`sh`（`base/public/type.te:80`）都存在；`service_contexts` 的 `9901 u:object_r:sa_lingtai:s0` 格式与 `base/public/service_contexts` 一致。这只是可编译的必要条件，**没有做过策略编译验证**。
5. **缺 `file_contexts`**：五层只有 `service_contexts`。`sa_main` 二进制走 `samain_exec`，但五层的 `.so`、`/system/bin/shuyuan_status`、`shuyuan_demo_client` 都没有标签，会落到 default 标签；enforcing 下会被 `neverallow domain default_service:samgr_class *`（`base/public/domain.te:179`）一类规则挡掉。
6. **测试服务没有 `secon`**：`scripts/loongarch/shuyuan_verify.cfg` 未指定域，enforcing 下会被拦，只能在 permissive 阶段使用。

### 6.3 为什么“导出 patch 集”做不成

`/root/oh` 有 `.repo`（442 个工程），但本阶段改动的 8 个文件所属组件（`build/rust`、`third_party/musl`、`kernel/linux/linux-5.10`、`foundation/communication/dsoftbus`、`third_party/rust/crates/libc`）目录里都没有 `.git`，不在 git 管辖内。没有上游基线，就没有可信的 `git diff`；硬写“补丁”只能是整文件覆盖，而三个内核文件是 GPL-2.0，整份放进 Apache-2.0 仓库会造成许可证混装。

因此当前可行的复现保证是：8 个文件的 SHA-256 指纹已写入 `16-LoongArch64移植记录.md` 第 6 节，复现后逐一对齐即可判定是否与验收基线一致。

### 6.4 接线的最小工作集

产品配置两处 + 策略落位到 `ohos_product/shuyuan/<component>/system/` + 五层 `file_contexts` + 一次策略编译（分钟级，可快速迭代）→ 一次全量构建（约 4.5 小时）→ 启动后复核 `getenforce`、五层 `secon`、`summary=5/5 ready`。策略编译不是主要成本，全量构建才是。

### 6.5 接线执行记录（2026-12-01）

已完成：

1. **策略落位**：`scripts/loongarch/sync-sepolicy.sh` 把五层 `.te` 与 `service_contexts` 复制到 `base/security/selinux_adapter/sepolicy/ohos_product/shuyuan/{system,public}/`。
2. **产品开关**：`vendor/ohemu/qemu_loongarch64_linux_min/config.json` 增加 `"build_selinux": true`，`security` 子系统补 `selinux_adapter`（保留 `huks`、`access_token`），备份为 `config.json.before-selinux`。
3. **策略编译通过**：`./build.sh ... --build-target base/security/selinux_adapter:build_policy --gn-args selinux_adapter_enforce=false`，107 步 / ninja 52.84s，产出 `out/qemu-loongarch64-linux/obj/base/security/selinux_adapter/policy.31`（477,590 字节，2026-12-01 00:17）。二进制内可检出全部 10 个类型：`lingtai_service`、`sa_lingtai`、`jianguan_service`、`sa_jianguan`、`heming_service`、`sa_heming`、`lingzhong_service`、`sa_lingzhong`、`jingzhi_service`、`sa_jingzhi`。
4. **镜像备份**：`/root/images_before_selinux/`（97 MB，含 `system.img`、`vendor.img`、`userdata.img`、`updater.img`、`ramdisk.img`、`vmlinuz.efi`），实验失败可直接回退。
5. **全量 permissive 构建已启动**：日志 `/root/build_loong_selinux1.log`，参数带 `selinux_adapter_enforce=false`（装入 `config.permissive`）。

尚未验证：镜像启动后 `getenforce` 是否为 `Permissive`、五层是否仍 5/5 ready、`secon` 域是否正确、`avc` 是否能收集。**在完成启动验证之前，P0-1 只能算“接线中”，不能算已修。**

### 6.6 启动验证结果（2026-12-01）

- **策略被真正加载**：`selinux_adp.c` 打印 `No cil file found, load /system/etc/selinux/targeted/policy/policy.31` → `load_policy success`，随后 7 条 policy capability 全部输出；镜像内 `policy.31` 为 502,186 字节，`/system/etc/selinux/config` 为 `SELINUX=permissive`。
- **五层各自进入独立域**（从 `/proc/<pid>/attr/current` 实测）：`u:r:lingtai_service:s0`、`u:r:jianguan_service:s0`、`u:r:heming_service:s0`、`u:r:lingzhong_service:s0`、`u:r:jingzhi_service:s0`。这是 `init` 的 `secon` 与 `type ... , sadomain, domain;` 声明共同生效的直接证据。
- **功能未退化**：`shuyuan_status` 输出 `summary=5/5 ready`，跨 SA demo 输出 `authorize verdict=0`、`collab dispatched: C-`、`task closed, final=done`、`status=done final=done`，`demo_rc=0`。严格冒烟 `SMOKE OK`，证据 `/root/oh/out/loong-smoke.hxOMpH`。

**切 enforcing 之前必须先解决的三件事**（本轮实测暴露，不是推测）：

1. **系统文件是 `unlabeled`**。日志里大量 `tcontext=u:object_r:unlabeled:s0`（例如 `/system/bin/sa_main`、`/system` 目录），说明镜像构建期没有做 SELinux xattr 标记；当前能跑完全靠 `permissive=1`。切 enforcing 前必须让镜像构建带上 `file_contexts`（`e2fsdroid -S`/`fs_config` 一类），或在首启对 `/system`、`/vendor` 做 `restorecon`，否则 enforcing 下 `init` 连 `sa_main` 的 entrypoint 都过不去。
2. **客户端没有任何授权**。原 `.te` 里给 `sh` 域的 10 条 `allow sh <sa|service>` 已删除——它们不在 `sh.baseline` 白名单里，`selinux_check` 直接让构建失败；且给 `sh` 开口子本身就不该是最终方案。enforcing 下 `shuyuan_status`/`shuyuan_demo_client` 会被拒，需要给客户端单独建域（`shuyuan_client`），并在 `shuyuan_verify.cfg` 里补 `secon`。
3. **`shuyuan_verify` 没有 `secon`**。`init` 明确报 `No secon item in shuyuan_verify`、`limit_domain will be blocked`；permissive 下无害，enforcing 下它连 `sleep` 之后的第一次写盘都可能被拦。

另有两个观测噪声，不影响判定但需要记：`Failed to load ignore cfg!` 在启动期刷屏（策略里没有 `ignore_cfg`），以及启用策略后 SA 的 stdout 不再进内核日志——冒烟脚本因此改为“`Publish` 行缺失时以 SAMgr 查询 `present=1` 为准”。启动也随之变慢：五层服务启动点从无策略时的 11.8s 推迟到 24.6s（约 +12s），加上验证脚本自身 `sleep 25`，默认超时从 75s 提到 150s。此前 75s 那一轮甚至卡在 EFI 阶段没出内核日志，属于 TCG 下的偶发，不是策略问题。

### 6.7 enforcing 对照实验（2026-12-01）

目的：在不重跑 40 分钟全量构建的前提下，验证“策略本身”能否支撑 enforcing，把“镜像没打标签”和“策略写错”两件事分开。

做法：`debugfs rdump /` 把已构建的 `system.img`、`vendor.img` 完整导出为目录树（保留符号链接与权限），再用构建产物里的 `file_contexts.bin` 重新打包——`system` 用 `-a /`（树内已含 `/system` 前缀），`vendor` 用 `-a /vendor`；随后把 `SELINUX=` 改成 `enforcing`，其余镜像原样复用。

**结果：五个 SA 在 enforcing 下全部注册成功。**

- 策略在 enforcing 下正常加载：`load_policy success` + 7 条 policy capability。
- `init` 进入 second stage，五层服务依次 `ServiceExec`，uid 1000，域分别为 `u:r:lingtai_service:s0` 等。
- SAMgr 侧打点：`insert SA:9901_6`、`9902_3`、`9903_7`、`9904_5`、`9905_4`，即 9901–9905 全部完成注册。证据 `/root/oh/out/loong-smoke.osyvPg/qemu.log`。
- 该轮 `avc` 仅 16 条，且无一落在五层域的 entrypoint 或 SAMgr 注册路径上；主要是 `hilogd`/`init` 读 `/dev/console`、`/dev/kmsg` 与 `param_watcher` 读参数文件这类既有噪声。

**三个新事实（都是实测，修正了 6.6 的推测）：**

1. **镜像确实没打标签，且能后补**。对照组第一次 enforcing 启动直接 `Kernel panic`：先是我重打包时丢了 `/bin -> /system/bin` 等根层符号链接（`Failed to exec "/bin/init", err = 2`），补齐后又因 `vendor.img` 根目录 `unlabeled` 导致 `/vendor/etc/fstab` 读不到（`err=13`）、`/data` 挂不上（`err=30`）。把 vendor 也重打标签后启动正常。这说明“构建期没写 `security.selinux` xattr”是唯一缺口，`file_contexts` 与 `e2fsdroid` 本身没问题（抽样：`/system/bin/sa_main -> samain_exec`、`/bin/init -> init_exec`、`/vendor/etc/fstab... -> vendor_etc_file`）。
2. **`shuyuan_client` 自建域走不通**。按常规写法声明 `type shuyuan_client, domain;` 并允许 exec `/system/bin/sh`、写 `/data` 日志，被基础策略的 `neverallow` 连续拦下：`domain.te:282` 禁止一般域执行 `sh_exec`，`domain.te:258` 禁止一般域对 `data_file` 做 `write/create/setattr`，`sadomain.te:35` 禁止非 sadomain 对 `samgr` 做 `binder transfer`。改用现成的 `shell` 域（`secon: u:r:shell:s0`）同样失败：`selinux_adp.c:79 Service error 22 shuyuan_verify, failed to set secon u:r:shell:s0`。
3. **因此验证客户端要换形态**。基座设计里“以 shell 脚本做验证”与 enforcing 天然冲突，正确的做法是原生二进制客户端 + 专用数据标签（或专用日志通道），不再依赖 `sh`。这也解释了 6.6 里“给 `sh` 开 10 条 allow”为什么当年是错的方向。

当前仍保留的噪声（不阻塞）：`jianguan_service`/`lingtai_service` 对 `/dev/socket` 目录 `search`、`getopt/setopt` 自用 unix socket 被拒——SA 之间走 SAMgr 不受影响，属 dsoftbus 路径。补这些 allow 是下一轮的事。

结论：**P0-1 从“已接线（permissive）”推进到“策略在 enforcing 下可加载、五层可注册”，但严格冒烟与 `SMOKE OK` 仍只在 permissive 下成立**，enforcing 的验收还得等原生验证客户端。实验镜像与脚本留在 WSL：`/root/sel_lab/`（`packages/phone/images/` 为整组 enforcing 镜像），冒烟脚本新增 `SKIP_INJECT=1` 用于“镜像已预置验证脚本、不要再临时注入”的场景。

### 6.8 enforcing 闭环：原生客户端跑通（2026-12-01）

6.7 留下的最后一块拼图是“谁来验证”。shell 脚本被 `neverallow` 否决后，改用仓库里**已有的两个原生二进制**：`shuyuan_status`（五层 `IsReady` 查询，全就绪返回 0）与 `shuyuan_demo_client`（跨 SA 全链路，成功返回 0）。退出码本身由 `init` 打进内核日志，不需要 shell 重定向、也不需要写 `/data`。

新增策略（`te/shuyuan_client.te` + `sepolicy/file_contexts`）：

- `type shuyuan_client, sadomain, domain;` —— 以 sadomain 身份走正常 SAMgr 路径，避开 `sadomain.te:35` 对非 sadomain 的 `binder transfer` 禁令。
- `type shuyuan_client_exec, exec_attr, file_attr, system_file_attr;` —— 两个二进制登记 `u:object_r:shuyuan_client_exec:s0`，因为一般域不能把 `system_bin_file` 当 entrypoint。
- `allow init shuyuan_client_exec:file { getattr open read execute };` —— 这一条是三轮迭代踩出来的，见下。

三轮失败各暴露一个真实约束：

1. **`getattr` 缺失** → `init` 报 `ServiceStart pathArgs invalid`。`init` 在拉起前会 stat/access 目标文件，权限检查落在 `init` 域上。
2. **`execute` 缺失** → `failed to execv 0 13`（EACCES）。`execve` 由 `init` 发起，`execute` 同样算在 `init` 域，不是客户端域。
3. **时序** → 客户端 26s 就启动、五层 31s 才注册完，`shuyuan_status` 返回 1。用 `jobs` 挂在 `bootevent.samgr.ready=true` 上、`sleep 8` 后再 `start` 解决；cfg 见 `scripts/loongarch/shuyuan_native.cfg`。

**结果（enforcing，证据 `/root/oh/out/loong-smoke.8PWt49/qemu.log`）：**

```text
SAMGR: insert SA:9901_7 … 9905_3（五层全部注册）
ServiceExec shuyuan_status_native   → Child process … exit with code : 0
ServiceExec shuyuan_demo_native     → Child process … exit with code : 0
```

`shuyuan_status` 只在 5/5 就绪时返回 0，`shuyuan_demo_client` 只在授权、派发、收口全链路成功时返回 0。两个 0 合起来即：**受控域 `u:r:shuyuan_client:s0` 在 enforcing 下完成了五层查询与跨 SA 全链路调用**。该轮共有 26 条 avc，客户端侧只有 `/dev/socket` `search`、`persist_param` 读、`/dev/console` 读写三类噪声，均不影响退出码。

**可重复性：连续三轮成立，但时序参数改过一次。** 第二轮（证据 `/root/oh/out/loong-smoke.HNWrHc/qemu.log`）整体启动慢了近 4 倍——五层 `insert SA` 落在 109–112s，客户端 115s 才被拉起——两个客户端都 `exit code : 0`。

第三轮（证据 `/root/oh/out/loong-smoke.FOPtrZ/qemu.log`）暴露了原参数的问题：这轮 `bootevent.samgr.ready` 在 11.9s 就触发，五层却到 22.8s 才注册，`sleep 8` 让 `shuyuan_status` 抢在注册前执行，返回 1；`shuyuan_demo_client` 因为内部对 `GetSystemAbility` 有重试，反而返回 0。

结论修正：**事件触发只解决“启动早晚”，不解决“ready 到 SA 注册之间的间隔”**。实测该间隔在 2.7–11s 之间波动（`samgr.ready` 与首个 `insert SA` 的时间差），所以等待值要按上界取。改成 `sleep 20` 后重跑（证据 `/root/oh/out/loong-smoke.eiR7ex/qemu.log`）：`samgr.ready` 19.1s、五层注册 20.7–21.8s、客户端 24.9s 启动，`shuyuan_status` 与 `shuyuan_demo_client` 均 `exit code : 0`。

### 6.9 把实验固化成脚本（2026-12-01）

上面所有步骤原先只存在于 WSL 临时脚本里。现在固化为 `scripts/loongarch/relabel-images.sh`：

```bash
bash scripts/loongarch/relabel-images.sh <OUT_DIR> <DST_DIR> [--enforce] [--native-cfg CFG]
```

- `rdump` 保留符号链接与权限，`e2fsdroid -S file_contexts.bin` 重打标签：`system` 用 `-a /`（树内已有 `system/` 前缀），`vendor` 用 `-a /vendor`（内容直接落在根）。
- `--enforce` 顺带把 `SELINUX=` 改成 `enforcing`、用构建产物的 `policy.31` 覆盖镜像内策略；`--native-cfg` 把验证客户端 cfg 放进 `/system/etc/init/`。
- 产物目录结构是 `<DST_DIR>/packages/phone/images/`，可直接喂给冒烟脚本：`SKIP_INJECT=1 OUT_DIR=<DST_DIR> bash scripts/qemu-smoke-test-loongarch.sh`。

用该脚本从零生成 `/root/sel_lab2`（`sleep 8` 配置）与 `/root/sel_lab3`（`sleep 20` 配置）两组镜像，抽样校验 `sa_main → samain_exec`、`init → init_exec`、`vendor/etc/fstab → vendor_etc_file` 全部正确，且 `sel_lab3` 起机后两个客户端均 `exit code : 0`。脚本已能在无人干预下复现 6.7、6.8 的全部结果。

### 6.10 根治：构建期打标签（2026-12-01）

6.7 一直把“构建期没写 xattr”当结论，这一轮定位到了具体那一行。

**根因**：`device/qemu/loongarch64_virt/linux/images/system_image_conf.txt` 与 `vendor_image_conf.txt` 只传了 `--fs_type` 与 `--dac_config`，**没有 `--file_context`**。`build/ohos/images/mkimage/mkextimage.py:106` 只有在收到 `--file_context` 且路径存在时才给 `e2fsdroid` 拼 `-S`，所以镜像打包时根本不带标签。同目录的 `updater_image_conf.txt` 本来就带这一行——机制是通的，只是 system/vendor 漏配。

**修复**（两行配置，`scripts/loongarch/enable-image-file-contexts.sh` 已固化、幂等、带备份）：

```text
--file_context obj/base/security/selinux_adapter/file_contexts.bin
```

**验证方式**：不需要全量构建，只重建镜像即可——`--build-target build/ohos/images:system_image --build-target build/ohos/images:vendor_image`，1090 步。重建后抽样：`/system/bin/sa_main → samain_exec`、`/system/bin/init → init_exec`、`/etc/fstab.qemu.loongarch64.linux → vendor_etc_file`，全部由构建产出，**不再需要 relabel 脚本**。

**防回退门禁**：`scripts/loongarch/check-image-selinux.sh /root/oh [OUT_DIR]` 只读检查两份配置的 `--file_context`、`mkextimage.py` 的 `-S` 路径，以及已构建镜像里的 `init_exec`/`samain_exec`/`vendor_etc_file`。vendor 的 fstab 不固定叫 `/etc/fstab`：QEMU 实际是 `/etc/fstab.qemu.loongarch64.linux`，3A6000 实际是 `/etc/fstab.ls3a5000`，脚本会先查这两个硬件专用名，找不到再扫 `/etc/fstab*`。2026-12-10 实跑两套镜像均 PASS：`out/qemu-loongarch64-linux` 的 `init_exec`、`samain_exec`、`/etc/fstab.qemu.loongarch64.linux`，以及 `out/ls3a5000` 的 `init_exec`、`samain_exec`、`/etc/fstab.ls3a5000` 全部带预期标签。如果这份门禁报 FAIL，先修配置，不要用事后 `relabel` 掩盖构建缺口。

**enforcing 也走通了构建路径**：同一命令加 `--gn-args selinux_adapter_enforce=true`，镜像内 `/system/etc/selinux/config` 即为 `SELINUX=enforcing`；起机后策略加载、五个 SA 注册（`insert SA:9901`–`9905`）、`shuyuan_status_native` 与 `shuyuan_demo_native` 均 `exit code : 0`。证据 `/root/oh/out/loong-smoke.gCqznQ/qemu.log`。

一个操作细节：验证客户端 cfg 属于测试件，不进包。直接 `cp` 到 `packages/phone/system/etc/init/` 会被安装步骤清掉，正确做法是打包后用 `debugfs -w -R "write ..."` 注入再 `ea_set ... security.selinux u:object_r:system_etc_file:s0`（`debugfs` 1.46 支持 `ea_set`，实测可用）。

至此 `relabel-images.sh` 的定位降级为**兼容旧镜像的回退手段**；新构建的镜像只补配置 + 加 `--gn-args selinux_adapter_enforce=true` 即可。

顺带把 6.7 的存疑点收口了：`qLcsld` 那轮整份日志里 `SAMGR:` 行数为 0（不是只有 `insert SA` 缺失），五层进程都在且未被回收；此后四轮 enforcing 都稳定出现 `insert SA:9901`–`9905`。判定为**SAMGR 打点通道问题，不是注册失败**。

仍未做：客户端**写文件**形态（专用 `data_file` 标签 + `type_transition`）。当前退出码已能承载同等信息，文件日志留到需要保留明细时再补；客户端侧的噪声 allow 已在 6.11 补齐。

### 6.11 判定与等待都不再靠运气（2026-12-01）

**固定 sleep 这条路走到头了。** `loong-smoke.p1CvUV` 这一轮：`bootevent.samgr.ready` 22.9s 置位，`shuyuan_status` 28.0s 启动并当场查询、33.3s 以 `exit 1` 退出，而五层到 30.1–30.3s 才 `ServiceStart`。历史间隔测到 2.7s、7s 级、11s，没有稳定上界；只要客户端比五层早，单次查询就必错。

**改法是把等待塞进客户端**：`status_client.cpp` 增加轮询循环（2s 一轮、默认 90s、`SHUYUAN_STATUS_TIMEOUT` 可覆盖），五层全部 `IsReady` 才返回 0；成功与超时各打一份逐层明细。cfg 的等待降到 `sleep 5`，只当粗闸门。

| 证据 | 客户端启动 | 五层就绪 | 结果 |
| :--- | :--- | :--- | :--- |
| `loong-smoke.OL0FfT` | 31.5s | SA 36.1s / 37.3s | status 40.1s `exit 0`，demo 38.1s `exit 0` |
| `loong-smoke.ght6ji` | 42.8s | 晚于客户端 | demo 46.8s `exit 0`，status 48.9s `exit 0` |

**判定口径同步收紧**：`qemu-smoke-test-loongarch.sh` 的 enforcing 分支只认 `load_policy success` + 两个客户端 `exit code : 0`，通过时打印 `SMOKE OK (enforcing)`；`insert SA` 降为 `INFO`。依据是 `ght6ji` 整轮 `SAMGR:` 行数为 0、`OL0FfT` 五条齐全——同一镜像换轮次就变，拿它判定会出假失败。这也解释了 6.10 末尾 `qLcsld` 的疑点：不是注册失败，是打点通道静默。

**客户端域 AVC 清零**：补 `persist_param:file { open read map getattr }`、`dev_unix_socket:dir search`、`dev_console_file:chr_file { read write }` 后，`ght6ji` 里 `scontext=u:r:shuyuan_client:s0` 的拒绝为 0（总计 27 条全是 dsoftbus、`init`、`param_watcher` 等系统域既有噪声）。**此后本域任何一条新 AVC 都可直接当回归信号。**

**一个差点误判的坑**：装机策略不是 `obj/base/security/selinux_adapter/policy.31`（478,243 B），而是 `obj/base/security/selinux_adapter/developer/policy.31`（502,971 B），最终落到 `/system/etc/selinux/targeted/policy/policy.31`。而且二进制策略的 allow 位图定长，**加规则不会改变文件大小**——用体积比对策略新旧完全无效，只能靠起机后的 AVC 行为验证。

### 6.12 P0-2：从“自证授权”到服务端强制（2026-12-01）

原来的洞很清楚：`PreAuthorize` 只看调用方自己写的 `allow:` 前缀，等于谁都能给自己发通行证；任务侧的 `UpdateTaskStatus` / `AttachTask` / `FinishTask` 完全不看调用方，也不看任务归属。

**改法一：授权判定搬到服务端。** 敬止维护动词白名单（`query / summary / dispatch / finish / audit`）。调用方的 `allow:` 只是请求，动词不在表内一律 DENY；动词合法还要过第二道——调用方必须是特权 UID（root / system）。`deny:` 与 `pending:` 语义保留。判定依据是 `IPCSkeleton::GetCallingUid()` 的真实 IPC 身份，不接受任何自报字段。

**改法二：任务有属主。** 灵台在 `SubmitIntent` 时把调用方 UID 写进 `TaskRecord`，`UpdateTaskStatus` 只放行属主或特权身份；新增 `GetTaskOwner`（事务码 8）供闭环层查询。令终的 `AttachTask` / `FinishTask` 先查属主再动手，查不到归属就 fail-closed 拒绝。和鸣的 `DispatchPlan` 阶段一只允许特权身份，plan 与任务的归属对齐留到编排层（2026-12-12 已补归属校验，见本节末尾）。

**验证器不是“跑通就算”，而是要求“必须被拒”。** `shuyuan_status --guard` 以 uid 2000 运行，六项检查全过才返回 0；任一失败给出专属退出码（31 白名单未拦 / 32 非特权未拦 / 33 属主不符 / 34–36 越权未被拒 / 37 原状态被污染），stdout 不进内核日志也能按码定位。

```text
loong-smoke.7ezQ55（enforcing）：
ServiceStart started info shuyuan_guard_native(pid 179 uid 2000)
Child process shuyuan_status_native(pid 172) exit with code : 0
Child process shuyuan_demo_native(pid 175)   exit with code : 0
Child process shuyuan_guard_native(pid 179)  exit with code : 0
本域 AVC：0
```

三个 0 合起来说明：正向链路（root 建任务、授权、下发、收口）仍然通；非特权身份自填 `allow:rm-rf` 与 `allow:query:demo` 都被拒；对 root 的 `T-2001` 改状态、挂接、收口三次尝试均返回 `-4`，且原任务仍是 `done`。

**仍未闭合的部分（要写清楚，别当已解决）**：
- 特权身份（root / system）可跨属主操作任务，这是阶段一的取舍；真正的调用链鉴权要等权限子系统（token / access token）接入。
- 和鸣只做了身份门禁，没有校验 `planId` 是否属于该调用方——需要与灵台任务表对齐（2026-12-12 已补，见本节末尾更新）。
- `GetTaskOwner` 是新增的公开 IPC，任何进程可查任意任务属主；属主 UID 本身不算机密，但如果后续任务 ID 变成敏感信息，这个方法要加访问控制。

### 6.13 干净全量构建与“固定延时”的最后一处（2026-12-02）

把 `out/qemu-loongarch64-linux` 整体挪走，从零跑全量：10834 个目标、约 40 分钟、`FULL_BUILD_RC=0`。从零产出的镜像自带 `samain_exec` / `init_exec` / `shuyuan_client_exec` / `vendor_etc_file`，`SELINUX=enforcing`，策略 502,971 B——**构建期打标签与 enforcing 配置在全量路径上同样成立**，不再只依赖增量目标。

失败点出现在起机：这一轮五层 41.5s 才 `ServiceStart`，demo 36.5s 就启动，`iface_cast<IJianguanService>` 得到空代理，`exit 11`；guard 等不到 demo 创建的 `T-2001`，`exit 27`。根因不是构建，是 demo 与 guard 仍依赖固定延时——只有 `shuyuan_status` 做了客户端侧轮询。

修法：

- demo 增加 `WaitAllSAs`：2s 一轮、120s 超时，五个 SA 全部可见才继续；失败带阶段码 10 退出。
- guard 的等待条件由“任务存在”改为“任务存在且状态 `done`”。第一次只改 demo 后 guard 拿到 37，就是因为它在任务还是 `pending` 时读了状态，把正常中间态当成被污染。

修完证据 `/root/oh/out/loong-smoke.yDyp6Z`：`samgr.ready` 94.5s、五层 94.7s、status 99.9s、demo 101.9s、guard 107.0s，三个客户端全 `exit 0`，本域 AVC 为 0。

**残留**：全量构建本身已验证，但三客户端端到端是在同一源码树增量重建的镜像上通过的；修复代码之后没有再跑一次全量。要彻底闭环“最终代码 × 全量镜像 × 端到端”，还需一次 40 分钟复跑。

### 6.14 P1：专用日志类型的三个策略坑（2026-12-03）

目标：客户端在 enforcing 下把运行结果写到自己的日志文件，而不是继续依赖 Shell 重定向或 permissive 观测。

最终结构：`shuyuan_log_dir` / `shuyuan_log_file` 两个类型；init 建 `/data/shuyuan 0775 root root` 并 `restorecon`；客户端 `AppendRunLog()` 追加写；`file_contexts` 两条标签。

三次策略失败都值得留档，因为都是本基线特有的规则，不是通用 SELinux 常识：

1. **`file_type` 不存在**：直接 `type x, file_type` 报 `attribute file_type is not declared`。本基线用 `file_attr` / `data_file_attr` / `system_file_attr` 这套自定义属性，不用 refpolicy 的 `file_type`。
2. **裸类型过不了双层 neverallow**：`domain.te:157` 要求所有 dir 类型必须挂 `file_attr`（或列出的其他属性）；`domain.te:163` 又要求域可访问的 file/dir 类型必须属于 `data_file_attr` / `log_file_attr` 等白名单。最终 `file_attr, data_file_attr`。注意不能挂具体类型 `data_file`：`domain.te:257` 的 `neverallow ... data_file:file never_write_file` 会挡住客户端写。
3. **`ioctl` 必须 xperm 收敛**：只给 `allow ... ioctl` 会被 `selinux_check` 判失败，要求补 `allowxperm shuyuan_client shuyuan_log_file:file ioctl { 0x5413 }`。`0x5413` 是 glibc stdio 对终端做 `TIOCGWINSZ` 探测带出来的，不是业务主动调用。

验收证据 `loong-smoke.dWboGu`：`load_policy success`、三客户端 `exit 0`、新增类型 AVC 0；userdata 读回 `/shuyuan/status.log` 为 `ts=1796248746 rc=0 present=5 ready=5`。总 AVC 46 条全部是基线服务域噪声（console/persist_param/socket），与本次新增类型无关。

**边界**：`guard.log` 没生成。guard 以 UID 2000 跑越权测试，`/data/shuyuan` 为 `root:root 0775`，DAC 拒绝写；`AppendRunLog` 失败不影响退出码，所以 P1 的落盘证据由 root 身份的 `status` 提供。若以后要求 guard 也落盘，应单独给它一个 `2000:2000` 的子目录，而不是把根目录放成 0777。

### 6.15 令终闭环账本的三个真实缺陷（2026-12-10）

这一轮不是补文档，而是把资源账本接进令终服务后跑 QEMU 暴露/修掉的三个问题：

1. **TTL 过期只改状态、不清资源**：`TtlLoop` 原先只调 `ExpireOverdue` 再通知灵台 `expired`，任务持有的资源租约仍留在 `ResourceLedger` 里。修法是在 TTL 和对账超时路径都执行 `ReleaseAll`，并用 typed 客户端创建“持有 8 单位 `gpu-mem` 的 TTL 任务”验证到期后余额为 0。这是本轮最重要的真实缺陷，不是设计口径问题。
2. **终态后仍可借资源**：`TransitionTask` 先写终态、再 `ReleaseAll`，如果客户端在两步之间或之后再次 `AcquireResource`，就会产生释放后的新租约。修法是把 `AcquireResource` 与终态转移放在同一把 `mutex_` 下，先查任务状态，终态直接返回 `SHUYUAN_ERR_STATE_INVALID`；typed 客户端已加终态后借 1 单位必须失败的断言。
3. **taskId 跨重启撞 WAL**：灵台 `taskSeq_` 每次启动归零，重启后重新生成 `T-2001`，与 WAL 旧任务撞 ID，令终按幂等返回旧终态，typed 客户端拿到 version≠2（Q2 曾 `exit 14`）。已改为 `T-<microseconds>-<pid>-<seq>`。

**当时（2026-12-10）的边界**：资源账本没有 WAL、没有孤儿扫描，服务重启归零；`DEAD_LETTERED` 只有终态和列表，不是可重放队列；typed 客户端没有接知止审批、百工回执、和鸣校验。资源 WAL/孤儿扫描、死信重放、完整业务编排仍是后续项。

> **2026-12-12 更新**：`ResourceLedger` 已补可选追加式 WAL（`SHUYR1`，A/R/X，FNV-1a，写失败回滚，半行截断），令终服务启动尝试 `/data/shuyuan/resource.wal` 等路径，`OnStop` 改为 `CloseWal`；主机测试 `182/182 PASS`，x86_64/LoongArch64 重新编译链接通过；QEMU 单探针已完成同 userdata 两次启动的资源重放与释放。启动对账已接：任务账本中不存在的孤儿租约、任务已终态但残留的租约会被 `ReleaseAll`，TTL 线程每约 30 秒再扫一次；QEMU fixture 已验证 `T-TERM`（终态残留 5 单位 `gpu-mem`）与 `T-ORPHAN`（无任务记录，3 单位 `cpu-core`）均写出 `X`。真实掉电/内核崩溃仍未做；WAL syscall 级故障注入与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败注入已补（见下条）；失败后的周期重试有代码路径，但没有故障注入证据。
>
> **2026-12-12 资源 WAL 压缩**：追加后 WAL 达到 4 MiB 时，`ResourceLedger` 按当前租约生成快照并原子替换；无 WAL 时为空操作，写临时文件/fsync/rename 失败返回 `SHUYUAN_ERR_IO` 且旧 WAL 不变。主机测试覆盖压缩、重开、空账本；QEMU `system_V` / `userdata_V` 预置 4,480,000 B 的 `T-COMPACT` 孤儿 WAL，启动压缩把 WAL 重写为空账本；typed 客户端随后写入 7 条记录，最终 701 B，typed 客户端 `exit code : 0`。提交 `ceb3b7c`；`compliance` #140 与 `host-tests` #4 均 success、0 annotations。任务 WAL 已补 4 MiB 压缩，仍无历史归档/轮转；真实掉电/内核崩溃未做；WAL syscall 与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败注入已补（见下条）。
>
> **2026-12-12 任务 WAL 压缩**：`TaskLedger` 增加 `Compact()` / `CompactLocked()`；追加后 WAL 达到 4 MiB 时按当前任务记录排序生成快照，写临时文件、`fsync`、`rename` 原子替换并换 fd；失败保留旧 WAL。`Create` 改为先把新记录放入内存再追加，避免触发压缩时快照漏掉刚创建的任务；写失败再回滚。主机测试新增 `TestTaskWalCompact`，覆盖压缩、重开、空账本，总数 `182/182 PASS`。QEMU `system_W` / `userdata_W` 预置 `T-BIG` 的 45,365 条历史记录、4,480,029 B；typed 客户端首次追加越过阈值后，最终 `closure.wal` 5,326 B、36 条，`T-BIG` 仍可读回 version=45365，三条测试均 `exit code : 0`。提交 `db15eeb`；`compliance` #142 与 `host-tests` #6 均 success、0 annotations。任务 WAL 仍无历史归档/轮转；真实掉电/内核崩溃未做；父目录 `fsync`、WAL 路径级与资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败注入已补（见下条）。
>
> **2026-12-12 WAL 故障注入与父目录 fsync**：`TaskLedger::CompactLocked()` / `ResourceLedger::CompactLocked()` 在 `rename` 成功后打开父目录并 `fsync`；父目录 `fsync` 失败返回 `SHUYUAN_ERR_IO`，但新快照已替换旧 WAL，头文件契约已明确“不能假设旧 WAL 仍可读”。新增仅测试用的 `tests/wal_fault_inject.c`（`LD_PRELOAD` 拦截 `write/fsync/rename`）和 `tests/wal_fault_test.cpp`；任务/资源各覆盖部分写、追加 `fsync`、压缩临时文件 `fsync`、`rename`、父目录 `fsync` 五种故障，另覆盖资源 `ReleaseAll` 的 `X` 追加部分写与 `fsync` 失败，共 12 个模式、68 项检查全 PASS。资源 `ReleaseAll` 失败会返回 `SHUYUAN_ERR_IO`、内存租约回滚，重开仍持有，不再静默当成已释放。原 182 项状态机/WAL 测试仍全 PASS；x86_64/LoongArch64 `liblingzhong_service.z.so` 重新构建通过。QEMU `system_Z`/`userdata_Z` 四条测试均 exit 0、guard 12/12、`closure.wal` 5,353 B、`resource.wal` 701 B；`system_Z`/`userdata_W2` 预置 4,616,124 B 任务 WAL，typed 追加越过阈值后压到 5,329 B、36 条，`T-BIG` version=45365，四条测试均 exit 0、guard 12/12。仍不是真实掉电/内核崩溃；资源 `ReleaseAll` 的 `X` 追加/`fsync` 失败已做主机注入。
>
> **2026-12-12 任务 WAL 历史归档/轮转**：`TaskLedger` 在压缩前把当前 WAL 复制为 `.archive.1`，旧归档顺移，最多保留两代（`.archive.1`/`.archive.2`）；归档是独立副本，不参与启动重放；空 WAL 不归档，复制/重命名失败时旧主 WAL 不变。新增 `task_archive`、`task_archive_rotation`、`task_archive_copy` 三个故障注入模式，并强化父目录 `fsync` 用例；主机测试 182/182、15 个 WAL 模式 102 项检查全 PASS，x86_64/LoongArch64 构建通过。QEMU `system_Zarch`/`userdata_Zarch` 预置 4,480,759 B 任务 WAL，typed 追加越过 4 MiB 后主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在，demo/closure/typed/guard 四条 exit 0。归档只证明 ext4 上实际生成与保留，未做掉电/崩溃恢复演练；归档不是审计链，也不替代 `维岳空间` 的正式归档回执。
>
> **2026-12-13 任务 WAL 归档只读校验/恢复演练**：`TaskLedger` 新增 `ReadArchive(int, std::vector<TaskRecord>&)`，复用 `LoadLocked()` 的只读解析器，按 `taskId` 排序返回；归档缺失 `-2`、代数越界 `-1`、校验失败 IO；不修改主 WAL、不接入启动重放。新增 `task_archive_restore` 16 项：读取归档、缺代/越界、复制 `.archive.1` 为 `.recovered` 后由新账本重放、损坏尾部拒绝；主机 182/182、16 模式 118 项全 PASS，x86_64/LoongArch64 库均导出 `ReadArchive`。QEMU `system_Zrestore`/`userdata_Zrestore` 用新库复跑 4,480,759 B fixture：四条测试 exit 0，主 WAL 4,806 B、`.archive.1` 4,480,885 B、`.archive.2` 不存在、`resource.wal` 1,402 B，尺寸与归档增量一致。边界：恢复演练是主机侧复制归档后重开，不是服务级自动替换；真实掉电/内核崩溃恢复仍未做。
>
> **2026-12-13 任务 WAL 离线恢复 API**：新增 `TaskLedger::RestoreWalFile(walPath, generation, backupPath, restoredCount)`：只读校验归档 → 复制临时文件并复验 → 对旧主 WAL 建 `.corrupt.<epoch>.<pid>` 硬链接备份 → `rename` 原子替换 → `fsync` 父目录。主 WAL 不存在时允许直接恢复，备份路径为空；归档缺失/校验失败/复制/link/rename 失败返回错误并尽量保留旧主 WAL；最终父目录 `fsync` 失败时新主 WAL 已可见、备份存在、返回 IO。新增 `task_archive_restore_file` 20 项：损坏主 WAL 恢复、备份内容、重开、缺代、损坏归档拒绝、主 WAL 缺失恢复；主机 182/182、17 模式 138 项全 PASS，x86_64 172,912 B、LoongArch64 209,600 B。该 API 是离线恢复原语，不自动在服务启动时调用，调用方必须先停服务/关闭账本；提交 `1c18eb6`，`compliance` #149 与 `host-tests` #11 均 success、0 annotations；服务级自动恢复仍缺。
>
> **2026-12-13 任务读接口属主校验（CR-001）**：`LingzhongService::GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 原先只读账本、不校验调用方，任何系统调用方可跨 UID 读任务结果/版本/终态；现补 `CheckTaskOwnership()`，空 taskId 返回 `-3`，非属主返回 `SHUYUAN_ERR_PERMISSION_DENIED`（-4），特权 UID 保持放行。`shuyuan_status --guard` 新增 `read_result_denied` / `read_version_denied` / `read_state_denied` 三项，QEMU `system_CR01.img` + 干净 `userdata_CR01_clean.img` 上三项均 `ret=-4`、`victim_state_intact=ok`，guard 16 项全 PASS、`guard_rc=0`；demo/closure/typed 三条仍 `exit code : 0`。边界：`LingtaiService::GetTaskOwner` / `GetTaskStatus` 仍公开，属系统内元数据读面，未在本轮收紧。
>
> **2026-12-13 和鸣 steps 边界（CR-002）**：`HemingService::DispatchPlan` 的 `steps` 原先收下即丢，既不校验也不记录，调用方可塞无界文本；现增加 `HEMING_MAX_PLAN_STEPS_BYTES = 64 KiB`，超限返回 `SHUYUAN_ERR_INVALID_PARAM`（-3），并记录 `steps_bytes`。`steps` 仍不持久化/不执行，接口注释改为“第一版兼容字段”，避免把占位接口写成真实派发。guard 新增 `oversized_steps_rejected`，QEMU 上 `oversized_dispatch_ret=-3`、未产生 collabId；属主正常派发仍 `0`，demo/closure/typed 三条仍 `exit code : 0`。安全模型与未决项见根目录 [`SECURITY_MODEL.md`](SECURITY_MODEL.md)。提交 `5daf71f`；`compliance` #150 success、0 annotations；`host-tests` 未因本路径触发，最新仍为 #11（`1c18eb6`）。
>
> **2026-12-13 task.* 控制动作 fail-closed（CR-003 策略层）**：`PolicyEngine` 原先对 `task.dispatch` / `task.finish` 返回 `Allow("policy.task.control")`，等于特权 UID 自动放行；现改为 `NeedsApproval`，`LegacyPreAuthorizeBridge` 映射为 `VERDICT_PENDING`。知止安全核心 `44/44 PASS`，`bridge_dispatch_pending` / `bridge_finish_pending` 通过；QEMU `system_CR06.img` + 新复制 `userdata_CR06_clean.img` 上 demo/closure/typed/guard 四条均 `exit code : 0`，guard 22 项全 PASS、`guard_rc=0`；x86_64/LoongArch64 `libjingzhi_service.z.so` 构建通过。提交 `df173f7`；`compliance` #155（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49022277688`）success；`host-tests` 未因本路径触发，最新仍为 #11（`1c18eb6`）。边界：没有审批令牌签发/消费 IPC 与 UI，`task.*` 当前停在 PENDING，不可执行；这不是完整 CR-003 闭环。QEMU 进程 100 秒被 timeout 是 `watchdog_service` 重启循环，不是测试失败。
>
> **2026-12-13 资源授权与终态并发（CR-004）**：`AcquireResource` / `GetResourceUnits` / `ReleaseResource` 本就走 `CheckTaskOwnership`，但此前 guard 没有资源负向用例；现补非属主借入/查询/释放均 `-4`。CR-004 的终态/资源锁拆分补 4 轮双线程回归：同一任务同时执行 `FinishTask` 与 `AcquireResource`，要求终态 `done`、借入返回 `0` 或 `SHUYUAN_ERR_STATE_INVALID`（-7）、最终余额 0；`system_CR05.img` + 由 `userdata.img` 新复制的 `userdata_CR05_clean.img` 上 demo/closure/typed/guard 四条均 `exit code : 0`，guard 22 项全 PASS、`guard_rc=0`，`terminal_acquire_race=ok`、`terminal_race_units_zero=ok`。提交 `4342d42`；`compliance` #153（`https://github.com/cnbprd/Shuyuan-AgentOS/actions/runs/49020584250`）success；`host-tests` 未因 `tools/shuyuan_status` 路径触发，最新仍为 #11（`1c18eb6`）。边界：QEMU 4 轮短并发不等于真机长时间压力；上一轮 `system_CR04` 的 21 项（不含 `ReleaseResource` 负向）也 PASS，证据 `/root/oh/qemu_CR04_clean2.log`。
>
> **2026-12-13 执行层特权跨属主绕过（CR-006，已收窄为 fail-closed）**：`LingzhongService::CheckTaskOwnership` 对 `IsPrivilegedUid` 直接返回 OK，导致 root/system 可代任何任务 `FinishTask`；和鸣 `DispatchPlan` 同样以 `IsPrivilegedUid` 短路属主校验。修复：两处都改为“特权且非属主 → `SHUYUAN_ERR_PERMISSION_DENIED`”，属主本人路径不变。设备证据（CR09）：system 对 root 任务派发/收口均 `-4`，root 收口自己的任务仍 `0`/`done`；demo/closure/typed/guard 全 exit 0、guard 25/25。剩余：带凭证的 V2 放行通道未实现，CR-005 仍是“拒绝优先”。
> **2026-12-13 注入踩坑两条**：① init 服务的 `path` 必须指向 `/system/bin/`，脚本放 `/system/etc/init/` 会报 `pathArgs invalid`（首轮 `shuyuan_cross_owner` 起不来）；② `/data/local/tmp` 属主是 2000，system(1000) 写不进去，system 侧日志必须落 `/data` 根，否则探针静默无输出。
> **2026-12-13 CR-005 V2 放行通道（和鸣/令终执行点已接）**：`IHemingService` 尾部追加 `DISPATCH_PLAN_WITH_APPROVAL=4`、`ILingzhongService` 尾部追加 `FINISH_TASK_WITH_APPROVAL=12`（虚表只追加不改序）；两侧 Proxy/Stub/Service 全链路实现。服务侧逻辑：先 `QueryTaskOwner`，属主本人回退旧接口；非属主且非特权 → `-4`；特权但 `approvalId` 为空 → `-4`；否则按 `subject=uid:<caller>`、`action=dispatch:<planId>` / `finish:<taskId>` 调 `PreAuthorizeWithApproval`，非 `OK` 或非 `ALLOW` → `-4`。令终额外把 `FinishTask` 主体抽成私有 `FinishTaskInternal`，V2 审批通过后复用之，否则会再撞 CR-006 的“特权跨属主”守卫。设备三段式（system 申请 → root 审批 → system 消费）：`request verdict=2`（PENDING，两张 `apr_*`）、`approve ret=0` ×2、`mismatch dispatch T2 ret=-4`、`approved dispatch T1 ret=0 collab=C-3003`、`replay dispatch ret=-4`、`approved finish ret=0 state=done`、`replay finish ret=-4`，六项全 `ok`；无凭证负向仍 `-4`；approver 自检五项 `ok`；demo/closure/typed/guard 全 exit 0、guard 25/25。边界：灵台状态机宏观拦截未接；审批人仍只有 root；审批存储仅内存；TTL 300s 过期与 `shell.exec` 伪装 `file.read` 的设备侧负向未跑。证据 `/root/oh/qemu_CR10_clean2.log`、`userdata_CR10_clean2.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`。
> **2026-12-13 复用脏 userdata 的第三次复现**：直接以已跑过 CR09 的 `userdata_CR09_clean5.img` 复制出 `userdata_CR10_clean.img` 启动，typed 测试 `exit 32`（旧 WAL 状态污染）；由 `userdata.img` 新复制 `userdata_CR10_clean2.img` 后 demo/closure/typed/guard 四条全 `0`。结论不变：验收镜像必须用未跑过的 userdata，复用镜像只能做冒烟。
> **2026-12-13 其余任务写动作仍对特权跨属主放行（CR-010，当时未修）**：CR-006 只堵了 `DispatchPlan` 与 `FinishTask`。核对发现 `LingzhongService::TransitionTask` / `AttachTask` / `SetTaskDeadline` 与 `AcquireResource` / `ReleaseResource` 仍走 `CheckTaskOwnership`，而该函数对 `IsPrivilegedUid` 直接返回 OK，所以 root/system 代任何任务改状态、挂接、改截止时间、动资源都不留审批，也没有 `-4`。这不是“新引入的洞”，是 CR-005 接线只覆盖两处执行点的必然残留。处置建议：对这几类特权跨属主一律 fail-closed，或复用 V2 凭证（`transition:<taskId>` 等动作串）。本轮不改代码，先入账，避免把“审批已在执行层强制”写成全称命题。
>
> **2026-12-13 CR-010 统一网关收窄（已关闭，QEMU `system_CR11` / `userdata_CR11_clean7` + `clean8`）**：`LingzhongService` 新增私有 `EnforceWriteOwnership(taskId, verb, approvalId)`，`AttachTask` / `SetTaskDeadline` / `TransitionTask` / `AcquireResource` / `ReleaseResource` 全部先过它。`CheckTaskOwnership` 对特权直接 OK，所以网关再查一次灵台属主：属主本人放行；属主不同且 `approvalId` 为空 → `-4`；有凭证则按 `subject=uid:<caller>`、`action=<verb>:<taskId>` 调 `PreAuthorizeWithApproval`，非 `ALLOW` → `-4`；灵台 `NOT_FOUND` 的纯本地任务（只有特权能创建、无跨属主受害者）放行。接口只在 `FINISH_TASK_WITH_APPROVAL=12` 后尾部追加 `ATTACH_TASK_WITH_APPROVAL=13` / `SET_TASK_DEADLINE_WITH_APPROVAL=14` / `TRANSITION_TASK_WITH_APPROVAL=15`，旧接口主体抽成 `*Internal` 供审批通过后复用，避免二次撞守卫。敬止 `LegacyAllowedVerbs()` 与 `MapLegacyVerb` 补 `attach` / `deadline` / `transition` / `resource`，`PolicyEngine::Evaluate` 的 `NEEDS_APPROVAL` 分支扩到六类 `task.*`，host 安全核心仍 `56/56 PASS`（含 `approval_unknown_denied`）。设备侧：五个凭证 `dispatch:T1` / `finish:T1` / `attach:T3` / `deadline:T1` / `transition:T3`，root 全部批准 `ret=0`；断言 `cr010_attach_no_token_denied=ok`（旧 `AttachTask(T3)` `-4`）、`cr010_action_mismatch_denied=ok`（attach 凭证改 T2 截止时间 `-4`）、`cr010_attach_ok=ok`（`0`）、`cr010_attach_replay_denied=ok`（`-4`）、`cr010_deadline_ok=ok`（`0`）、`cr010_deadline_replay_denied=ok`（`-4`）；clean8 补 transition 四项：`cr010_transition_no_token_denied=ok`（旧闭环客户端 `TransitionTask(T3)` 空凭证 `-4`）、`cr010_transition_mismatch_denied=ok`（transition 凭证打 T1 `-4`）、`cr010_transition_ok=ok`（`0`、`state=PLANNING`）、`cr010_transition_replay_denied=ok`（`-4`）；十项全 `ok`，V2 六项仍全 `ok`、`result=PASS`；demo/closure/typed/guard/approver/cross_owner 六条 exit 0，guard 25/25。边界：资源动作无 `*WithApproval` 变体，特权跨属主恒 `-4`；灵台未登记任务放行是受信管理面边界（2026-12-23 已补洞，见下条）；降级伪造未跑（TTL 见下条）。定位 typed `exit 28` 时曾临时写 `/data/shuyuan_transition_debug.log`，确认旧镜像残留后移除，clean7 已无该文件。证据 `/root/oh/qemu_CR11_clean7.log`、`/root/oh/qemu_CR11_clean8.log`、`userdata_CR11_clean8.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/local/tmp/shuyuan_guard.log`、`/local/tmp/shuyuan_cross_owner.log`；代码提交 `76eb46b`、`bd7c4c7`。
>
> **2026-12-23 CR-010 网关补洞（特权 UID 借 `NOT_FOUND`/灵台不可达绕过审批）**：原 `EnforceWriteOwnership` 对灵台 `NOT_FOUND` 直接返回 OK，理由是“纯本地任务只有特权能创建、无跨属主受害者”。该前提不成立：灵台任务表只在内存、令终 `TaskLedger` 落 WAL，灵台重启/终态回收后旧任务在本地账本仍有属主（root 用 `AttachTask` 建出的本地任务也记 `uid:0`），system(1000) 可对 root/2000 的本地任务直接 `AttachTask`/`SetTaskDeadline`/`TransitionTask`/资源动作而不持凭证；且 `QueryTaskOwner` 在灵台 `GetSystemAbility` 返回空时把 SA 不在线映射成 `SHUYUAN_ERR_NOT_FOUND`，灵台不可达期间任意特权调用方同样被放行。修复：新增 `lingzhong/services/include/lingzhong_write_policy.h`（`ParseOwnerUid`、`EvaluatePrivilegedWrite`）；灵台 `NOT_FOUND` 时回查 `TaskLedger::Get` 的本地 `owner`，本地无记录才允许全新纯本地任务，本地有记录则属主相同放行、跨属主/属主串不可解析一律走 `PreAuthorizeWithApproval`（无凭证 `-4`）；`QueryTaskOwner` 对灵台 SA 缺失返回 `SHUYUAN_ERR_IPC`，策略 `DENY_LOOKUP` 原样返回错误。验证：`write_ownership_policy_test 20/20`、令终 closure 主机全套（`closure 202/202`、`input_policy 19/19`、`write 20/20`、`resource 54/54`、WAL 19 模式全 PASS）；旧/新对比 harness 7/7（灵台重启后 root 任务被 system 改、root 本地任务被 system 改、灵台不可达三条旧 `ALLOW(no approval)` → 新 `REQUIRE_APPROVAL(no token -> -4)` / `DENY_LOOKUP(fail-closed)`；同属主与全新本地任务保持 ALLOW）；WSL OpenHarmony 树 x86_64 与 LoongArch64 `lingzhong_service.o` 编译通过。边界：未跑 QEMU/3A6000 设备探针、未重建镜像；`system(1000)` 写灵台审批三态属 INV-18/INV-21 既有边界，不在本轮；`FinishTask`/`FinishTaskWithApproval` 本地跨属主收口保持原有 fail-closed，不读本地属主回退。证据：`/tmp/lingzhong_cr010_oldnew.log`、`C:\Users\yangmengke\AppData\Local\Temp\lingzhong_cr010_oldnew.cpp`。

> **2026-12-13 审批 TTL 过期设备验证（clean10）**：root 建 T4 并挂接，system 申请 `deadline:T4` 凭证，root 批准后 system 等 320 秒（> 300 秒 TTL）再调 `SetTaskDeadlineWithApproval(T4)`，返回 `-4`；断言 `ttl_expired_approval_denied=ok`、`[shuyuan-ttl] result=PASS`。同轮十项 CR-010、六项 V2 仍全 `ok`，approver 六条批准 `ret=0`，六条测试 `exit 0`（cross_owner 365 秒退出）。踩坑两条：`status_client.cpp` 未转发新 `--ttl-expiry-probe`，首轮被当普通状态查询返回 0，补转发后进入探针；root 批准循环原从固定下标 4 开始，T4 加入后第 5 行是 `subject`，出现 `approve id=uid:1000 ret=-2`，改为按 `apr_` 前缀筛选后通过。证据 `/root/oh/qemu_CR11_clean10.log`、`userdata_CR11_clean10.img` 的 `/data/shuyuan_v2_probe.log`、`/data/shuyuan_v2_approver.log`、`/data/shuyuan_cross_diag.log`；代码提交 `c05d9ca`。

> **2026-12-13 debugfs 注入带空格路径失败**：`debugfs -R "write /mnt/f/ShuyuanAgent OS/... targets"` 会把源路径按空格截断，写入静默失败（本次两个 init 脚本首轮未进镜像）。处置：先把脚本 `cp` 到 `/tmp` 无空格路径再 `write`，写完用 `ls -l /system/bin` 复核。

> **2026-12-13 审批人工具与设备正向探针（CR-005 第一步）**：新增 `shuyuan_status --approval-probe` / `--approve <id>`，以 root 运行；`system_CR08.img` + 新复制 `userdata_CR08_clean2.img` 上 `request_pending` / `unconfirmed_still_pending` / `approve_ok` / `consume_allow` / `replay_denied` 五项全 `ok`、`approver_rc=0`，demo/closure/typed/guard 四条仍 `exit 0`、guard 25 项全 `ok`。首版探针把参数扫描写成从 `argv[1]` 开始，漏掉位于 `argv[0]` 的 `--approval-probe`，返回 `rc=69`（usage）；改为从 `argv[0]` 扫描后通过。边界：root 自请自批，不是跨 UID 审批；执行路径仍未接线，CR-005 未关闭。证据 `/tmp/shuyuan_approver_cr08b.log`、`/root/oh/qemu_CR08_clean2.log`。


> **2026-12-13 审批未接入执行路径（CR-005）**：核对 `lingzhong` / `lingtai` / `heming` / `jianguan` 服务代码与 `tools` 客户端，`IJingzhiService` / `PreAuthorize*` 的调用只出现在 demo 的 `allow:query:demo` 预检与 guard 测试里；没有任何派发、收口或资源动作在执行前查询敬止。因此 `task.dispatch` / `task.finish` 现在是“可查询的 PENDING 策略”，不是“执行前强制”。guard 的 `own_dispatch_ret=0`（uid 2000 派发成功）是直接证据：和鸣 `DispatchPlan` 只做任务属主校验，不问审批。处置前不得把 `task.*` 的 PENDING 写成已强制执行；接线方案见 `SECURITY_MODEL.md` §8 第 5 条。

> **2026-12-13 task.\* 审批 IPC（CR-003 续）**：在 `IJingzhiService` 末尾追加 `REQUEST_APPROVAL=4` / `APPROVE=5` / `PRE_AUTHORIZE_WITH_APPROVAL=6`，`LegacyPreAuthorizeBridge` 实现签发/确认/一次性消费：凭证经 `ComputeEffectDigest` 绑定主体+动作+任务+资源+参数摘要+标签+来源，TTL 300 秒，`ApprovalStore` 防重放，待审批表上限 64、满时 fail-closed。审批人固定 root（uid 0），system（1000）可申请但不能自批；策略本身 `DENY` 的动作不能被审批升级为 `ALLOW`。知止安全核心新增 12 项，`56/56 PASS`；guard 新增 3 项（非特权申请不签发、审批返回 `-4`、消费不执行），25 项全 `ok`。QEMU `system_CR07.img` + 由 `userdata.img` 新复制的 `userdata_CR07_clean.img` 上 demo/closure/typed/guard 四条均 `exit code : 0`。首轮试跑出现 `shuyuan_demo_test exit 139`：原因是审批方法最初插在接口中间，改变了既有虚表槽位，旧 demo 二进制错位调用；改为追加到接口末尾并重建 demo 后消除。边界：审批存储仅内存、无审批 UI、设备侧只验证负向路径，正向链路只在主机测试跑通；**并且 `lingtai` / `lingzhong` / `heming` 都未调用 `PreAuthorize*`，审批不是执行前强制点（CR-005）**——guard 里 uid 2000 的 `own_dispatch_ret=0` 即证据。不得写成“CR-003 已完整闭环”。证据 `/root/oh/qemu_CR07_clean.log`、`/tmp/shuyuan_guard_cr07.log`；提交 `640c17a`，`compliance` #157 与 `host-tests` #12（closure + security）均 success。

> **2026-12-12 和鸣 plan 归属**：`HemingService::DispatchPlan` 不再只做“特权 UID 放行”。它先向灵台 `GetTaskOwner` 查 `planId` 对应任务：灵台不可达/任务不存在返回 `SHUYUAN_ERR_NOT_FOUND`（-2）或 `SHUYUAN_ERR_IPC`（-1），非属主且非特权返回 `-4`；特权身份可代编排层下发，但同样不能对不存在的任务凭空建协作实例。`demo_client` 把真实任务 ID 写入 `/data/shuyuan_demo_task.txt`，`shuyuan_status --guard` 以 uid 2000 读取该 ID，新增四项检查：非属主派发被拒、缺失任务被拒、属主本人可派发、协作状态为 `dispatched`。QEMU `system_X` / `userdata_X4` 实证四项全部 PASS（`dispatch_ret=-4`、`dispatch_missing_ret=-2`、`own_dispatch_ret=0`、`own_collab_ret=0 status=dispatched`），demo/closure/typed 三条链路仍 exit 0。该轮 guard 两项旧授权检查 FAIL，后续查明是 `system_X` 镜像里的 `libjingzhi_service.z.so` 仍是 11-29 旧包，不含 12-01 已落地的服务端动词白名单；换 `system_Y` + 12-12 重建的敬止库后，guard 12 项全 PASS、`guard_rc=0`，`allow:rm-rf` 返回 `verb not in server allowlist`，非特权 `allow:query:demo` 返回 `untrusted caller uid=2000`。这是部署副本旧、不是策略缺失。证据 `/root/oh/qemu_X4.log`、`/root/oh/qemu_Y2.log`、`userdata_Y.img` 的 `/local/tmp/shuyuan_guard.log`。

> **2026-12-13 知止结构化授权接口虚表错位（CR-011，已修复）**：`AuthorizeToolCall` 首版被声明在 `IsReady` 之后、`RequestApproval` 之前，C++ 虚表按基类声明顺序生成，导致旧 `shuyuan_status` 的 `RequestApproval`/`Approve` 槽位整体后移；设备上表现为 `shuyuan_status` 在 `libutils.z.so` 两次 segfault，百工自身仍 PASS。修复为把 `AuthorizeToolCall` 移到 `IJingzhiService` 最后一个虚方法之后，只在尾部追加；重建接口库后保留旧 `shuyuan_status` 二进制复跑，segfault 消失、`shuyuan_guard_test exit 0`。这与历史 `shuyuan_demo_test exit 139` 同类，说明“接口尾部追加”必须写进验收：旧客户端 + 新库必须至少跑一条设备用例。证据 `qemu-baigong-prefix.log` / `qemu-baigong-fix.log`。
>
> **2026-12-13 首个受治理能力闭环（A，百工 file.read）**：知止新增 `AUTHORIZE_TOOL_CALL=7` 结构化授权 IPC，把 `taskId/action/resource/argsDigest/dataLabel/provenance` 绑进效果摘要；百工执行器只读 `/data/shuyuan/baigong/`、`O_NOFOLLOW`、普通文件、<=64 KiB，回执带内容 SHA-256。主机安全核心 `70/70 PASS`（含 `structured_caller_mismatch_denied`）；QEMU `system_baigong3.img` + 干净 userdata 上主链路 `result=PASS`，四组负向（重放、`shell.exec`、错配、伪装）全 `ok`。边界：root 单进程自批，不证明跨 UID 审批人分离；审批凭证仅内存；`AuthorizeToolCall` 未查灵台任务属主；审计仍内存链。详见 [`42-百工首个受治理能力闭环.md`](42-百工首个受治理能力闭环.md)。

> **2026-12-14 结构化授权未校验任务属主（CR-012，已修复）**：A 的 `AuthorizeToolCall` 只把 `taskId` 纳入效果摘要，服务侧仅校验调用方是 root/system；system(1000) 因此可以对 root(0) 的任务申请/消费能力凭证，执行器按 `taskId` 记审计时可能把责任记到别人头上。修复分两层：`LegacyPreAuthorizeBridge` 增加 `TaskOwnerLookup`，策略评估前查任务属主，查询失败/任务不存在/属主不等于 IPC caller UID 一律 `DENY`；`JingzhiService::OnStart` 注入 `samgr -> LINGTAI_SA_ID(9901) -> GetTaskOwner`，桥在锁外执行 IPC，避免灵台卡顿串行阻塞全部审批。随后自查发现“未注入 `TaskOwnerLookup` 时静默跳过校验”仍是 fail-open，已改为**未注入即 DENY**（`task owner lookup not configured`），不再依赖服务记得接线。host 新增 `structured_task_owner_missing_denied` / `structured_task_owner_mismatch_denied` / `structured_task_owner_unconfigured_denied`，`73/73 PASS`。设备侧 `system_baigong5.img` + 干净 `userdata_baigong_owner4.img`：root 建 T1，system 调 `AuthorizeToolCall(file.read,T1)`，得 `ret=0 verdict=1 reason=task owner mismatch`，`structured_cross_owner_denied=ok`；百工主链路仍 `result=PASS`（任务 `T-1797181595664726-157-2`、approval `apr_e529e8e757db29eb`），`owner-root rc=0`、`owner-system rc=0`、guard exit 0。边界：`subject` 仍是自报字符串；root 自批与跨 UID 审批人分离未证明；属主绑定不等于证书身份。证据 `evidence/2026-12-14-structured-task-owner/`（`qemu-owner4.log`、`cross-owner-probe.log`、`SHA256SUMS`）；代码提交 `8dcd3a8`，接线提交 `0451c03`；CI `compliance` #173（run `49138986061`）与 `host-tests` #17（run `49138986125`，security + closure）均 success。

> **2026-12-14 CR-012 补强：审批人分离**：新增 `--structured-approver-request/approve/consume` 设备探针，证明 system(1000) 只能申请、不能自批（`Approve` 返回 `-4`）；root(0) 独立审批后，root 用自己的 UID 消费 system 的凭证仍被 `task owner mismatch` 拒绝；system 最终消费 `verdict=ALLOW reason=approval consumed, approver uid=0`，读取私有文件 34 B、SHA-256 `26a0da88...`，重放 `DENY`。这补上了“root 单进程自批”的证明缺口，但审批人仍只有 root 一个 UID，未证明多级/双人审批、UI、持久化。干净 `userdata_baigong_owner10.img`（`scripts/qemu-clean-userdata.sh` 删除旧 WAL/marker）同一轮复跑百工：`shuyuan_baigong result=PASS`、`baigong_shell_denied=ok`、`baigong_disguise_denied=ok`，typed `exit 0`。镜像 `system_baigong8.img`（`fcf766ae...`）+ `userdata_baigong_owner10.img`（运行前 `c75bbc5f...`、运行后 `0357b223...`）；证据 `evidence/2026-12-14-structured-approver-separation/`。

> **2026-12-14 CR-012 补强：灵台 PENDING 锁**：此前 `LingtaiService::UpdateTaskStatus` 接受任意非空状态，`HemingService::DispatchPlan` 只查任务属主，知止 PENDING/ALLOW 不回写灵台，导致“审批中”任务仍可被属主派发。本轮补第一版状态锁：知止 PENDING 回写 `pending_approval`，只有持凭证消费后的 ALLOW 回写 `approved`（公开 `file.read` 的 ALLOW 不落 `approved`），回写失败 fail-closed；和鸣派发前查任务状态，`pending_approval` 返回 `-4`；灵台对 `pending_approval` 加锁，只允许转 `approved` 或终止态，重复置 `pending_approval` 幂等。设备 `system_pending_lock12.img` + 干净 `userdata_pending_lock16.img`：system 申请后 `structured_pending_dispatch_denied=ok`（`-4`），root 批准、system 消费后 `structured_post_approval_dispatch_ok=ok`（`0`/`C-3003`），百工 `result=PASS`、`failed=0`，typed/guard 均 `exit 0`，无 `Kernel panic`。边界：只封 `pending_approval`，未申请审批的 `pending` 任务仍可派发；root/system 特权管理面仍可置 `approved`，审批人仍只有 root 一个 UID；状态查询与派发是两次独立 IPC，存在 TOCTOU 窗口。证据 `evidence/2026-12-14-lingtai-pending-lock/`。

> **2026-12-14 CR-012 补强：派发预占（关掉 TOCTOU）**：上一条留的“状态查询与派发是两次独立 IPC”是真的可以利用：和鸣查到 `approved` 之后、真正派发之前，只要知止把任务改成 `pending_approval`，这次派发就会穿过 PENDING 锁。本轮把判定搬进灵台的锁内——`ILingtaiService` 尾部追加 `BeginDispatch` / `AbortDispatch`（消息码 9 / 10，只对 root / system 开放），同一 `mutex_` 内完成“检查 + 置 `dispatched` + 记 `collabId` + 记预占前状态”；`AbortDispatch` 按 `collabId` 精确回滚，错配一律 `-7`，不能撤别人的预占。判定：不存在 `-2`、`pending_approval` `-4`、终态 `-7`、同 `collabId` 幂等 `0`、不同 `collabId` `-7`（一任务双派发）。和鸣删除状态预检，改为“本地占位 → 原子预占 → 失败撤回”，带审批路径先消费凭证再预占（保重放语义，预占失败即作废凭证且不派发）。设备 `system_dispatch_atomic14.img` + 干净 `userdata_dispatch_atomic20.img`：`dispatch_reserve_ok`、`dispatch_double_reserve_denied`（`-7`）、`dispatch_wrong_abort_denied`（`-7`）、`dispatch_abort_ok`、`structured_pending_dispatch_denied`（`-4`）、`structured_post_approval_dispatch_ok`（`0`/`C-3005`）、`structured_redispatch_denied`（`-7`）全 `ok`；百工 `result=PASS`、v2/CR-010 全 `ok`、各服务 `exit 0`、无 `Kernel panic`。残余边界：审批消费与预占仍跨两个 SA，无两阶段提交，预占失败只作废凭证不误放行；`AbortDispatch` 仅被探针覆盖；预占状态在内存，重启清空。证据 `evidence/2026-12-14-lingtai-dispatch-reservation/`。

> **2026-12-14 执行端不校验派发归属（CR-013，已修复）**：这是把 A 的“五段闭环”当全称命题时最容易被放过的一处。`shuyuan_baigong` 的 `PrepareTask` 调完 `DispatchPlan` 就把 `collabId` 丢掉了，`RunProbe` 后续所有读取只问知止；换句话说，**和鸣派发这一段对执行没有任何约束力**——只要能拿到 `AuthorizeToolCall` 的 `ALLOW`，就可以跳过派发直接执行。CR-012 与 PENDING 锁封的是“派发要不要审批”，没封“派发是不是必须存在”。修复：`ILingtaiService` 尾部追加 `VerifyDispatch`（消息码 11，判定：不存在 `-2`、`collabId` 空 `-3`、非特权 `-4`、`dispatchCollab` 不匹配或已进终态 `-7`、匹配 `0`）；百工执行收敛到 `ExecuteRead`，顺序固定为 **`VerifyDispatch` → 知止授权 → 读文件**，错 `collabId` 在第一道闸就被拒、不会消耗刚批准的凭证。一个实现陷阱：第一版按 `status == "dispatched"` 判，会在“先派发、后消费审批”的百工路径上把合法执行拒掉——知止消费后会把状态改写成 `approved`，派发关系由独立字段 `dispatchCollab` 表达，最终改为“预占匹配 + 未进终态”。设备 `system_dispatch_verify15.img` + 干净 `userdata_dispatch_verify21.img`：`baigong_undispatched_execute_denied=ok`（只立案+挂接、不派发，读公开文件 `-7` stage=1）、`baigong_wrong_collab_denied=ok`（`-7` stage=1）、`baigong_execute_allow=ok`（错 collab 之后仍读到 34 B、`26a0da88...`，证明凭证未被误耗）、`dispatch_verify_ok=ok`、`dispatch_verify_wrong_denied=ok`（`-7`）；百工 17 项全 `ok`、v2/CR-010/结构化消费全 `ok`、各服务 `exit 0`、无 `Kernel panic`。残余边界：`VerifyDispatch` 只回答派发归属，不放行也不消费凭证；`collabId` 可猜，动作门槛仍靠知止的 action+resource+digest 绑定；派发关系在内存，重启清空。证据 `evidence/2026-12-14-dispatch-verify-anchor/`。

> **2026-12-14 部分关闭（CR-014）：`subject` 仍是调用方自报，但入口有门；原来真正裸奔的是审计入口**
>
> **先更正上一版这条的错误写法。** 上一版写“任何进程都能以别人的名义申请，审计里会出现 `uid:0` 而实际是 uid 1100”——读源码后确认这是**夸大**。`JingzhiService::AuthorizeToolCall` 在第 389–396 行对 `!IsPrivilegedUid(callerUid)` 直接返回 `VERDICT_DENY`（`reason="untrusted caller uid=..."`）；`Approve` 只接受 uid 0；`RequestApproval` / `PreAuthorizeWithApproval` 都先过 `GateLegacyCaller`。**非特权进程根本走不到 `subject` 被使用的那一步**，设备侧 guard 的 `untrusted_uid_rejected` / `approval_request_untrusted_denied` / `approval_consume_untrusted_denied` 三项也一直为 `ok`。
>
> 收窄后真实的暴露面是两条：
>
> 1. **受信面内可以自称任何主体。** root / system 调用时 `subject` 仍是自报值，system(1000) 可以写 `subject="uid:0"`，审计里就会出现“uid:0 申请了 X”。这不是越权（凭证仍绑定 `subject + action + resource + argsDigest`，且要 root 批准），但它意味着**审计里的主体名只能当声明值，不能当身份**，属 INV-7 已接受风险的范畴。
> 2. **审计入口原来完全没有身份。** `Audit(const std::string&)` 只做空串检查，任何 uid 都能往哈希链追加任意文本，连“是谁写的”都不记录——这才是本轮真正能打的那一处：伪造一条 `uid:0 已批准删除 /data` 就能污染事后取证。
>
> **本轮修的是第 2 条**：`Audit` 由服务端按 `IPCSkeleton::GetCallingUid/Pid` 盖章成 `uid:<uid> pid:<pid> <原文>`，调用方自带 `uid:` 前缀一律 `-4`（否则可以写一条看起来像盖章的假记录）；新增 `IJingzhiService::GetAuditTail`（消息码 8，追加在尾部）只允许 root 读回链尾，`<hash 前 16 位> <decision> <原文>`。设备 `system_audit_stamp17.img`：百工 `baigong_audit=ok`、`baigong_audit_stamped=ok ret=0 lines=8`，`audit_tail` 末行原文 `598b91b5412d2a9b recorded uid:0 pid:135 baigong probe task=T-...-181-3 result=PASS`；guard（uid 2000）`audit_forged_uid_denied` / `audit_write_allowed` / `audit_tail_non_root_denied` 三项按退出码 57/58/59 区分，`shuyuan_guard_test exit 0` 即三项全过。同轮用 `system_dispatch_atomic14.img` 里的旧 `shuyuan_status`（97,216 B，10 槽虚表）跑新库做 ABI 回归：`shuyuan_baigong` / `shuyuan_closure_typed_test` / `shuyuan_guard_test` 等七个进程 `exit 0`，无 `segfault`，`structured` / `cross-owner` / `v2` 三份探针 `result=PASS`。
>
> 残余边界：`subject` 与 UID 仍未绑定（需要组件身份注册表 + 审批 UI 展示真实主体，单改一处只会制造新的不一致）；`GetAuditTail` 是内存链的读取，不等于 WORM，也不等于可作司法证据（INV-5 仍标注“未成立”）；审计链仍在内存，重启即丢。证据 `evidence/2026-12-14-audit-identity/`。

> **2026-12-14 关闭（CR-015）：审计链在内存，重启即抹掉证据；且“审计写不下去”没有定义行为**
>
> 这不是一条越权漏洞，而是一条**证据销毁**路径：`AuditChain` 纯内存，重启后 `seq` 从 0 重新开始。攻击者不需要 root、不需要删文件、不需要留痕，`reboot` 一次，“谁在什么时候读过 `/data/shuyuan/baigong/private.txt`”的全部记录就没了。对一个把“可追责”写进五层闭环的系统，这等于审计这一层只在单次开机内成立。
>
> 第二半更隐蔽：一旦把审计落盘，“文件写不进去 / 读回来对不上”就必须有明确语义。常见错法是忽略写失败继续放行（fail-open），或者让服务进入异常状态（等于用可用性换安全）。这两种在安全工程里都算错。
>
> 修法（`INV-12`）：`AuditLog` 以 `O_APPEND|O_CREAT|O_WRONLY`、`0600` 追加写，每条 `fdatasync`；记录序列化为 14 字段、各自十六进制编码后 `\t` 分隔单行（十六进制让分隔符与换行进不了记录边界，否则一条带 `\t` 的原文就能把“一行一条”撑破）；`AuditChain::Restore` 先 `VerifyRecords`（seq 连续 + prevHash 衔接 + 逐条哈希）再替换内存链；`ConfigureAuditLog` 把“文件不存在=全新设备”与“存在但校验不过=`auditFaulty_`”分开，后者**不覆盖原文件**（保留现场），四个授权入口一律 `DENY reason="audit log unavailable"`。
>
> 设备验证（同一张 `system_audit_persist19.img`，三轮各自用重做的干净 userdata）：boot1 `audit_boot_seq=0`、百工 19/19 `ok`、落盘 55 行；boot2 回填 boot1 的 `audit.log` 后 `audit_boot_seq=55`（正好是 boot1 末条 54 的下一条）、19/19 `ok`、续到 110 行；boot3 改掉第 1 条 `resource` 首字符一位后 `audit_boot_seq=-1`、首条授权 `ret=-4 v=1 reason=audit log unavailable`、`result=FAIL`（预期），篡改文件 `sha256` 未变。
>
> 残余边界（明确不声明）：无签名、无 WORM、无外部锚定，本地 root 可以把整条链按新内容重算重写——哈希链只防“改中间不改后面”，不防“整条重写”；`fdatasync` 不覆盖目录项，异常掉电可能截断最后一条（`Load` 只容忍最后一行无换行）；仍是 QEMU x86_64，未做真实掉电/内核崩溃。取证价值仍受 INV-5 限制。证据 `evidence/2026-12-14-audit-persistence/`；说明见 `42-...md` §5.7、`14-...md` §26。

> **2026-12-14 关闭（CR-016）：审计写入无上界、无限速——任意 uid 可写满磁盘把治理面拖瘫，也可用噪声挤掉证据**
>
> 读源码确认：`JingzhiService::Audit` 只拒空串与 `uid:` 前缀（CR-014），桥接层 `MAX_LEGACY_AUDIT_SIZE = 512` 只限**单条**；`AuditLog` 没有总量上限、没有轮转、没有限流。于是存在一条不需要任何权限的可用性攻击：任意 uid（如 2000）循环追加 → userdata 写满 → `fdatasync` 失败 → `auditFaulty_` → `PreAuthorize`/`RequestApproval`/`PreAuthorizeWithApproval`/`AuthorizeToolCall` 全部 `DENY`。**一个普通进程就能让治理面整体瘫痪**，而且无需 root、无需删文件。即使不写满，高频噪声也能把真实证据挤出可视窗口。
>
> 修法（`INV-13`）：① `AuditLog` 加固段上限（默认 4 MiB，`Open` 用 `fstat` 取实长）、`Rotate()`（`unlink .1` → `rename` → 重开新段），磁盘上界 `2 × maxBytes`；单条超上限不轮转，避免活锁。② 跨轮转仍须是一条连续链：`LoadBoundary()` 读 `.1` 末 64 KiB 取末条，`AuditChain::RestoreFromBoundary` + `VerifySegment` 要求当前段首条 `seq == boundary.seq+1` 且 `prevHash` 衔接，边界只验自身哈希（不回溯 GENESIS）。③ `AuditRateLimiter`（8 桶、60 条/60 秒/uid，uid `0`/`1000` 豁免），超限 `Audit` 返回 false 且**不入链、不落盘**，服务层映射 `-4` + HiLog Warn（选 `-4` 是为了让调用方别当参数错去重试放大洪水）。④ `ConfigureAuditLog` 扩为四态（含“有 `.1`、当前段空”的刚轮转情形）。
>
> 设备验证（`system_audit_throttle21.img`，10 产物注入，干净 userdata）：guard（uid 2000）`flood_allowed=59 first_denied_at=59 unexpected=0`、`audit_flood_throttled=ok`、`audit_tail_ret=-4`、`result=PASS`、`guard_rc=0`；9 个服务全 `exit 0`；`/shuyuan/jingzhi/` 只有 `audit.log`（114 行、74,204 B），无 `.1`（80 条探针远达不到 4 MiB，不触发轮转本身就是断言）。host `115/115`。
>
> 残余边界（明确不声明）：轮转只在 host 触发过——设备上 4 MiB 需 6000+ 条，受 60 条/分钟限制要一个多小时，单次 QEMU 300 s 做不到；轮转后历史只剩“边界段末条 + 当前段”，取证窗口变短是刻意取舍；限流只能减缓证据稀释（非特权约 45 分钟仍可挤掉 4 MiB 窗口），每主体独立审计流与配额隔离未做。证据 `evidence/2026-12-14-audit-throttle/`；说明见 `42-...md` §5.8、`14-...md` §27、`SECURITY_MODEL.md` INV-13。
>
> 同轮另修两个“源码改对、设备没变”的工程坑：guard 单次读 `/data/shuyuan_demo_task.txt` 的启动竞态（改 `WaitTaskIdFromFile(90)`，此前 `guard_test` 无退出码就是它）；注入清单漏了 `shuyuan_closure_client`（设备由 `shuyuan_closure_delay.sh` `exec` 起），此前镜像里跑的是 2026-12-10 的旧二进制——这类“镜像里的不是本轮产物”的问题，靠 `qemu-verify-image.sh` 逐字节复核也发现不了，因为清单本身就漏了，只能靠“设备行为与源码不一致”反推。

> **2026-12-14 关闭（CR-017）：限流表可被身份轮换重置；非特权洪水可轮转掉 root 的审计证据；超长记录静默截断可制造记录碰撞**
>
> 这三条都是上一轮（CR-016）**自己引入或没堵完**的口子，属于“补丁自我否定”类：
>
> 1. **限流表绕过**：`AuditRateLimiter` 只有 8 个桶，桶满时“复用窗口最旧的桶”并把计数清零。攻击者准备 8 个身份轮一圈，就能把自己已被限流的 uid 的配额重置回 0——限流退化成“每个身份各有一份配额”，多身份等于无限。
> 2. **证据可被非特权轮转掉**：所有主体共用 `audit.log` 和一个 4 MiB 窗口。非特权按 60 条/分钟刷约 45 分钟即可触发轮转，`unlink .1` 会把 root/system 的历史记录一起删掉。上一轮文档把这写成“取证窗口变短”，但它实际是“**任何非特权进程都能删掉特权证据**”，性质不同。
> 3. **静默截断**：`Audit` 对超过 1024 字节的记录 `substr` 截断后照常入链、照常算摘要。两条只有第 1024 字节之后不同的记录会变成**同一条**审计，攻击者可以把真正的载荷藏在截断点之后。
>
> 修法（`INV-14`）：① 审计分道——`LegacyPreAuthorizeBridge` 持两条独立链与文件，`uid 0/1000` 进受信道 `<path>.trusted`，其余进不受信道 `<path>`；两道各自回放、轮转、校验，非特权洪水碰不到受信文件。② `ToolCallRequest` 增加 `callerUid` 仅用于分道（不进效果摘要，避免历史凭证失效）。③ 限流桶 8→64，只回收**窗口已过期**的桶，全部有效时拒绝新 uid——多身份不再能洗掉配额。④ 超长记录直接拒绝（服务层 `-3`），不截断。
>
> 设备验证（`system_audit_lane22.img`，10 产物，干净 userdata）：百工 20/20 `ok`（新增 `baigong_audit_lane_routed=ok lane=trusted`），guard 29/29 `ok`、`guard_rc=0`，9 个服务全 `exit 0`。落盘两份文件解码后：`audit.log` 60 条、其中 **59 条是 uid 2000 的 guard 洪水**；`audit.log.trusted` 54 条、**0 条洪水**（`uid:1000` 31、`baigong` 14、`approver` 5、`legacy.audit` 2、`A-1001` 1）。host `145/145`。
>
> 残余边界（明确不声明）：只有两条道，**不是每主体一条**——一个非特权 uid 仍能淹没其他非特权主体的证据，只是碰不到 root/system；受信文件仍可被 root 改写，无 WORM、无外部锚定；空文件与“文件被删”不可区分；轮转仍未在设备触发；磁盘上界变为 16 MiB（两道各 4 MiB × 当前段 + 历史段）。证据 `evidence/2026-12-14-audit-lanes/`；说明见 `42-...md` §5.9、`14-...md` §28、`SECURITY_MODEL.md` INV-14。

> **2026-12-14 关闭（CR-018）：灵台任务表无上界，任意应用可循环建任务把系统服务打爆**
>
> 这是 CR-016/CR-017 同一类问题在另一条写入路径上的复现——前两轮只给**审计**上了界，
> 灵台的 `SubmitIntent` 仍然是“谁来都插一条”：
>
> ```cpp
> taskStatus_[taskId] = TaskRecord { "pending", callerUid };   // 没有任何上限
> ```
>
> 利用成本极低：任何应用（uid 2000）循环调用 `SubmitIntent`，每次只多一个几十字节的
> 记录，但表没有上界，SA 内存随调用次数线性增长，最终 OOM。不需要 root、不需要审批、
> 不需要碰文件；受害者是整条 A 链路——9901 一死，立案、派发、收口全停。这类“上限即攻击面”
> 的问题在 CR-016 的审计日志上已经踩过一次，本轮在任务表上再踩一次，说明**加锁时只想着
> 自己的模块**是不够的。
>
> 修法（`INV-15`）：把准入做成纯函数四态，而不是“满就拒”：
> ① 属主与全局都有余量 → 直接准入；② 属主满但名下有终态 → 回收自己最旧的终态再准入；
> ③ 属主满且全是活任务 → 拒绝（`-6`），**不能借全局余量绕过**；④ 全局满但表内有终态 →
> 回收全表最旧终态；⑤ 全局满且全是活任务 → 拒绝。上界全局 4096、单属主 64；`TaskRecord`
> 增插入序 `seq`，回收按插入序而非 `taskId` 字典序。
>
> 设备验证（`system_task_quota23.img`，10 产物，干净 userdata）：guard 31/31 `ok`、
> `guard_rc=0`。关键数字 `intent_quota_allowed=63 denied_at=63 unexpected=0`：guard 进循环前
> 已有 5 条任务、其中 4 条终态，若无回收会在第 59 次就拒，第 63 次才拒正好证明 4 条终态
> 各被回收一次；随后 `task_table_still_serves=ok` 证明一个属主压满配额后别人的任务仍可查。
> 百工 20/20 `ok`，9 个服务全 `exit 0`。host `14/14`（新增 `lingtai` CI 作业）。
>
> 残余边界（明确不声明）：只限条数不限单条大小（意图正文不入表）；全局 4096 仍可被 64 个
> uid 各占 64 条填满；回收只在插入时发生，没有后台清理；令终 `TaskLedger` + WAL 仍无条数
> 上限（非特权侧被灵台配额间接限住，特权侧不受限）。证据 `evidence/2026-12-14-task-quota/`；
> 说明见 `42-...md` §5.10、`14-...md` §29、`SECURITY_MODEL.md` INV-15。

> **2026-12-14 关闭（CR-019）：代理注册表无属主、无条数、无长度，且可跨属主注销**
>
> 5.10 修的是任务表，同一个服务里还有一张表是裸的：
>
> ```cpp
> agentRegistry_[agentId] = name + ":" + capabilities;   // 属主/条数/长度全无
> ```
>
> 三个问题：① `capabilities` 由调用方控制且无长度上界，单次注册就能塞进几十 KB；② 条数无上界，
> 循环注册让内存线性增长；③ `UnregisterAgent(agentId)` 不校验属主——**任何应用都能把别人的代理
> 从路由表里摘掉**。利用成本与前两轮同级：任意 uid，不需要审批、不需要碰文件。
>
> 修法（`INV-16`）：`AgentRecord{name, capabilities, ownerUid}` 替换纯字符串；注册前校验长度
> （名称 ≤64 B、能力串 ≤1024 B，超长 `-3`），再按属主 16 / 全局 256 配额拒绝（`-6`，属主优先，
> 不能被全局余量掩盖）；注销要求属主或 root/system，跨属主 `-4`。
>
> 设备验证（`system_task_agent24.img`，10 产物，干净 userdata）：guard 35/35 `ok`、`guard_rc=0`，
> 关键四条 `agent_oversized_capabilities_rejected`（2048 B → `-3`）、`agent_oversized_name_rejected`
> （128 B → `-3`）、`agent_owner_quota_denied`（`allowed=16 denied_at=16`）、
> `agent_cross_owner_delete_denied`（注销 demo 的 `A-1001` → `-4`，同时反证 demo 是首个注册者）。
> 百工 20/20 `ok`，9 个 shuyuan 服务全 `exit 0`。host `24/24`。
>
> 残余边界：注册表无淘汰（256 满后只能靠注销腾位）；不限注册频率；注销不回滚在途任务；
> 注册与注销都不进审计链，只有 HiLog，因此“谁摘掉了哪个代理”不是可验证证据。证据
> `evidence/2026-12-14-agent-quota/`；说明见 `42-...md` §5.11、`14-...md` §30、`SECURITY_MODEL.md` INV-16。

> **2026-12-14 关闭（CR-020）：受信面内部未分离——system 洪水可轮转掉 root 的审计证据**
>
> CR-017 把审计拆成两条道，但 `uid 0`（root）与 `uid 1000`（system）**共用** `<path>.trusted`，
> 而限流只作用于不受信道。一个 system 进程不需要 root、不需要审批，只需循环调 `Audit`：
> 写满 4 MiB → `Rotate()` → `unlink .1`，root 的审批记录随历史段一起消失。root 批准与 system
> 申请本来是判责的两端，却住在同一个可被其中一方覆盖的窗口里。这是“加了一层壳就觉得安全”的
> 典型：分道只分到了“受信/不受信”，没分到“受信面内部”。
>
> 修法（`INV-17`）：分道判据从两档扩到三档——`AuditLane{UNTRUSTED,SYSTEM,ROOT}`，
> `AuditLaneForUid` 按 0 / 1000 / 其余划分；三道各持 `AuditChain` + `AuditLog`
> （`<path>` / `<path>.trusted` / `<path>.root`），各自回放、轮转、校验；
> `AuditRecordCount()` 三道求和并新增 `RootAuditRecordCount()`；`VerifyAudit` 逐道校验并在 reason
> 写道名；`AuditTail` 合并三道、`lane` 取 `untrusted/system/root`；`Audit` 仅对 `UNTRUSTED` 限流。
> 接口零改动（纯桥内实现），不触碰 CR-011 的“只许尾部追加虚方法”边界。
>
> 设备验证（`system_audit_root25.img`，10 产物 `10/10 match`，干净 userdata `39e53f12...`）：
> boot1 guard 35/35 `ok`、`guard_rc=0`，百工 20/20 `ok`（`baigong_audit_lane_routed=ok lane=root`），
> 三道 60 / 33 / 21 条；boot2（同 userdata 副本）guard 35/35 `ok`、百工 20/20 `ok`，
> 三道 120 / 48 / 42 条——三道都完成回放+验链后再追加（任一道失败会置 `auditFaulty_` → 全拒，
> guard 不可能全绿）。三道纯净性 11/11 `PASS`：root 道 0 条 `uid:1000`/`uid:2000`，
> system 道 0 条 `baigong`/`approver`/`uid:0`，不受信道 0 条受信记录。host `175/175`
> （新增 `TestRootAuditLane` 30 项）。轮转隔离由 host 用例证明：system 刷到轮转时只产生
> `.trusted.1`，`.root` 字节数不变且无 `.root.1`。
>
> 残余边界（明确不声明，且本轮实测确认）：**分道是服务层逻辑分道，不是文件权限隔离**。`debugfs`
> 列目录显示三道文件均为 `0600 uid 1000 gid 1000`、目录 `0700`——以 1000 运行的进程不经过知止
> 也能直接改写或删除 `audit.log.root`。要真正防住，需要 SELinux 标签或让 root 道由 root 侧单独写入。
> 另：受信两道不限流（可把自己的历史轮转掉，属自伤）；磁盘上界 24 MiB；仍按身份类别而非每主体分道；
> 百工以 root 运行，其 14 条记录落在 root 道（要进 system 道需把百工改成以 1000 运行）。
> 证据 `evidence/2026-12-14-audit-root-lane/`；说明见 `42-...md` §5.12、`14-...md` §31、
> `SECURITY_MODEL.md` INV-17。

> **2026-12-14 关闭（CR-021）：灵台状态写入无闭集、无状态机、system 可改写别人的任务**
>
> `LingtaiService::UpdateTaskStatus` 只校验“属主或特权 uid”，状态字符串直写落库——
> 源码注释自己写着“第一版只做状态字符串回写”。三个可被利用的点：
>
> ① 任意字符串（`hacked`）落库，所有按字符串比对的判定同时失配；
> ② 任何以 system(1000) 运行的进程可把**别人的**任务改成 `done`/`cancelled`，
>    派发被终态拒绝，任务死在半路，不需要 root、不需要审批；
> ③ 把 `pending_approval` 改成 `approved` 后，`BeginDispatch` 只看“不是 pending_approval、
>    不是终态”，立刻放行派发——PENDING 锁形同虚设。
>
> 修法（`INV-18`）：新增纯函数头 `lingtai_status_policy.h`，把“能不能写”拆成
> **权限 → 闭集 → 迁移表** 三问，服务层只做取状态与落库：未知状态 `-3`，
> 非属主/属主越权 `-4`（属主不得写审批三态），非法迁移 `-7`（终态不可迁出）。
> 判定顺序刻意把权限放最前，非属主先拿 `-4`，不泄露状态字符串是否合法。
>
> 设备首跑抓到一个真实依赖：`LingzhongService::FinishTaskInternal` 用**令终自己的 uid(1000)**
> 回写 `done`，属主可能是 root/2000；第一版白名单只放审批三态，直接导致
> `baigong_finish_done=-4`、`terminal_acquire_race=FAIL`、配额 `allowed=60`。终态加入
> system 白名单后恢复。第二次失败暴露测试自身：百工三条审批负向用例复用已 `done` 的任务，
> 终态收紧后拿不到 `pending_approval`——改为新建任务（`baigong_negative_task_prepared`），
> 不是把终态重新放开。
>
> 设备验证（`system_status_policy26.img`，10 产物 `10/10 match`，干净 userdata
> `23f9fe4a...`）：guard `40/40 ok`、`guard_rc=0`，新增五条 `status_unknown_rejected=-3`、
> `status_self_approve_denied=-4`、`status_dispatched_to_running=0`、`status_running_to_done=0`、
> `status_terminal_reopen_denied=-7`，既有 `update_denied=-4` 保持，配额
> `intent_quota_prior=5 allowed=64 denied_at=64 unexpected=0`；百工 `21/21 ok`、`result=PASS`。
> host `lingtai` 24 + 32（新增 `status_policy_test`）。
>
> 残余边界（明确不声明）：**system 非属主仍可把别人的任务标成终态**——令终收口依赖这条路径，
> 而 uid 1000 是共享身份，灵台分不清“令终”和“另一个 system 进程”；能造成 DoS/状态不一致，
> 但不能推进到 `dispatched/running`，也不能从非审批态伪造 `approved`。两步伪造
> （先 `pending_approval` 再 `approved`）仍可绕过 PENDING 锁，但百工执行前仍要向知止出示
> 真实凭证，读不到数据。只覆盖灵台；令终 `TaskLedger` 状态机未合并；状态写入不进审计链。
> 证据 `evidence/2026-12-14-task-status-policy/`；说明见 `42-...md` §5.13、`14-...md` §32、
> `SECURITY_MODEL.md` INV-18。

## CR-022（2026-12-15）：审批凭证 TTL 只有主机证据，过期被清理后退化成“未知 ID”

> **2026-12-15 关闭（CR-022）：凭证 TTL 不可在设备上证伪，且过期语义会被清理动作抹掉**
>
> 两个问题同源，都出在“凭证过期”这条路径上：
>
> ① **TTL 只在主机证明过**。默认 300 秒，单次 QEMU 前台运行上限约 285 秒，`sleep 305` 装不进去；
> 此前所有“过期即拒”的结论都来自 host 测试，设备上从未观察到 `approval expired`。
> 也就是说，`Approval::ttlSeconds` 在真实镜像里只是一行常量，没有任何一次运行能证伪它。
>
> ② **过期记录被清理后，再消费只能报“未知 ID”**。`IssueApprovalLocked` 每次签发前调用
> `PruneExpiredApprovalsLocked`，把过期条目直接 `erase`；之后再拿这张凭证来消费，
> 走到的是 `pendingApprovals_.find() == end()` 分支，返回 `policy.approval.unknown`
> / `unknown approval id`。后果不是“放行”，而是**取证失真**：审计里分不清
> “凭证过期后被重放”和“凭空伪造了一个 ID”——前者是时间边界在起作用，后者是攻击行为，
> 两者在日志里长得一模一样。
>
> 修法：
> - 新增 `ConfigureApprovalTtl(seconds)`（`LegacyPreAuthorizeBridge`），夹到 `[1, 86400]`，
>   **只影响此后签发的凭证**；`IssueApprovalLocked` 在入表前把 `decision.approval->ttlSeconds`
>   改写为当前配置。IPC 侧在 `IJingzhiService` **尾部**追加 `CONFIGURE_APPROVAL_TTL = 9`，
>   服务层只接受 `uid 0`（`IPCSkeleton::GetCallingUid()`），非 root `-4`，越界 `-3`。
> - 新增**过期墓碑**（`expiredApprovals_`，`deque<pair<id, expiredAt>>`，上限 256 条）：
>   清理与过期判定都先记墓碑；`ConsumeApprovalForRequest` / `Approve` 在 `find()` 失败后
>   先查墓碑，命中返回 `policy.approval.expired` / `ApprovalOutcome::EXPIRED`。
>   真伪造的 ID 仍返回 `unknown`——墓碑只负责区分，不负责放宽。
> - 消费路径补显式 TTL 判定（此前依赖 `ApprovalStore::Consume` 的返回值，policyId 记成
>   `consume_failed`，与“摘要错配”混在一起）：现在过期优先命中 `policy.approval.expired`。
>
> host 测试：`security` 由 `175` 增至 `188`（新增 `TestApprovalTtl` 13 项：1 秒 TTL 签发 →
> 等 2 秒 → 消费 `DENY + "approval expired"`；过期后 `Approve` 返回 `EXPIRED`；
> 清理后再消费仍报 `expired`；伪造 ID 仍是 `unknown`；恢复 300 秒后正常批准并消费；
> `0` 夹到 1 秒、`1000000` 夹到 86400 秒；过期路线入链且链可校验）。
>
> 设备验证：`system_approval_ttl27b.img` 104,857,600 B `63e7eae4...`（`system_status_policy26.img`
> + 10 产物，`10/10 match`）；干净 `userdata_ttl27b.img` 运行前 `f20155a4...`；单次 285 s、
> `QEMU_RC=124`、`Kernel panic` 0、`segfault` 0。guard `41/41 ok`、`guard_rc=0`——
> 新增 `configure_ttl_non_root_denied`（`configure_ttl_ret=-4`，失败码 72）；
> 百工 `25/25 ok`、`result=PASS`——新增 `baigong_ttl_configured`（`ret=0`）、
> `baigong_ttl_issued`（`verdict=2`）、`baigong_ttl_expired`（`v=1 reason=approval expired`）、
> `baigong_ttl_restored`（`ret=0`）。
>
> 首跑还抓到一个**测试自身的时序竞态**：`baigong_audit_boot_read` 原先断言 `bootSeq >= 0`，
> 依赖“读尾之前已有别的进程写过审计”。`system_approval_ttl27.img` 上百工先到，读到空链，
> 25 项里只挂这一条、`result=FAIL`。空链在首启是合法状态（没有记录就没有 tail），
> 断言改为“尾读接口可用”，链是否健康仍由后续授权能否 `ALLOW` 证明；这不是放宽安全断言，
> 是把“就绪”和“有证据”分开。
>
> 残余边界（明确不声明）：TTL 只约束**新签发**的凭证，root 把窗口改小不会让已批准凭证
> 提前失效，改大也不会延长已发出的；墓碑只有 256 条，超出后过期凭证会重新退化成 `unknown`
> （内存有界优先于语义完备）；`ConfigureApprovalTtl` 只认 `uid 0`，system(1000) 拿 `-4`，
> 但 root 本身可把 TTL 调到 1 秒来制造审批饥饿——root 已是审批人，这是既有信任假设，不是新增面。
> 降级伪造（请求头 `file.read` + 实参 `shell.exec`）本轮没有扩成矩阵，仍只有
> `baigong_disguise_denied` 一项。
>
> 证据 `evidence/2026-12-15-approval-ttl/`；说明见 `14-QEMU五层SA验收记录.md` §33、
> `42-百工首个受治理能力闭环.md` §5.14、`SECURITY_MODEL.md` INV-19。

## CR-023（2026-12-15）：灵台读侧无属主门禁，任务表可被任意进程枚举

> **2026-12-15 关闭（CR-023）：`GetTaskStatus` / `GetTaskOwner` 谁都能读**
>
> `LingtaiService::GetTaskStatus` 与 `GetTaskOwner` 原来只判断“任务是否存在”，不看调用者身份。
> 任务 ID 形如 `T-<时间戳>-<pid>-<序号>`，可枚举；读侧开放等于把“谁在跑什么、跑到哪一步”
> 整体交出去——不需要 root、不需要审批、不碰文件，是跨属主攻击最省成本的侦察面。
> 同一套口径在令终侧早就有了（`GetTaskResult` / `GetTaskVersion` / `GetTaskFinalState` 均按属主
> 拒绝，guard 的 43/44/45），只有灵台这两个接口是例外。
>
> 修法：新增纯函数头 `lingtai_read_policy.h`（`ReadDecision{ALLOW, DENY_PERMISSION, DENY_NOT_FOUND}`、
> `EvaluateTaskRead(callerUid, found, ownerUid)`、`IsReadPrivilegedUid`），服务层按判决返回
> `0` / `-2` / `-4`，并打 `LingRead` Warn（含 caller / task / reason）。
>
> - **不存在时特权拿 `-2`、其余拿 `-4`**：如果非特权也能拿到 `-2`，`-2` 与 `-4` 的差异
>   本身就是存在性探针，门禁等于白加。
> - **属主本人永远可读**。
> - **root(0) / system(1000) 可读全部**：知止的属主查询、令终的属主校验、和鸣的派发判定
>   都以 uid 1000 发起，读侧一刀切会直接切断 A 主线。
>
> 测试拓扑必须一起改，否则“测试依赖漏洞”：guard(2000) 此前靠跨属主 `GetTaskOwner` +
> `GetTaskStatus` 轮询 demo(1000) 的任务是否 `done`，读侧一关就整段失效。现在由属主自己在
> 确认 `status == "done"` 后写 `/data/shuyuan_demo_done.txt`（`"%s uid:%d state:%s"`，`0644`），
> guard 用 `VictimMarker` / `ReadVictimMarker` / `WaitVictimReady` 读标记；
> `victim_owner_not_self`(33) 改用标记里“受害者自报”的 uid（权威判定是跨属主读 `-4`），
> `victim_state_intact`(37) 改为标记旁证（已收窄：服务端状态真伪由 73/74 与所有写接口的
> `-4` 共同承担）。
>
> 顺带修掉一个结构性缺口：`shuyuan_demo_client` **一直不在** `scripts/qemu-inject-shuyuan.sh`
> 的 10 项注入清单里，镜像里跑的是基版冻结的旧二进制——源码改了设备看不到效果，
> 与 CR-014 时 `shuyuan_closure_client` 漏注入同类。本轮把 demo 纳入注入与校验，
> 产物数 10 → 11，`qemu-verify-image.sh` 的计数改为按 `check` 行动态统计。
>
> host：`security 188/188`、`lingtai`（`task_capacity 24` + `status_policy 32` +
> 新增 `read_policy 17`）、`closure checks=9` 全绿。
>
> 设备：`system_read_acl28.img` 104,857,600 B `639d4adb...`（`system_approval_ttl27b.img`
> + 11 产物，`11/11 match`）；干净 `userdata_read_acl28.img` 运行前 `45ea7eb2...`
> （运行后 `bf536aee...`，QEMU 改写属预期）；单次 285 s、`QEMU_RC=124`、panic 0、segfault 0。
> guard `47/47 ok`、`guard_rc=0`——新增 `read_owner_cross_denied`（`-4`）、
> `read_status_cross_denied`（`-4`）、`read_status_missing_denied`（`-4`）、
> `read_owner_missing_denied`（`-4`）、`read_owner_own_ok`（`0`）、`read_status_own_ok`（`0`），
> 失败码 73–78；百工 `25/25 ok`、`result=PASS`；demo 属主标记实测
> `T-1797311532061899-172-9 uid:1000 state:done`。
>
> 残余边界（明确不声明）：只覆盖灵台两个读接口，令终侧原本已有门禁；root/system 仍可读全部
> 任务（A 主线依赖，且 uid 1000 是共享身份，灵台分不清是哪个 system 进程）；
> 读拒绝只打 HiLog，不落审计链；状态写入、注册表读写仍不进审计；降级伪造矩阵未扩。
>
> 证据 `evidence/2026-12-15-lingtai-read-acl/`；说明见 `42-百工首个受治理能力闭环.md` §5.15、
> `14-QEMU五层SA验收记录.md` §34、`SECURITY_MODEL.md` INV-20。

## CR-024（2026-12-15）：system(1000) 可绕过令终，把别人的任务直接标成终态

> **2026-12-15 关闭（CR-024）：终态豁免把“收口服务”的权限借给了所有 system 进程**
>
> CR-021 的状态门禁给 system(1000) 留了一个终态白名单，原因是
> `LingzhongService::FinishTaskInternal` 落完本地账本后，用**令终自己的 uid(1000)**
> 通知灵台写 `done`，而任务属主可能是 root 或 2000；不放开这条，A 主线收口就会 `-4`。
>
> 但 `UpdateTaskStatus` 是公开 IPC，任务 ID 可枚举：任何 system(1000) 进程都能绕过令终、
> 直接把别人的任务标成 `done` / `cancelled`。后果是 DoS 与状态不一致——派发被终态拒绝、
> 任务死在半路；它不能把任务推进到 `dispatched/running`，也不能从非审批态伪造 `approved`。
>
> 修法是**身份分离**，不是再加一层判断：
> - `lingzhong_service.cfg` 的 `uid/gid` 从 `system` 改为 `root`，令终的收口通知身份变成 root；
> - `lingtai_status_policy.h` 撤掉 system 的终态豁免：system 非属主只能写审批三态；
> - 能写终态的只剩“属主本人”和 root，而 root 本来就是审批人。
>
> **cfg 必须一起进镜像**：`uid` 写在 init cfg 里，只换二进制不会改进程身份。第一版漏注入
> `/system/etc/init/lingzhong_service.cfg`，镜像里令终仍是 system；现在注入与校验都带上这个
> 文件（产物 12 项）。若今后有人把 cfg 改回 `uid: system`，A 主线收口会立刻 `-4`——
> 这是有意留下的绊线。
>
> 设备证据怎么证明身份真的切了：百工任务的属主是 root(0)。若令终仍是 system(1000)，
> 新策略会把它的收口通知判成“system 非属主写终态” → `-4` → `FinishTask` 失败，
> 百工不可能 25/25 PASS。demo 的任务属主是 1000，自己收口即使令终是 1000 也会被判成
> “属主本人”，不能用来证明身份——证据链只取百工这一侧。
>
> 负向探针：demo(1000) 完成自己的闭环后，等 guard 写出自有任务 ID，调用
> `UpdateTaskStatus(guardTask, "done")`，结果写 `/data/shuyuan_demo_close_probe.txt`。
> 实测 `ret=-4 task=T-1797337864981975-165-20`；guard 断言
> `guard_task_marker_ok`（79）、`system_terminal_cross_denied`（80）。
>
> host：`security 188/188`、`lingtai`（`24` + `32`，system 终态断言改为 `DENY_PERMISSION` +
> `17`）、`closure checks=9` 全绿。
>
> 设备：`system_close_acl29.img` 104,857,600 B `cbce901c...`（`system_read_acl28.img`
> + 12 产物，`12/12 match`）；干净 `userdata_close_acl29.img` 运行前 `c7ecb3b4...`
> （运行后 `6a7fd1e1...`）；单次 285 s、`QEMU_RC=124`、panic 0、segfault 0。
> guard 49 项断言全 `ok`、`guard_rc=0`；百工 `25/25 ok`、`result=PASS`。
>
> 首跑失败（已修）：guard(2000) 不能写 `/data` 根目录，第一版标记
> `/data/shuyuan_guard_task.txt` 创建失败、`guard_rc=79`，demo 等不到标记、探针写 `ret=-5`；
> 标记改到 `/data/local/tmp/shuyuan_guard_task.txt`（属主 2000、可写）后通过。
>
> 残余边界（明确不声明）：**令终以 root 运行放大了该进程自身缺陷的影响面**——它现在能读写的
> 资源比 system 更多，本轮只保留既有的入参/属主/审批校验，没有做内存安全加固；root 仍是唯一
> 审批人；终态写入仍不进审计链，只有 HiLog；system 仍可写审批三态，两步伪造
> （`pending_approval→approved`）仍能骗过 PENDING 锁让和鸣派发，但执行前仍要真实凭证；
> 令终“先落本地账本、再通知灵台”，通知失败时本地 `done`、灵台未 `done`，靠重试幂等。
>
> 证据 `evidence/2026-12-15-system-close-acl/`；说明见 `42-百工首个受治理能力闭环.md` §5.16、
> `14-QEMU五层SA验收记录.md` §35、`SECURITY_MODEL.md` INV-21。

## CR-025（2026-12-15）：令终持久化字符串无上界，一条超长 result 撑大内存与 WAL

> **2026-12-15 关闭（CR-025）：root 服务接受任意长度字符串，落账本与 WAL**
>
> CR-024 把令终从 `system(1000)` 提升到 `root` 后，服务接受并持久化的字符串仍无上界：
> `FinishTask.resultSummary` 原样写入 `TaskRecord.evidence` 与 append-only WAL；
> `resourceId` 直接作为租约表的键；`taskId` 进入 HiLog 与 WAL 字段。任意应用可用
> 一条超长 result 撑大常驻内存与 WAL，重启回放再吃一遍。root 身份放大了影响面：
> 原来 system 能做的事，现在 root 服务都替它做。
>
> 修法是纯函数上界，不散落在各 IPC 里：
> - `lingzhong_input_policy.h`：`taskId` 128 B（空值拒绝）、`resultSummary` 64 KiB
>   （空值允许）、`resourceId` 64 B（空值拒绝），三态 `ALLOW/DENY_EMPTY/DENY_TOO_LONG`；
> - 服务层 `CheckTaskIdInput` / `CheckResultSummaryInput` / `CheckResourceIdInput`
>   统一映射 `-3`，接入 `AttachTask` / `AttachTaskWithApproval` / `FinishTask` /
>   `FinishTaskWithApproval` / `AcquireResource` / `ReleaseResource`；
> - 判决在属主/存在性检查**之前**：空值与超长都不泄露任务是否存在。
>
> host：`input_policy_test` 16 项边界（空串、恰好等于上界、上界 +1、超长内容），
> `result=PASS total=16 failed=0`，已接入 closure `run_host_tests.sh`。
>
> 设备：`system_input_bounds30.img` 104,857,600 B `471a3951...`（14 产物，`14/14 match`）；
> 干净 userdata 跑前 `a3603a9e...`（跑后 `d9081b20...`）；285 s、`QEMU_RC=124`、
> panic 0 / segfault 0。guard 50/50 `ok`、`guard_rc=0`，其中
> `resource_id_oversize_ret=-3 units=-1`（断言 81）；百工 26/26 `ok`、`result=PASS`，
> 其中 `baigong_result_oversize_denied=ok ret=-3`，且失败发生在写账本之前
> （`finalState` 为空，后续审批负向仍按原顺序通过）。
>
> 本轮同时修掉两个**测试基础设施说谎**的问题，否则后续设备结论不可信：
> ① `scripts/qemu-inject-shuyuan.sh` 从未注入 `liblingzhong_service.z.so`——设备一直跑
> 基版旧服务，源码改了也看不到效果；本轮把令终服务库与接口库补进注入与校验，产物 12 → 14。
> ② `scripts/qemu-clean-userdata.sh` 漏清 `/local/tmp/shuyuan_guard_task.txt` 与
> `/shuyuan_demo_close_probe.txt`，复用 userdata 时 demo 读到上一轮任务 ID，直接拿旧 ID
> 去关任务，得到 `-2` 而不是 `-4`；已补入清理清单。
>
> 残余边界（明确不声明）：本轮只加了**单条字符串**上界，令终 `TaskLedger` 的记录总数与
> WAL 总量仍无上界（CR-018 遗留）；root 仍是唯一审批人；终态写入仍不进审计链。
>
> 证据 `evidence/2026-12-15-lingzhong-input-bounds/`；说明见
> `42-百工首个受治理能力闭环.md` §5.17、`14-QEMU五层SA验收记录.md` §36、
> `SECURITY_MODEL.md` INV-22。

## CR-026（2026-12-15）：资源租约的单位数与条数无上界，一次 INT64_MAX 可借空资源池

> **2026-12-15 关闭（CR-026）：只卡了 resourceId 长度，没卡数量与单位数**
>
> CR-025 让 `resourceId` 不超过 64 B，但 `AcquireResource` 的 `units` 只校验 `> 0`：
> 一次 `INT64_MAX` 就能把资源池“借空”；同一任务不断换 `resourceId`，租约表可无界增长；
> 跨任务累加没有全局条数上界。旧 `AcquireLocked` 还先 `leases_[taskId][resourceId]`
> 再判溢出，失败的申请会留下空节点，既涨内存又占配额。
>
> 修法是纯函数准入 + **先判决再插入**：
> - `shuyuan_resource_policy.h`：单次 units ≤1,000,000、单条租约累计 ≤1,000,000、
>   单任务 32 条、全局 4096 条、int64 溢出保护；
> - 非正数与单次超限 `-3`，累计/配额/溢出 `-6`（与灵台任务表配额口径一致）；
> - `EvaluateAcquire` 在 `leases_` 插入任何节点之前执行，失败申请不留空租约。
>
> host：`resource_policy_test` 30 项（纯函数 17 + 账本 13），
> `result=PASS total=30 failed=0`；覆盖幽灵节点、32/33 边界、累计 1,000,000 边界、
> 全局 4096/4097 与释放后重开。
>
> 设备：`system_resource_quota31.img` 104,857,600 B `7598978b...`（14 产物，`14/14 match`）；
> 干净 userdata 跑前 `99462cd4...`（跑后 `3bdf93c0...`）；285 s、`QEMU_RC=124`、
> panic 0 / segfault 0。百工 28/28 `ok`、`result=PASS`：
> `baigong_units_oversize_denied=ok ret=-3`、
> `baigong_task_lease_quota_denied=ok ret=-6 at=32`。`at=32` 同时证明超限申请没有
> 留下空节点，否则配额会在 31 就触发。guard 50/50 `ok`、`guard_rc=0`，无回归。
>
> 构建侧两个坑（已记录）：`AcquireResource` 在 `ILingzhongClosure` 上，
> `ILingzhongService` 没有该成员，百工改用 `LingzhongClosureProxy`；改 `BUILD.gn`
> 触发 GN 重生成后，`toolchain.ninja` 又出现自指
> `permission_definition_check.stamp` 边，删除该行后通过。
>
> 残余边界（明确不声明）：全局 4096 条与累计 units 上限只有 host 证据，设备侧只证了
> 单次超限与单任务 32 条；租约表仍无按任务的 units 总量上限之外的成本核算；
> root 仍是唯一审批人；资源借还不进审计链。
>
> 证据 `evidence/2026-12-15-resource-lease-quota/`；说明见
> `42-百工首个受治理能力闭环.md` §5.18、`14-QEMU五层SA验收记录.md` §37、
> `SECURITY_MODEL.md` INV-23。

## 7. 2026-12-10 新增：3A6000 首启链路的两个刷机缺陷

这一节只记已从源码/实测确认的缺陷，不把“真机没点亮”笼统写成 `vmlinux.efi` 问题。

### 7.1 `flash.sh` 创建 GPT 但不写分区类型码

`partition_device()` 从 `partition_config.json` 读出 `type`，但后续没有执行 `fdisk` 的 `t` 或 `sgdisk -t`。p1 因此是 `fdisk` 默认的 `8300`，不是 `EF00` ESP。对只认 ESP 的 UEFI 固件，这会让启动项直接找不到。

- 证据：`/root/oh/vendor/loongson/ls3a5000/tools/flash_tool/flash.sh` 的 `partition_device()`；`type` 变量只出现在日志行。
- 置信度：源码事实 10/10；对 XC-LS3A6M 的实际影响 6/10（固件是否强制 EF00 未验证）。
- 处置：首刷后、重启前用 `sgdisk -t 1:EF00 /dev/nvme0n1` 补类型；彻底修法是刷机脚本在 `mkfs` 前按 `type` 设置 GPT 类型。

### 7.2 `flash.sh -p` 跳过分区时不推进 `part_num`

`write_images_to_device()` 的跳过分支直接 `continue`，`part_num` 只在写入镜像后递增。只刷 `system` 时，`system` 可能落到 p1 而不是 p2。全量刷写不受影响。

- 证据：同一脚本的 `write_images_to_device()`。
- 置信度：10/10（源码事实）。
- 处置：首刷只用全量刷写，不用 `-p`；修法是在跳过分支也执行 `part_num=$((part_num + 1))`。

### 7.3 已排除项：`vmlinux.efi` 本身不能引导

2026-12-10 用 QEMU 8.1.5 + LoongArch EDK2 实际加载 `release/7a2000-stage1-boot-20261209/vmlinux.efi`，串口出现 `EFI stub`、`Linux version 6.6.76`、`Run /init` 和 init 第一阶段；失败点是测试盘没有 `nvme0n1p2/p3/p7`，不是 EFI 镜像格式。证据归档：`release/7a2000-stage1-boot-20261209/qemu-efi-boot-20261210.log`。

`[本机 QEMU 实测]` 置信度 10/10；真机是否因固件/内存映射/28.7 MB 镜像加载失败仍未验证，不能由 QEMU 结果外推。

## CR-027（2026-12-25）：log-receiver 远程可用性漏洞——一条空闲 TCP 连接卡死 TLS 监听 / 慢连接永久占线程与 32 MiB 缓冲

> **2026-12-25 关闭（CR-027）：安装失败日志归集端（`scripts/installer/log-receiver.py`）的两条远程 DoS 面**
>
> ① **TLS 直连形态（部署指南形态 B）**：旧版 `httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)`
> 之后，`SSLSocket.accept()` 在 `serve_forever` 主线程里同步执行 TLS 握手
> （`do_handshake_on_connect=True`，监听 socket 又没有超时）。一条只建连、不发 ClientHello 的
> 普通 TCP 连接就让 accept 循环永远阻塞：`GET /healthz` 与全部上传一起挂死，直到该连接断开。
> ② **明文形态**：`Handler.timeout` 未设（`StreamRequestHandler.setup()` 不设 socket 超时），
> `ThreadingHTTPServer` 对连接数没有上限，也没有从接受到响应的总时长上限——只发半截请求头
> （`GET /healthz HTTP/1.1\r\nHost: x\r\n` 后停住）就永久占住一个线程；
> `POST` 声明 `Content-Length: 33554432` 只发 1 字节就永久占住线程与 32 MiB 请求体缓冲。
>
> 修法（`log-receiver.py` 新增 `BoundedThreadingHTTPServer` + `Handler` 生命周期钩子）：
> - 监听 socket **始终明文**，TLS 握手挪到 `process_request_thread`，先 `settimeout(--handshake-timeout)`
>   再 `wrap_socket(..., server_side=True)`，握手失败/超时只关这条连接，accept 循环不受影响；
> - `--max-connections`（默认 64）全局信号量 + `--max-per-ip`（默认 16）计数：超限不回业务，
>   明文连接回最短 `503 Service Unavailable` 并关，TLS 未握手直接关；线程起不来也归还槽位；
> - `Handler.timeout = --idle-timeout`（默认 30 s，单次读/写空闲超时）；
> - `Handler.setup()` 起 `threading.Timer(--request-deadline)`（默认 300 s），到点 `connection.shutdown(SHUT_RDWR)`
>   让阻塞中的 recv 立刻返回（覆盖慢请求头/慢请求体/慢响应写），`finish()` 取消定时器；
> - `_send_json` 吞 `OSError` 并标记 `close_connection`；读请求体 `OSError` 静默关连接、短读回 400 后强制关连接；
>   `urlsplit` 非法路径（`ValueError`）回 400；四个新参数：正整数 / 有限正数校验。
>
> 证据（WSL Ubuntu 22.04 / Python 3.10.12，`d1054_logrx_dos_test.py` + `d1054_e2e_upload.sh`，45 项 PASS / 0 FAIL）：
> 旧版副本复现 8/8——T1 一条空闲 TLS 连接后 `/healthz` 两次 timeout（3.00 s / 2.00 s），关掉空闲连接后
> 0.00 s 恢复 200；T2 4 条半截请求头线程 +4 且 2.5 s 后仍 +4；T3 32 MiB 慢请求体线程 +1 一直占住。
> 修复版 24/24——T1 `/healthz` 0.00 s 200、空闲 TLS 连接按 `--handshake-timeout 1` 被关（closed=True dt=0.30 s）；
> T2 线程 +8 → +0（`--idle-timeout 1`）；T3 线程 +2 → +0（`--request-deadline 2`）；
> T4 `--max-connections 2 --max-per-ip 1`：同 IP 第 2 条 0.00 s 503、另一 IP 200、全局满后第三 IP 0.00 s 503、关掉后 200；
> T5 401/401/201/200 already-exists/409/400/400/200 语义不变；T6 TLS 上传 201 + 重放 200。
> 真实 `upload-install-log.sh` 端到端 7/7（http 201 → 重放 200 → `/healthz` 200；https 自签 CA + `SY_LOG_CACERT` 201 落盘；
> 不配 CA rc=4）。
>
> 残余边界（明确不声明）：只挡单源慢连接与资源无界增长——**多 IP 分布式洪泛仍可打满 64 槽**，
> 公网暴露仍应走形态 A 反代（限流/缓冲慢客户端）；默认值（10 s / 30 s / 300 s / 64 / 16）未在真实慢链路做
> 误杀评估，`--request-deadline` 到点会掐掉超慢但合法的大包上传；未在 systemd/公网环境实跑；
> `log-receiver.service` 未改（默认值内置）；未重打包安装镜像。
>
> 复核线索：`scripts/installer/LOG-RECEIVER-DEPLOY.md` §5.1；`CHANGELOG.md` D1055 首条；`45-真机试跑前系统预检报告.md` §7.53。

## CR-028（2026-12-25）：upload-install-log.sh 把 Bearer token 放进 curl 命令行（CWE-214）

> **2026-12-25 关闭（CR-028）：凭据在进程参数里对同机任意本地用户可读**
>
> 旧版 `upload-install-log.sh` 的 http 后端用 `CURL_ARGS+=(-H "Authorization: Bearer $TOKEN")`
> 传 token：curl 进程存活期间（`--max-time 180` × 最多 3 次尝试）token 在 `ps` 与
> `/proc/<pid>/cmdline` 里明文可见（Linux 默认 `hidepid=0`，同机任何本地用户可读）。
>
> 修法：token 写进 `mktemp -d` 私有 TMP 目录下的 `curl.cfg`（`umask 077`，实测 mode 600），
> 由 `curl -K "$CURL_CFG"` 读取；token 含任意控制字符（含 CR/LF）直接 `ERROR: SY_LOG_TOKEN contains
> control characters` rc=2 拒绝（防配置文件行注入）；`\` 与 `"` 按 curl 配置语法转义；`trap` 退出时
> `rm -rf "$TMP"` 原样清理。
>
> 证据（6 项 PASS）：旧版 `/proc/*/cmdline` 扫描 HIT curl；新版 NONE；运行中 `curl.cfg` mode=600；
> 换行 token rc=2 被拒；含 `"` 与 `\` 的 token 转义后上传 201 并落盘；真实 `upload-install-log.sh`
> http 201 / 重放 200 / https 自签 CA 201 / 不配 CA rc=4 均保持。
>
> 残余边界：仅本机 WSL 实测；token 仍经环境变量传入（父进程环境同 UID 可读，不属本缺陷）；
> `ENDPOINT` 若内嵌 URL 凭据（`https://user:pass@host/`）仍在 argv，文档未建议这样用；
> Windows `collect-install-log.ps1` 路径未改（其调用 WSL 上传脚本，已随之受益）。

## CR-029（2026-12-25）三端「铸简台」【保存诊断】写入跟随符号链接 / junction（Windows 管理员态写穿；Linux/macOS TOCTOU）

- **归属**：v2.1.1 / v2.3.0 新增的【保存诊断】写文件代码（D1035/D1040/D1042 功能轮次未做对抗审计）；定级 **P3 条件性 / 本地**（Windows 需要管理员态运行 + 同机普通用户预置 junction；Linux/macOS 是同 UID/同目录 TOCTOU 的加固，不跨权限边界）。CWE-59 / CWE-367。
- **Windows 坐标**：`scripts/installer/windows/ShuyuanUsbMaker.cs::SaveDiag`（旧）：`dir = %LOCALAPPDATA%\ShuyuanUsbMaker\diag`；`Directory.CreateDirectory(dir)`；`File.WriteAllText(dir\zhuojian-<yyyyMMdd-HHmmss>.txt, …)`。程序按设计以管理员身份运行（`StartWrite` 要求 `IsAdministrator()`），`%LOCALAPPDATA%` 为普通用户可写目录 → 中完整性本地用户建 `ShuyuanUsbMaker`（或 `diag`）目录 junction（`mklink /J`，不需要 `SeCreateSymbolicLinkPrivilege`）指向受保护目录，管理员点【保存诊断】时即写入目标目录（任意新文件；可预判秒级文件名）。
- **Windows PoC（修复前，Windows 本机、非管理员 `DESKTOP-0HAPLMB\yangmengke`）**：`d1056_windows_diag_junction.ps1` 在 `%TEMP%` 沙箱建 `localappdata\ShuyuanUsbMaker\diag` junction → `protected_target`，按旧代码调用 `Directory.CreateDirectory` + `File.WriteAllText`：`JUNCTION_IS_REPARSE=True`、`FILES_IN_PROTECTED_TARGET=1`、`RESULT=JUNCTION_FOLLOWED_WRITE_LANDED_IN_TARGET`（`landed=…\protected_target\zhuojian-20261225-105139.txt`）。
- **Windows 修复**：新增 `HasReparsePointInChain(string)`（从目标逐级 `File.GetAttributes` 查 `ReparsePoint`，查不到视为未创建，其它异常 fail-closed=true）；`SaveDiag` 写前查 `baseDir/appDir/dir` 并在 `CreateDirectory` 后再查 `dir`，命中即 `diagSaved = "保存失败：诊断目录经过符号链接或联接点，已拒绝写入"` 并返回；文件改用 `new FileStream(cand, FileMode.CreateNew, FileAccess.Write, FileShare.None)` + `StreamWriter(UTF8 no BOM)`，同名冲突（`IOException` / 目录占名的 `UnauthorizedAccessException`）换 `zhuojian-<ts>-2…-200.txt`，不跟随、不覆盖。
- **Windows 修复后验证**：`build-exe.ps1 -OutDir downloads\usb-maker` 编译通过（101,376 B / sha256 `0678ce83…`，`--version --silent` → `shuyuan-usb-maker 2.1.1`）；`d1056_cs_reparse_test.cs`（同实现副本）harness **6/6 PASS**：`plain_dir_chain_clean`、`junction_detected`、`child_under_junction_detected`、`createnew_on_existing_dir_throws`、`createnew_writes`、`createnew_same_name_throws_no_clobber`；junction 链模拟 `RESULT_FIXED=REFUSED_JUNCTION_CHAIN_NO_WRITE`。
- **Linux 坐标**：`scripts/installer/linux/shuyuan-usb-maker.sh::zj_write_diag`（旧 715-744）：`while [[ -e "$f" || -L "$f" ]]; do … done`（预检）后 `( umask 077; { … } > "$f" )`。检查在父 shell、打开在 fork 后的子 shell，窗口内把 `zhuojian-<ts>.txt` 置为指向 victim 的符号链接，`>` 即跟随并截断 victim（`[[ -f $f && ! -L $f ]]` 事后检查只能删链接，victim 已被写）。
- **macOS 坐标**：`scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker::zj_write_diag`（旧 563-598）：`while [ -e "${f}" ] || [ -L "${f}" ]` 后 `( umask 077; { … } > "${f}" )`，同一 TOCTOU。
- **Linux/macOS 动态 PoC（修复前，WSL bash 5.1）**：`d1056_diag_race.sh`（PATH 里放固定时间戳 `date` shim + Python 竞态进程在 `-e/-L` 检查与 `>` 打开之间反复创建/删除 `zhuojian-20261225-120000.txt`、`-2.txt` 指向 victim）：Linux `WON — attempt=4`（victim 头变成 `枢元启动盘制作 · 铸简台（Linux）诊断信息`），macOS `WON — attempt=3`（同为 macOS 诊断头）。
- **Linux/macOS 修复**：去掉“预检 `-e/-L` 再打开”的写法，改为循环候选名 `zhuojian-<ts>.txt`、`-<n>.txt`（n=2…200），每个候选在 `( umask 077; set -C; { … } > "$f" 2>/dev/null )` 子 shell 中直接用 noclobber（`O_CREAT|O_EXCL`）打开：同名符号链接/已存在对象一律 `EEXIST` → 换下一候选名；成功后再验 `-f && ! -L && -s`、`chmod 600`。
- **Linux/macOS 修复后验证**：`d1056_verify_diag_fixed.sh` **8/8 PASS**（`bash_n_linux`、`bash_n_macos`、`linux_normal_write_600`、`linux_normal_content`、`linux_planted_symlink_skipped_victim_intact`（预置同名链接 → 写到 `-2`、victim 原样）、`macos_normal_write_600`、`linux_race_blocked`（300 次 NOT_WON）、`macos_race_blocked`（300 次 NOT_WON））；既有 `test-zhuojian-flow.sh` Linux **95 PASS / 0 FAIL**、macOS **106 PASS / 0 FAIL**。
- **重打包（六）**：`downloads/usb-maker/`：Linux tar.gz 45,996 B / sha256 `c7257a84f9f8ea3b7a9c437fa50c96e46c565c84f3b345b81e7fc83c110c1d55`（tar 内脚本 `set -C` 命中 2 处）；macOS zip 125,099 B / sha256 `aff775674039c5c2fb66dfa67400b81a86424017cf734110b85da3d9744d3a6d`（zip 内脚本 `set -C` 命中 2 处）；Windows exe 101,376 B / sha256 `0678ce8375765b33f2929ad93c8fa5b6cecb612ae0ed5c255561ddb00f1dbd0c`。
- **去重**：D870（Linux `log_file_setup` 日志路径符号链接）、D929-1（macOS 日志根路径换行注入）、D977/D978（Windows `shuyuan-usb-maker.log` 固定日志路径）均针对 `usb-maker.log`，本轮对象是 v2.1.1/v2.3.0 新增的【保存诊断】`zhuojian-*.txt` 写入器，机制也不同（Windows：junction 目录重定向 + 无 O_EXCL；Linux/macOS：预检→重定向 TOCTOU）。
- **边界**：Windows PoC 为 PowerShell 沙箱目录路径解析模拟（未以 UAC 提权态在真机点【保存诊断】）；Windows 修复为编译 + 逻辑级 harness（未做真机弹窗点击）。Linux/macOS 竞态 PoC 在 WSL bash 5.1 / Python 3.10 上复现，不是真实 Linux 桌面 zenity、不是真实 macOS osascript；`zhuojian-*.txt` 仍含日志尾部与原始原因（本地 600、不上传，不变）。
- **未做**：`usb-maker.log` 固定日志路径旧账（D870/D977/D978 的修复建议：降权 GUI + 固定管理员目录）不在本轮；OpenHarmony HAP 未重建（v2.1.1 无【保存诊断】）。

## CR-030（2026-12-25）：Linux「铸简台」可预测 `/tmp` 回退路径符号链接跟随 + `pkexec` 提权子进程 `--log` 无属主校验（CWE-377 / CWE-59）

- **归属**：`scripts/installer/linux/shuyuan-usb-maker.sh` 的日志/错误通道与提权子进程启动路径；定级 **P3 条件性 / 本地**：A 段需同机另一本地用户在 sticky `/tmp` 预置符号链接且受害者命中回退分支（状态目录建不出来，如 `HOME` 缺失/只读、`XDG_STATE_HOME` 指向不可建目录）；B 段是 `pkexec` 提权子进程的 `--log` 目标不受校验，root 可被引向向 root 属主文件或任意路径写入（要求调用者能触发 `pkexec … shuyuan-usb-maker.sh` 授权，与 D1010“pkexec 执行用户可写脚本”同族但路径不同）。CWE-377 / CWE-59。
- **A1/A2 坐标**：`zj_act_write_and_finish`（旧 958-961）：`logf="${LOG_FILE}"; mkdir -p "$(dirname "${logf}")" 2>/dev/null || logf="/tmp/shuyuan-usb-maker-zj-$$.log"; : > "${logf}" 2>/dev/null || true; chmod 600 "${logf}" 2>/dev/null || true`；随后 `pkexec "${SELF}" … --log "${logf}"`（旧 876），提权子进程 `log()` 的 `>> "${LOG_FILE}"`（旧 89）同样跟随符号链接。回退名只含 `$$`（可预测），`mkdir -p` 失败即命中。
- **A3 相关（同族小项）**：`zj_gui_main`（旧 1030-1031）：`ZJ_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/shuyuan-zj-err.XXXXXX" …)"`；失败回退 `/tmp/shuyuan-zj-err.$$`（可预测），`zj_probe_target` / `zj_probe_image_location` 的 `: > "${ZJ_ERR_FILE}"`（旧 678、695）同样跟随符号链接。
- **B 坐标**：`log_file_setup`（旧 74-80）：对 `--log` / `SHUYUAN_USB_MAKER_LOG` 无任何属主/类型校验，`mkdir -p`、`touch`、`chmod 600`、`>>` 全以 root 执行；`pkexec` 提供给被启动程序的 `PKEXEC_UID` 未被使用。
- **动态 PoC（修复前，WSL Ubuntu 22.04 bash 5.1，root 编排 + `setpriv --reuid=1000 --regid=1000 --clear-groups` 模拟普通用户；`d1057_poc_old.sh`）**：`SHUYUAN_USB_MAKER_LOG=/dev/null/x/usb.log`（`mkdir -p /dev/null/x` 失败 → 回退）；uid1000 侧按自身 `$$` 预置 `/tmp/shuyuan-usb-maker-zj-<pid>.log` 符号链接，跑真实 `zj_act_write_and_finish`（设备/写入函数桩）。**A1** 链 → uid1000 自己的 `user_victim`：`recorded_logf=/tmp/shuyuan-usb-maker-zj-29.log`、`symlink_target=…/user_victim`、`RESULT=A1_SYMLINK_FOLLOWED_USER_FILE_TRUNCATED`（`user_victim` 被 `: >` 截断为空）；**A2** 链 → root 属主 600 的 `root_victim`：用户阶段后 `size_after_user_phase=26 owner=0`（原样），再以 root 模拟提权子进程 `log()`：`RESULT=A2_ROOT_APPEND_LANDED_IN_ROOT_OWNED_FILE`（`root_victim` 多出 `[2026-12-25 11:19:03] INFO 铸简台写入子进程: 模拟 root 日志行`）；**B** `PKEXEC_UID=1000` 下 root 调 `log_file_setup; log`：`--log` 指向 root 属主 600 文件 → `RESULT=B_PKEXEC_CHILD_WROTE_ROOT_OWNED_TARGET=…/root_victim`，指向 `/etc/d1057_should_not_exist.log` → `RESULT=B_PKEXEC_CHILD_CREATED_/etc/d1057_should_not_exist.log`（root 新建）。
- **修复**：① `zj_act_write_and_finish`：`if ! mkdir -p "$(dirname "${logf}")" 2>/dev/null; then logf="$(mktemp "${TMPDIR:-/tmp}/shuyuan-usb-zj.XXXXXX.log" 2>/dev/null)" || logf="/dev/null"; fi`，并 `[[ "${logf}" == "/dev/null" ]] || chmod 600 "${logf}"`（`mktemp` 以 `O_EXCL` 独占新建、0600、名字随机；失败则不落文件日志，且不会对 `/dev/null` chmod）。② `zj_gui_main`：`ZJ_ERR_FILE` 的 `mktemp` 失败回退改 `/dev/null`。③ `log_file_setup`：新增——当 `"${EUID}" -eq 0` 且 `PKEXEC_UID` 匹配 `^[1-9][0-9]*$` 时，`LOG_FILE` 必须满足 `-f`、`! -L`、`stat -c '%u' == PKEXEC_UID`，否则置空 `LOG_FILE` 并 stderr 警告（不跟随链接、不新建、不 chmod）。
- **修复后验证（`d1057_verify_fixed.sh`，12/12 PASS）**：回退日志名 `^/tmp/shuyuan-usb-zj\.[A-Za-z0-9]{6}\.log$`（`…/shuyuan-usb-zj.9QJ0bt.log`）、属 uid1000 普通文件 0600、预置符号链接未被跟随（`user_victim` 原文保留）；root `log()` 往随机名日志追加正常（`子进程日志行` 命中）而 `root_victim` 未动；`mktemp` 失败（PATH 前置假 `mktemp`）→ `recorded_logf=/dev/null` 且链接未被跟随；`PKEXEC_UID=1000` 子进程拒写 root 属主目标、符号链接、不存在路径（`/etc/d1057_should_not_exist.log` 未创建），调用者自己的 0600 普通文件正例仍写入且权限保持 600。`bash -n shuyuan-usb-maker.sh` OK；既有 `test-zhuojian-flow.sh` **95 PASS / 0 FAIL**。
- **重打包（七）**：Linux tar.gz **46,492 B** sha256 `049737153ed83be39dd567af47d7f214eee8afee2ebf958b04884ead62bbb5d3`（`shuyuan-usb-maker-linux-v2.3.0.tar.gz.sha256` 同步，`sha256sum -c` OK）；macOS zip（125,099 B / `aff77567…`）与 Windows exe（101,376 B / `0678ce83…`）源码未改未重建；OpenHarmony HAP 未重建。
- **去重**：D870（Linux `log_file_setup` 普通用户日志路径符号链接、`--log` 可写旧账）——本轮只把 `pkexec` 子进程侧（`PKEXEC_UID` 存在）收口为“调用者所有的普通非链接文件”，普通用户自身进程与 `sudo` 直跑路径未改；D1010（pkexec 以 root 执行用户可写脚本，P2 条件性）未改；D977/D978（Windows）、D929-1（macOS）未涉及。本轮新对象是 `/tmp/…$$` 两处回退名（A、A3）与提权子进程 `--log` 属主校验（B）。
- **边界**：WSL bash 5.1 动态复现，不是真实 Linux 桌面 zenity / polkit 授权弹窗；`zj_act_write_and_finish` 由桩函数驱动（`zj_probe_target` / `zj_probe_image_location` / `zj_ask` / `zj_spawn_writer` 为桩，未触碰真实块设备、未走真实 `pkexec`）；“root 子进程 `log()`”由 root 在 A2/B 中直接调用脚本的 `log()`/`log_file_setup` 模拟（`PKEXEC_UID=1000` 手工注入）；`ZJ_ERR_FILE` 回退 `/dev/null` 未单独写动态 PoC 触发 `mktemp` 失败（代码核对 + 流程测试回归）；A 段前提是同机用户能猜/逼近 PID 并预置链接（`fork` 逼近或低 `pid_max` 时更易）；D870 普通用户路径、D1010 旧账未清。
- **未做**：D1010 的 root 所有固定 helper / polkit daemon action 方案不在本轮；真实 `pkexec` + polkit 授权流程未验；macOS/Windows 同类回退路径已读代码未见（macOS 用 `mktemp`，Windows 无 `/tmp`）。

## CR-031（2026-12-25）：Windows「铸简台」管理员态日志固定路径跟随重解析点/硬链接（旧账 D977/D978 收口，CWE-59 / CWE-62）

- **归属**：`scripts/installer/windows/ShuyuanUsbMaker.cs` 的 `MainForm.Log()`（经典表单与「铸简台」共用）日志追加；定级 **P2 条件性 / 本地**：程序清单为 `asInvoker`，`Main()` 在非管理员且未带 `--no-elevate` 时以 `Verb="runas"` 自提权重启自己（管理员令牌；勘误，原写“清单 requireAdministrator”），日志固定写 `AppDomain.CurrentDomain.BaseDirectory\shuyuan-usb-maker.log`（exe 同目录，普通用户可写/可预置）。同机普通用户在 exe 目录把该文件做成同卷目标文件的硬链接、或把目录换成 junction，管理员每次 `Log()` 都沿链接写入（写的是带时间戳的日志行；危害是“以管理员权限写进被指向文件”，可污染管理员配置/脚本）。
- **旧代码坐标**：`logFilePath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "shuyuan-usb-maker.log")`（旧行 1002）；`Log()` 旧行 1576 `File.AppendAllText(logFilePath, line + "\r\n", Encoding.UTF8)`（`catch {}` 吞异常）；全文件无 reparse/hardlink 防护。
- **动态 PoC（修复前实编，`d1058_old_vs_new.ps1` + `d1058_old_vs_new_harness.cs`）**：`csc.exe` 按 `build-exe.ps1` 同参数编译 `git show 62d9686:scripts/installer/windows/ShuyuanUsbMaker.cs`（101,376 B，临时编译产物 sha256 `8a542155…`）→ `Assembly.LoadFrom` 反射构造真实 `MainForm("")` 并调私有 `Log()`：日志路径预置为同目录 `protected.ini`（原文 `ORIG-INI`）的硬链接 → `protected.ini` 变为 `ORIG-INI[11:35:40] poc-hardlink-line\r\n`，`PASS old S1_hardlink_leak=True`。`d1058_harness.cs` 的旧 API 基线：父目录 junction `logs → victim` 时日志落进 `victim\shuyuan-usb-maker.log`（`PASS B1_OLD_parent_junction_followed`，内容 `OLD-PARENT-JUNCTION`）；硬链接时 `protected.ini` 变成 `ORIG-INIOLD-HARDLINK\r\n`（`PASS B3_OLD_hardlink_followed`）。（旧账 D977 曾记动态 PoC 13/13 PASS，本轮复现与其一致。）
- **修复**：新增 `internal static class LogFile`（`public static bool AppendLineSafe(string path, string line)`），`Log()` 改调 `LogFile.AppendLineSafe(logFilePath, line)`。① `HasReparsePointInChain(path)` 逐级拒绝路径链上的 junction/符号链接；② `NativeMethods.CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ|FILE_SHARE_WRITE, IntPtr.Zero, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL|FILE_FLAG_OPEN_REPARSE_POINT|FILE_FLAG_BACKUP_SEMANTICS, IntPtr.Zero)`；③ 句柄上 `GetFileInformationByHandleEx(h, FileAttributeTagInfo, …)` 复核 `FILE_ATTRIBUTE_REPARSE_POINT|FILE_ATTRIBUTE_DIRECTORY`，`GetFileInformationByHandle` 复核 `NumberOfLinks == 1`；④ 写入用同一 `SafeFileHandle` 的 `FileStream(h, FileAccess.Write, 4096, false)` 做 `Seek(0, End) + Write + Flush`；⑤ 任一失败静默 `return false`（不动主流程、不弹错），正常首次运行仍创建日志文件并追加。`NativeMethods` 新增常量 `OPEN_ALWAYS=4`、`FILE_ATTRIBUTE_DIRECTORY=0x10`、`FILE_ATTRIBUTE_NORMAL=0x80`、`FILE_ATTRIBUTE_REPARSE_POINT=0x400`、`FILE_FLAG_OPEN_REPARSE_POINT=0x200000`、`FILE_FLAG_BACKUP_SEMANTICS=0x2000000`、`FileAttributeTagInfo=9`，及 `FILE_ATTRIBUTE_TAG_INFO` / `BY_HANDLE_FILE_INFORMATION` 两个 `StructLayout(Sequential)` 结构。
- **修复后验证（`d1058_run_poc.ps1` 对重打包产物 `downloads/usb-maker/shuyuan-usb-maker.exe`，102,912 B / sha256 `7c93d1d8…`）**：**23 PASS / 0 FAIL / 2 SKIP**——`F1–F3` 正常路径（新建、二次追加、已有前缀保留）、`F4–F5` 空路径/缺父目录拒绝、`F7` 父目录 junction 拦截（victim 无文件）、`F9` 日志名即 junction 拦截、`F11` 硬链接拦截（`protected.ini` 仍为 `ORIG-INI`）、`F12` 同名目录拦截；真实 `MainForm.Log()` 端到端 `E1–E7`：正常写 `[11:36:27] e2e-1`/`e2e-2`，junction/目录/硬链接三态均不写穿；旧/新 exe 对比：旧 `S1_hardlink_leak=True`、新 `S1_hardlink_leak=False` 且两侧 `S4_normal_log_works` 均 PASS；`build-exe.ps1` 编译通过、`--version --silent` rc=0；`SKIP F13/F14` 为符号链接（本机非管理员会话无 `SeCreateSymbolicLinkPrivilege`，`mklink` 失败，不伪造结论；重解析点由 junction 覆盖、硬链接由 `NumberOfLinks` 覆盖）。
- **重打包（八）**：`downloads/usb-maker/shuyuan-usb-maker.exe` 101,376 B → **102,912 B**，sha256 `7c93d1d8c63b5b10f3e676e34a8d402ddd6084f1d591c53279e44626821e6018`（`shuyuan-usb-maker.exe.sha256` 同步，内容为无文件名的 64 位 hex + CRLF）；`downloads/usb-maker/README.md` 顶栏「重打包（八）」、Windows 行大小、哈希表同步；`scripts/installer/windows/README.md` 加固说明同步。Linux tar.gz（46,492 B / `04973715…`）、macOS zip（125,099 B / `aff77567…`）、OpenHarmony HAP（252,279 B / `ff27e800…`）源码未改，不重建。
- **去重**：D977/D978 即本项旧账（同坐标、同 PoC 类别），本轮收口并立 CR-031；D952（exe 目录普通用户可写 → 自提权/替换后重跑）是另一层（可执行体替换），不在本轮；D1010（Linux `pkexec` 执行用户可写 helper）、D929-2（macOS osascript root 执行 `.app` 内脚本）、D870（Linux 普通用户日志路径）、D929-1（macOS 日志根路径）仍未改。
- **边界**：PoC 与验证均在本机非管理员会话里 `csc.exe` 编译 + `Assembly.LoadFrom` 反射真实 `MainForm`（`mklink /J`、`mklink /H` 真实创建），**不是 UAC 提权态真机点击**；符号链接 2 项因权限 SKIP；`Log()` 的各调用点（启动自检/写入阶段）未逐个走 UI 触发，仅直接调真实 `Log()`；`File.AppendAllText` 基线为等价旧实现，旧行为另由旧 exe + 真实 `Log()` 覆盖。
- **未做**：D952（exe 目录用户可写 → 自提权替换）不在本轮；日志未迁 `%LOCALAPPDATA%` 或固定管理员目录（保留原路径不变更用户可见行为）；Linux/macOS 同类旧账未动。

## CR-032（2026-12-25）：macOS「铸简台」提权子进程（root）`--log` 无属主/类型校验 → 跟随符号链接追加任意 root 文件 + 日志行换行注入（旧账 D929-1 收口，CWE-59 / CWE-117）

- **归属**：`scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` 的 `log_line()` / `elevated_write()`（`--elevated-write` 提权子进程入口）；定级 **P3 条件性 / 本地**：`osascript … with administrator privileges` 以 root 运行同一脚本的 `--elevated-write`，`--log` 路径由未提权父进程传入（默认 `~/Library/Logs/ShuyuanUsbMaker/usb-maker.log`，可被 `SHUYUAN_USB_MAKER_LOG` 改指），root 子进程不校验属主/类型/路径链直接 `mkdir -p` + `>>` 追加；同机普通用户把日志路径做成符号链接（或把父目录换成符号链接）指向 root 属主文件，管理员点【准 · 开始制作】并授权后，root 即向被指向的 root 文件追加带时间戳的日志行；另一面 `--image` 等参数可带换行，日志行直接把换行写进文件，可伪造独立整行。CWE-59 / CWE-117。
- **旧代码坐标**：`log_line()`（旧 55-64）：`msg="$*"`；`printf '[%s] %s\n' "${ts}" "${msg}" >> "${LOG_FILE}" 2>/dev/null || true`（同段 `mkdir -p "$(dirname "${LOG_FILE}")"`）；`elevated_write()`（旧 388-477）：root 检查后先 `log_info "提权写入启动：device=${DEVICE} image=${IMAGE}"`，`dd … 2>>"${LOG_FILE}"`、`"${DISKUTIL}" list "${DEVICE}" >> "${LOG_FILE}"`；`main()` 的 `--log` 直接 `LOG_FILE="$2"`；全文件无属主/类型/符号链接校验、无换行清洗（旧账 D929-1 曾记“已删”，直查 HEAD 仍在）。
- **动态 PoC（修复前，`d1059_verify.sh`：WSL bash 5.1，root 跑脚本 + `setpriv --reuid=1000 --regid=1000 --clear-groups` 造 uid1000 文件；旧版取 `git show 29418fe:scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker`）**：**A** uid1000 符号链接 → root 属主 0600 文件（原文 `ROOT-ORIG-A`）：`old_A_symlink_to_root_victim_appended=1`（文件被追加 `提权写入启动` 行）；**B** 直接 `--log` root 属主 0600 文件：`old_B=1`；**C** uid1000 自己的普通文件（正向对照）：`old_C=1`；**D** 父目录为 uid1000 符号链接：`old_D=1`；**G** `--elevated-write --log <uid1000 文件> --bogus`：参数解析 `die` 也写了文件 `old_G=1`；**H** `--image $'/nonexistent-d1059\nroot ALL=(ALL) NOPASSWD: ALL'`：`old_H_forged_standalone_lines=2`（日志里 2 行以 `root ALL=` 开头的独立行，无时间戳前缀）。三组均为预期尾段 rc=1（镜像不存在 → 失败）。
- **修复**：① `log_line()` 把 `\r`/`\n` 压成空格（`msg="${msg//$'\r'/ }"; msg="${msg//$'\n'/ }"`），并在写文件前加门 `if [ -n "${LOG_FILE}" ] && ! { [ "${MODE}" = "elevated" ] && [ -z "${LOG_ELEVATED_OK}" ]; }; then`——`--elevated-write` 解析阶段 `die`/`log_fail` 也不得提前以 root 写文件。② 新增 `file_owner_uid`（先 GNU `stat -c '%u'`、失败再 BSD/macOS `stat -f '%u'`）、`path_has_symlink`（从 `/` 逐级 `[ -L ]`）、`log_file_setup_elevated`（`--caller-uid` 必须为数字；`--log` 必须满足 `-f`、`! -L`、`path_has_symlink` 不命中、属主 == 调用者 uid；任一不满足 → stderr 警告并 `LOG_FILE=""`，不 `mkdir -p` / 不 `touch` / 不 `chmod` / 不新建；缺 `--caller-uid` 同样 fail-closed）。③ `elevated_write()` root 检查后第一行调 `log_file_setup_elevated`；`dd` 的 stderr 重定向目标改 `${LOG_FILE:-/dev/null}`；`"${DISKUTIL}" list` 的重定向加 `[ -n "${LOG_FILE}" ]` 守卫。④ `zj_act_write_and_finish` 在提权命令末尾追加 `--caller-uid '$(id -u)'`；`main()` 增 `--caller-uid` 解析。⑤ 既有加固不变（`--device-id`/`--sha`/`--size` 三份快照、`verify_image`、外接整盘、非根盘、镜像不在目标盘、容量、卸载前后身份复算）。
- **修复后验证（`d1059_verify.sh` 对工作树脚本，WSL bash 5.1，root + uid1000）**：**31 PASS / 0 FAIL**——NEW-A 符号链接→root 文件未被追加 + stderr“忽略不安全的日志路径” + rc=1；NEW-B root 属主 0600 文件拒写（提示同上）；NEW-C uid1000 自己的普通文件仍写入（`提权写入启动：device=/dev/disk9 image=/nonexistent-d1059` + `镜像文件不存在`，rc=1，证明真走到镜像校验而不是早退）；NEW-D 符号链接父目录拒写（`real/u.log` 原样）；NEW-E 缺 `--caller-uid` fail-closed（“缺少调用者 uid”）；NEW-F 不存在的日志文件不被创建、NEW-F2 不存在的父目录不被 `mkdir -p`；NEW-G `--elevated-write --log <file> --bogus` 不写文件（stderr 仍含“未知参数”）；NEW-H `--image` 带换行：`^root ALL=` 计数 0、换行压成空格并入原行（`image=/nonexistent-d1059 root ALL=(ALL) NOPASSWD: ALL` 命中 1 次）、文件正好 3 行；NEW-I `--caller-uid 0` 时 root 属主文件放行（root 直接调用路径）；NEW-J `setpriv` 以 uid1000 直跑 `--elevated-write`：不写文件、rc=1、stderr“需要 root 权限”；NEW-K `--caller-uid abc` 拒。`bash -n` 旧/新均 OK；既有 `test-zhuojian-flow.sh`（T1 加“提权命令带调用者 uid”断言）**107 PASS / 0 FAIL**。
- **重打包（九）**：`downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.0.zip` 125,099 B → **126,237 B**，sha256 `4715dfe6939759f4e61416909c80e5d0dd309f649ef1fe210b70f98e1fc78592`（`build-macos-package.py` 产出，`.sha256` 同步，`release/installer/macos/` 镜像同步）；zip 内 `Contents/MacOS/shuyuan-usb-maker` 39,560 B（755），解包 `sha256sum` 与工作树 `tr -d '\r'` 后同为 `e95e9ddb50739e0ca5364da24b633f1ff50318a0eaa5b831864b1e5c20b165dc`；Linux tar.gz（46,492 B / `04973715…`）、Windows exe（102,912 B / `7c93d1d8…`）、OpenHarmony HAP（252,279 B / `ff27e800…`）源码未改，不重建。
- **去重 / 勘误**：D929-1 即本项旧账（macOS 提权日志路径符号链接 + 换行注入），本轮收口并立 CR-032；D929-2（osascript root 执行用户可写 `.app` 内脚本/Perl）、D1010（Linux `pkexec` 执行用户可写 helper）、D870（Linux 普通用户 `log_file_setup` 日志路径符号链接）、D952（Windows 自提权 exe 目录可写）仍未改。顺带勘误 D1058 文档三处（本文件、`45-…` §7.56、`CHANGELOG.md`）：Windows `app.manifest` 实为 `<requestedExecutionLevel level="asInvoker" …/>`，管理员令牌来自 `Main()` 在 `!IsAdministrator() && !noElevate` 时 `psi.Verb = "runas"` 重启自己（原写“清单 requireAdministrator 启动即自提权”不实）。
- **边界**：WSL bash 5.1 动态复现/验证（GNU `stat -c` 路径），不是真实 macOS + 真 U 盘；root 子进程由 root 直接运行 `--elevated-write` 模拟（未走真实 `osascript … with administrator privileges` 授权弹窗）；父进程 `zj_act_write_and_finish` 的 `--caller-uid` 传递由 `test-zhuojian-flow.sh` T1 断言覆盖（`as_elevated` 为桩，未真正提权）；macOS 上 `stat -f '%u'` 分支（`file_owner_uid`）未实跑；`bash 3.2` 未实跑；未单独做“硬链接指向其他属主文件”的 PoC（属主校验同样会拦：目标属主 ≠ 调用者，仅指向调用者自己的文件才放行，同权限无害）；D929-2 / D1010 / D870 / D952 未动。
- **未做**：D929-2（root 执行用户可写 `.app` 内脚本/Perl：改为固定路径预置 helper 或由 root 复核脚本哈希）不在本轮；`--log` 文件打开仍非 `O_NOFOLLOW` 句柄级校验（路径链 + 属主 + `-L` 三项检查与 `>>` 打开之间仍有理论 TOCTOU，仅同 uid 用户在极短窗口内可争用，未做下一轮加固清单）；未在真实 macOS 上重跑。

## CR-033（2026-12-25）：macOS「铸简台」提权命令以 root 直接执行 .app 内用户可写脚本 + Perl 校验器（旧账 D929-2 收口，CWE-250 / CWE-732 / CWE-367）

- **归属 / 定级**：`scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` 的 `zj_act_write_and_finish` → `as_elevated` → `elevated_write`/`verify_image`。**P2 条件性 / 本地**：`do shell script … with administrator privileges` 以 root 运行 `.app` 内 `Contents/MacOS/shuyuan-usb-maker`，`verify_image` 又以 root 执行 `.app` 内 `Contents/Resources/shuyuan-verify-image.pl`；两文件都在用户可写的 `.app` 里（README 明确“拖到应用程序（或任意目录）”）。同机另一本地用户（或另一个 uid）替换任一文件，管理员点【准 · 开始制作】并授权后 root 即执行攻击者代码。本条即台账 **D929-2** 原文所记（原修复建议：发行包安装 root 所有固定 helper / 签名公证；“最低限度”校验属主·符号链接·摘要）；本轮按“最低限度+”收口，不引入签名/root helper（签名链仍是 P2 预留）。
- **旧代码坐标**（d3db8e4）：`zj_act_write_and_finish` 旧 866-877 `cmd="${q_self} --elevated-write --device ${q_dev} … --caller-uid ${q_uid} >/dev/null 2>&1"`（`q_self="$(sh_quote "${SELF}")"`，`SELF="${HERE}/$(basename "$0")"` 在 `.app` 内）；`elevated_write` 旧 455 `verify_image "${IMAGE}" || die "提权阶段镜像校验失败"`；`verify_image` 旧 231 `perl_bin="$(command -v perl || echo /usr/bin/perl)"`、旧 237 `out="$("${perl_bin}" "${VERIFY_PL}" "${IMAGE}" 2>&1)"`（`VERIFY_PL="${RES_DIR}/shuyuan-verify-image.pl"`，`.app` 内）。
- **动态 PoC（修复前，`d1060_verify.sh`：WSL bash 5.1，root 跑 `git show d3db8e4:…` 旧脚本；`/srv/d1060` 下 `1000:1000` 的 `.app` 副本模拟“别的本地用户可写的安装位置”，`/bin/sh -c <命令>` 模拟 `do shell script`，`setpriv --reuid=1000 --regid=1000 --clear-groups` 造 uid1000 文件）**：**A** 恶意 `shuyuan-verify-image.pl`（写 marker 后伪造 `SIZE=/SHA256=`，exit 0）→ `old_A_malicious_verifier_ran_as_root=1`，marker `euid=0 ruid=0 argv=…/usb-fixture.img`；**B** 恶意 `shuyuan-usb-maker`（写 marker，exit 0）→ `old_B_malicious_script_ran_as_root=1`，marker `euid=0`。
- **修复**：`zj_act_write_and_finish` 确认瞬间先算 `SELF`/`VERIFY_PL` 的 SHA-256（须 64 位小写 hex；算不出、或待拼进单行命令的字段含 CR/LF 即拒绝提权，新增 `has_newline`）；新增 `zj_build_elevated_cmd`，提权命令改成单行 `/bin/bash -c '<固定启动器>' sy-elev '<SELF>' '<SELF_SHA>' '<VERIFY_PL>' '<PL_SHA>' '<CALLER_UID>' --elevated-write --device … --caller-uid …`；启动器（root 身份）四步：① `pathok`——`SELF` 与 `VERIFY_PL` 须绝对路径、逐级非符号链接、逐级属主 ∈ {root, 调用者 uid}、逐级非 world-writable、目录 group-writable 仅当属主 root（如 `/Applications` 的 `root:admin`）、普通文件非 group/other-writable，否则 stderr `elevated-refused` + exit 99；② `mktemp -d /var/run/sy-elev.XXXXXX`（回落 `/tmp`）→ `cd + pwd -P` 规范成物理路径（macOS `/var→/private/var`、WSL `/var/run→/run` 都是符号链接，子进程 `path_has_symlink` 要求路径链干净）→ `chmod 700` → 两文件 `cat` 成副本；③ 对「副本」算 SHA-256 与 `$2/$4` 比对，不等 `rm -rf` + `elevated-refused` + exit 98；④ `shift 5` 后 `exec /bin/bash <副本脚本> --verify-pl <副本校验器> --verify-pl-sha $4 "$@"`。子进程：`elevated_write` 顶部注册 `trap 'rm -rf 快照目录' EXIT`（仅目录名匹配 `sy-elev.*`），任何 `die`/失败都清快照；`main()` 增 `--verify-pl`/`--verify-pl-sha` 解析；新增 `verify_pl_setup_elevated`（摘要须 64 位 hex、`-f`/`! -L`/`path_has_symlink` 不命中/属主 root/`shasum -a 256` 匹配，否则 `die`，不再回落 `.app` 内副本）；`verify_image` 的 `perl_bin` 优先 `/usr/bin/perl`；`zj_classify` 新增 E10（`elevated-refused` → “工具文件可能被替换，或所在位置不安全，为安全起见已停止写入；请从官方下载处重新解压整个工具包后再试。”）。
- **修复后验证（`d1060_verify.sh` 对工作树脚本，WSL bash 5.1，root + uid1000）**：**37 PASS / 0 FAIL**——旧版 `old_A_malicious_verifier_ran_as_root=1`（marker `euid=0 ruid=0 argv=…/usb-fixture.img`）、`old_B_malicious_script_ran_as_root=1`（marker `euid=0`）复现；新版：NEW-A 别人属主（1000）`.app`、调用者 501 → rc=99 + `elevated-refused`，两 marker 均未出现；NEW-B world-writable（777）目录 `.app` → rc=99，无 marker；NEW-C1 确认后换校验器 → rc=98 `快照摘要与确认阶段不一致`、快照目录已清；NEW-C2 确认后换主脚本 → rc=98；NEW-D 调用者自己的 `.app` 未篡改 → 摘要匹配进 `verify_image`（日志 `镜像校验通过`、`提权写入启动`，退出后 `/run/sy-elev.*` 为 0，trap 生效）；NEW-M root 所有（pkg 形态）`.app`、调用者 1000 → 放行；NEW-J 路径链含符号链接 → 99；NEW-K 组可写目录 775 → 99；NEW-L 组可写文件 775 → 99；直调 `--elevated-write`：NEW-E 缺 `--verify-pl-sha` → 拒（“缺少有效的校验器摘要”）、NEW-F 错摘要 → 拒（“摘要与确认阶段不一致”）、NEW-F2 非 hex → 拒、NEW-G 校验器非 root 属主 → 拒（“校验器不属 root”）、NEW-H 校验器为符号链接 → 拒（“路径不安全”）、NEW-I `--caller-uid abc` 仍 fail-closed。`test-zhuojian-flow.sh` T1 新增 6 条断言（走 `/bin/bash -c` 快照启动器、`sy-elev '<脚本>' '<sha>'`、不再把 `.app` 内脚本直接放首位、校验器快照参数、启动器副本复核 `[ "$h1" != "$2" ]`、`--verify-pl … --verify-pl-sha "$P4" "$@"` 注入）→ **113 PASS / 0 FAIL**。
- **重打包（十）**：`downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.0.zip` 126,237 B → **128,789 B**，sha256 `5d6fe42a9e36dd848e14dff25ba47afb836a295f8d9066c41cc03f50cf195a23`（`build-macos-package.py` 产出，`.sha256` 同步，`release/installer/macos/` 镜像同步）；zip 内 `Contents/MacOS/shuyuan-usb-maker` **47,733 B**（1062 行、755、LF），解包 `sha256sum` 与工作树同为 `c26a0ce4e9bd42e4bcd34ceb336968fbb849dab2418a381838b7c844ec3d1241`；`Contents/Resources/shuyuan-verify-image.pl` 12,933 B `726025658a7fbb1a9553466fce26e4654bde891a1dfaba231b34fff63e86dc2f` 未变；Linux tar.gz（46,492 B / `04973715…`）、Windows exe（102,912 B / `7c93d1d8…`）、OpenHarmony HAP（252,279 B / `ff27e800…`）源码未改，不重建。
- **去重 / 未清旧账**：D929-2 即本项（收口并立 CR-033）；未清——D1010（Linux `pkexec` 以 root 执行用户可写 `~/.local/share/shuyuan-usb-maker/shuyuan-usb-maker.sh` 与 verifier）、D870（Linux 普通用户 `log_file_setup` `>>` 跟随符号链接）、D952（Windows exe 目录普通用户可写 → 自提权/替换后重跑）、D1059 遗留（`--log` 打开非 `O_NOFOLLOW` 句柄级，路径链+属主+`-L` 与 `>>` 打开间理论 TOCTOU）。
- **边界**：WSL bash 5.1 动态复现/验证（GNU `stat -c` 分支），不是真实 macOS + 真 U 盘；`do shell script` 用 `/bin/sh -c <命令>` 模拟（未走真实 osascript 管理员授权弹窗）；新版启动器用 `sh_quote`/单引号传参、由 `/bin/bash -c` 解析——与 `do shell script` 的 `/bin/sh -c` 外层引用规则一致（外层 `sh` 只做拆词，内层 bash 解析启动器），但 macOS `bash 3.2` 未实跑；路径策略里“目录 group-writable 仅当属主 root”是刻意取舍（放行 `/Applications` 的 `root:admin`，拒绝调用者属主的 775 目录）；`stat -f`/`stat -f '%Lp'`（BSD）分支未实跑；**仍未防住**：与调用者同 uid 的恶意进程在“用户点【准】之前”把 `.app` 内文件换成自己的版本（父进程会如实对它算摘要）——这等价于同 uid 可执行任意代码，需靠发行侧签名/公证或 root 所有固定 helper（签名链/helper 属 P2 预留，未做）；同 uid 在“确认→启动器快照”窗口内替换文件会被摘要拦下（NEW-C1/C2），但窗口内替换“同内容无害文件”不算攻击；`--verify-pl-sha` 与 `--verify-pl` 成对直调时 root 自己跑 root 属主文件视为合法 root 行为；未清旧账：D1010（Linux `pkexec` 以 root 执行用户可写 `~/.local/share/shuyuan-usb-maker/shuyuan-usb-maker.sh` 与 verifier）、D870（Linux 普通用户 `log_file_setup` `>>` 跟随符号链接）、D952（Windows exe 目录普通用户可写 → 自提权/替换后重跑）、D1059 遗留（`--log` 打开非 `O_NOFOLLOW` 句柄级）。

---

## CR-034：Linux「铸简台」pkexec 以 root 直接执行用户可写脚本 + 用户可写 Python 校验器（D1061，2026-12-25，收口旧账 D1010）

- **类别 / 定级**：CWE-250（以不必要的权限执行）/ CWE-732（关键资源权限分配不当）/ CWE-367（TOCTOU）｜**P2 条件性 / 本地**
- **位置**：`scripts/installer/linux/shuyuan-usb-maker.sh` — `zj_spawn_writer` 旧 887-895（`"${pkexec_bin}" "${SELF}" --device …`）、`verify_image` 旧 409-424（`python3 "${verify_py}"`）、`find_verify_py`（首选 `${SCRIPT_DIR}/shuyuan-verify-image.py`）、`install-linux.sh` 安装到 `${DATA_HOME}/shuyuan-usb-maker`（默认 `~/.local/share/…`，用户可写）。
- **根因**：非 root 的「铸简台」父进程把 `SELF` 直接交给 `pkexec` 以 root 运行；root 子进程随后又用 `python3` 运行同目录用户可写的 `shuyuan-verify-image.py`。两文件都在普通用户可写目录里，别的本地用户替换其一 → 管理员在 polkit 授权框点“是”后 root 执行攻击者代码。
- **动态 PoC（修前，`d1061_verify.sh`：WSL bash 5.1，root 跑 `git show HEAD:…` 旧脚本；`/srv/d1061/old_a`、`/srv/d1061/old_b` 为 1000:1000 的 app 副本）**：**A** 恶意 python 校验器（写 marker 后伪造 `{"ok": true, "size": 6308352, "sha256": "d173…"}`）→ `RESULT old_A_malicious_verifier_ran_as_root=1 rc=1 marker=euid=0 ruid=0 argv=…/usb-fixture.img --json`；**B** 恶意主脚本（写 marker `euid=$(id -u)`，exit 0）→ `RESULT old_B_malicious_script_ran_as_root=1 rc=0 marker=euid=0`。
- **CR-034 修复（`shuyuan-usb-maker.sh` 1144 → 1324 行、52,567 → 62,089 B；sha256 `803b3a951b9ce6312c9b48fc770b0496e704425e9ce0f9a36edbbad7e5cf3b52`）**：
  - 全局新增 `VERIFY_PY` / `VERIFY_PY_SHA` / `VERIFY_ERR`；新增 `has_newline`、`path_has_symlink`、`verify_py_setup_elevated`。
  - 新增 `zj_elev_launcher`（固定启动器 heredoc），`zj_spawn_writer` 非 root 分支：确认后对 `SELF` 与 `find_verify_py` 结果算 SHA-256；`self_sha`/`py_sha` 非 64 位 hex 或 `SELF/verify_py/DEVICE/IMAGE/logf/EXPECTED_*` 含 CR/LF → `log` + 返回 2（fail-closed，不调用 pkexec）；通过则 `"${pkexec_bin}" /bin/bash -c "$(zj_elev_launcher)" sy-elev "${SELF}" "${self_sha}" "${verify_py}" "${py_sha}" "$(id -u)" --device … &`。
  - 启动器（root）：`[ "$#" -ge 5 ]`、`id -u == 0`；`caller="${PKEXEC_UID:-$5}"` 须纯数字；`P_SHA`/`P_PYSHA` 须 64 位小写 hex；`pathok` 双文件（绝对路径、拒 `//`/`/../`/`/./`/`..`/`.`/CR/LF、逐级 `-L` 拒、逐级属主 ∈ {root, caller}、`stat -c %a` 拒 `m&2`（world-writable）、目录 `m&020` 仅属主 root 放行、普通文件拒 `m&022`）；`mktemp -d /run/sy-elev.XXXXXX || /tmp/…` + `cd && pwd -P` + `trap rm -rf EXIT` + `chmod 700`；`cat` 两份副本；`sha256sum` 分别与 `$2`/`$4` 比对（不符 → `rm -rf` + stderr `elevated-refused: 快照摘要与确认阶段不一致` + exit 98）；`shift 5; exec /bin/bash "$d/shuyuan-usb-maker.sh" --verify-py "$d/shuyuan-verify-image.py" --verify-py-sha "$P4" "$@"`（无校验器时只 `exec … "$@"`）。
  - 子进程：`main` 开头 `case "$(basename "${SCRIPT_DIR}")" in sy-elev.*) trap 'rm -rf -- "${SCRIPT_DIR}"' EXIT ;; esac`；`parse_args` 新增 `--verify-py` / `--verify-py-sha`；`verify_image` 在 `EUID == 0 && (VERIFY_PY || VERIFY_PY_SHA)` 时 `verify_py_setup_elevated || die "${VERIFY_ERR}"`，`py_bin` 优先 `/usr/bin/python3` 并回落 `command -v python3`；`find_verify_py` 优先 `VERIFY_PY`。
  - `zj_classify` 首条新增 `*elevated-refused*|*启动文件完整性*|*校验器摘要*|*校验器路径*|*校验器不属*` → `E10`（与 macOS CR-033 同文案）；`zj_act_write_and_finish`：`zj_spawn_writer` 返回 2 → `log` + `ZJ_DIAG_DETAIL` + `zj_fail_choice "E10"`；子进程 `wrc` 为 98/99 → `fail_line="elevated-refused: 启动文件位置、属主或摘要复核未通过（提权阶段退出码 ${wrc}）"` 走 `zj_classify` → E10。
  - 测试 `test-zhuojian-flow.sh` 新增 **T12**（19 条）：静态断言（`/bin/bash -c "$(zj_elev_launcher)" sy-elev`、`hasnt` `"${pkexec_bin}" "${SELF}" --device`、摘要与 uid 参数、启动器注入 `--verify-py/--verify-py-sha`、`pathok`、`h1/h2` 复核、`die "${VERIFY_ERR}"`、`--verify-py-sha` 解析、E10、`sy-elev.*) trap`）+ 启动器 `bash -n` + 启动器文本断言（`pathok() {`、`exit 98`、`exit 99`、`mktemp -d /run/sy-elev.XXXXXX`、属主只认 root/调用者、拒 `m&022`、`PKEXEC_UID` 优先）。
- **修复后验证（`d1061_verify.sh`，WSL bash 5.1，root + uid 1000/501，mock pkexec 记录 NUL 分隔 argv、`PKEXEC_UID` 环境变量模拟）**：**54 PASS / 0 FAIL**——旧版 `old_A=1`/`old_B=1` 复现；新版：NEW-A 别人属主 app、调用者 501 → argv[0]=`/bin/bash`、argv[1]=`-c`、argv[3]=`sy-elev`、argv[4]/[6] 为 app 内两文件路径、argv[8]=`501`，root 执行 → rc=99 `elevated-refused`、两 marker 均无；NEW-B 777 目录 → 99；NEW-C1 确认后换校验器 → 98 `快照摘要与确认阶段不一致`、无 marker、快照目录 0；NEW-C2 换主脚本 → 98；NEW-D 正向（23 个 argv）→ 日志 `镜像校验通过`、无校验器拒绝、停在「不是块设备」（未触碰块设备）、快照目录 0；NEW-M root 属主 app、调用者 1000 → 放行；NEW-J 路径链符号链接 → 99；NEW-K 组可写目录 775 → 99；NEW-L 组可写文件 775 → 99；NEW-N `PKEXEC_UID=501` 与 argv（1000）不一致 → 99；直调 `--verify-py/--verify-py-sha`：NEW-E 缺摘要 → `校验器摘要缺失或格式无效` 且日志无 `镜像校验通过`、NEW-F 错摘要 → `校验器摘要与确认阶段不一致`、NEW-F2 非 hex → 格式无效、NEW-G 校验器属主 1000 → `校验器不属 root`、NEW-H 符号链接 → `校验器路径不安全`、NEW-H2 只给摘要 → 路径不安全、NEW-POS 正向 → `镜像校验通过`；NEW-I 调用者 `abc` → 99 调用者身份无效；NEW-O 启动器直调脚本摘要不符 → 98；NEW-Q 校验器摘要不符 → 98；NEW-P 父进程 `EXPECTED_DEVICE_ID` 含换行 → rc=2 且 pkexec 未被调用（0 argv）；收尾无 `/run|/tmp/sy-elev.*` 残留。
- **回归**：`bash scripts/installer/linux/test-zhuojian-flow.sh` → **114 PASS / 0 FAIL**（95 + T12 19 条）。
- **重打包（十一）**：`bash scripts/installer/linux/build-linux-package.sh` → `downloads/usb-maker/shuyuan-usb-maker-linux-v2.3.0.tar.gz` 46,492 B → **49,533 B**，sha256 `04973715…` → `3cd1f69bb685e8e2d6062f10e5b98857535c2ff8f7f9e67face6849005fed581`（`.sha256` 同步，`release/installer/linux/` 镜像同步；tar.gz 被 `.gitignore` 的 `*.tar.gz` 忽略、不入库，仅 `.sha256` 入库）；9 个成员、`--owner=0 --group=0`；`shuyuan-usb-maker/shuyuan-usb-maker.sh` **62,089 B**（1324 行、755、0 CR），`tar -xOf | sha256sum` 与工作树同为 `803b3a95…3b52`；`shuyuan-verify-image.py` 16,363 B `b1a3cfeca3d4d86cdb88b0483910d04a6d9de2d8911c6a1ebd33600cf41535a8` 未变；Windows exe / macOS zip / OpenHarmony HAP 未重建。
- **去重 / 未清旧账**：D1010 即本项（收口并立 CR-034）；未清——D870（Linux 普通用户 `log_file_setup` `>>` 跟随符号链接）、D952（Windows exe 目录普通用户可写 → 自提权/替换后重跑）、D1059 遗留（`--log` 打开非 `O_NOFOLLOW` 句柄级）、D1060 边界（同 uid 在点【准】前换文件，需签名/root helper）。
- **边界**：WSL bash 5.1 动态验证（GNU `stat -c` / `sha256sum` / `/usr/bin/python3` 分支），**不是真实 Linux 桌面 + 真 U 盘**；`pkexec` 以「mock 记录 NUL 分隔 argv + root 设 `PKEXEC_UID` 执行」模拟（未走真实 polkit 授权弹窗、真实 `pkexec` 的 PATH/env 清洗与日志）；`pkexec` 授权框里程序名会显示 `/bin/bash`（polkit 通用提示），属预期；**仍未防住**：与调用者同 uid 的进程在“用户点【准】之前”替换 app 内文件（父进程会如实对恶意内容算摘要，等效同 uid 任意代码执行，需签名/root helper，P2 预留）；同 uid 在“确认→启动器快照”窗口内替换会被摘要拦下（NEW-C1/C2）；路径策略里“目录 group-writable 仅当属主 root”是刻意取舍（家目录/安装目录 umask 002 产生的 775 会 E10 拒绝，需 `chmod g-w`）。

---

## CR-035：Linux「铸简台」pkexec 子进程 --log 一次性路径校验（校验后按路径 >> / chmod）→ 同 uid 换符号链接让 root 追加/改权限任意文件（D1062，2026-12-25，收口旧账 D870 第 2 项）

- **类别 / 定级**：CWE-367（TOCTOU）/ CWE-59（链接跟随）｜**P2 条件性 / 本地**（需与调用者同 uid 的本地进程 + 管理员经 GUI 触发 pkexec 提权；实害为 root 任意文件追加一行日志 + 任意文件 chmod 600，可 DoS，未证到提权）
- **位置**：`scripts/installer/linux/shuyuan-usb-maker.sh`（HEAD `fcaaee1`）— `log_file_setup` 旧 78–95（预检后 `mkdir -p`/`touch`/`chmod 600 "${LOG_FILE}"`）、`log()` 旧 97–106（`>> "${LOG_FILE}"`）；`zj_spawn_writer` 传 `--log "${logf}"`（父进程以用户身份清空/写 `~/.local/state/shuyuan-usb-maker/usb-maker.log` 或 `mktemp` 回退名）。
- **根因**：CR-030（D1057）加的 pkexec 子进程 `--log` 校验是**一次性路径级**检查（`-L`/`-f`/`stat -c %u == PKEXEC_UID`）；校验通过后 root 仍按路径重开文件（`chmod 600 "${LOG_FILE}"`、每次 `log()` 的 `>> "${LOG_FILE}"`，bash 重定向跟随符号链接）。同 uid 进程只要在预检之后把路径原子替换为指向任意文件的符号链接（或 `chmod` 瞬间撞上），root 就会跟着写/改权限。
- **动态 PoC（修前，`d1062_verify.sh`：WSL bash 5.1 root，`setpriv --reuid=1000` 模拟调用者；`/srv/d1062/app_old` 为 1000:1000 的 app 副本、脚本取 `git show HEAD`；子进程按 pkexec 形态 `PKEXEC_UID=1000 /bin/bash <app>/shuyuan-usb-maker.sh --device /dev/sdz --image <fixture> --verify --yes --log /srv/d1062/logs/u.log` 以 root 跑）**：
  - **OLD-A（追加）**：起跑 30 ms 后 uid1000 执行 `ln -sfn victim u.log.tmp && mv -Tf u.log.tmp u.log`（原子换链接；victim = `/srv/d1062/victimdir/secret.txt` root:root 0644，内容 1 行）→ **5/5 命中**：`RESULT old_append_race_hits=5/5 old_log_line_hits=5/5 rc=1 victim_lines=3`，snapshot = `ORIGINAL-VICTIM-LINE|[2026-12-25 12:32:31] INFO 镜像校验通过: /mnt/…/usb-fixture.img（6308352 bytes, SHA-256 d173a88bc733d89d277f3b06efde40dd60f3fb41fdb4dbadf6ec76c8e5cc6679）…`（另有 `不是块设备` 行）。
  - **OLD-B（chmod）**：起跑同时 uid1000 单进程持久循环翻转 普通文件↔符号链接 → `RESULT old_chmod_race_hits=1`（连跑 3 次分别 5/1/2 次内命中），victim 权限 0644 → **0600**。
- **CR-035 修复（`shuyuan-usb-maker.sh` 1324 → 1354 行、62,089 → 63,649 B；sha256 `72713b59e84d38fd667ef9e0f6231d31d72d9834c0cabb0dff5bb5e7c6234f8b`）**：
  - 全局新增 `LOG_FD=""`（line 30，紧随 `LOG_FILE` 注释说明）。
  - `log_file_setup`（81–123）pkexec 分支：保留路径预检（`-L`/`-f`/`stat -c %u`）；通过后 `if ! { exec 9>>"${LOG_FILE}"; } 2>/dev/null; then LOG_FILE=""; LOG_FD=""; warn "无法打开日志文件（已丢弃文件日志）"; return 0; fi`（`{ …; } 2>/dev/null` 组重定向是一次性的，不吞 stderr）；`fd_uid="$(stat -L -c '%u' /proc/self/fd/9 …)"`、`fd_type="$(stat -L -c '%F' /proc/self/fd/9 …)"`，若 `fd_uid != PKEXEC_UID` 或 `fd_type` ∉ {`regular file`, `regular empty file`} → `exec 9>&-`、`LOG_FILE=""`、`LOG_FD=""`、`warn "忽略不安全的日志路径（打开对象不是调用者所有的普通文件）"`、`return 0`；通过则 `chmod 600 /proc/self/fd/9 2>/dev/null || true`、`LOG_FD="9"`、`return 0`（不再落到外层 `mkdir -p`/`touch`/`chmod 600` by path）。
  - `log()`（125–136）：`if [[ -n "${LOG_FD}" ]]; then printf '%s\n' "${line}" >&"${LOG_FD}" 2>/dev/null || true; elif [[ -n "${LOG_FILE}" ]]; then printf '%s\n' "${line}" >> "${LOG_FILE}" 2>/dev/null || true; fi`。非 pkexec 路径（普通用户自身 / root CLI）行为不变。
  - `test-zhuojian-flow.sh` 新增 **T13**（12 条：7 静态 + 5 行为级，行为级仅 root 下跑）：静态——`{ exec 9>>"${LOG_FILE}"; } 2>/dev/null`、`stat -L -c '%u' /proc/self/fd/9`、`stat -L -c '%F' /proc/self/fd/9`、`chmod 600 /proc/self/fd/9`、`printf … >&"${LOG_FD}"`、`exec 9>&-`、`awk` 断言 LOG_FD 分支在 LOG_FILE 分支之前；行为级——（source 后直接调 `log_file_setup`）属主不是 PKEXEC_UID 的路径被丢弃（`"|"`）、调用者自己的普通文件被接受并 `LOG_FILE|9|600`、`probe-line` 经 fd 9 落入文件、校验后 `rm+ln -s` 换链接 `log` 后 victim 仍 `ORIG` 且权限 644。
- **修复后验证（`d1062_verify.sh`）**：**25 PASS / 0 FAIL**（连跑 3 次一致）——OLD-A 5/5、OLD-B 命中复现；NEW-A 同 30 ms 换链接 ×5 → victim 0 命中、stderr 5/5 有 `镜像校验通过`、victim 原样；NEW-B 起跑即符号链接：旧、新都 `忽略不安全的日志路径`（CR-030 预检生效）、victim 1 行；NEW-C 子进程打开后 `/proc/<pid>/fd/9` → `/srv/d1062/logs/u.log`，换链接后 → `/srv/d1062/logs/u.log (deleted)`，victim 仍 1 行；NEW-D 正常路径 `镜像校验通过` 落盘、`stat -c %a` = 600、属主 1000、stderr 日志仍上屏（组重定向未吞 stderr）；NEW-E 旧版正常路径落盘对照。
- **回归**：`bash scripts/installer/linux/test-zhuojian-flow.sh` → **126 PASS / 0 FAIL**（114 + T13 12 条）。
- **重打包（十二）**：`bash scripts/installer/linux/build-linux-package.sh` → `downloads/usb-maker/shuyuan-usb-maker-linux-v2.3.0.tar.gz` 49,533 B → **51,443 B**，sha256 `3cd1f69b…` → `12fff85354a82edf464d139066884d26a38d255c4df892610b18dbb13b23ef5d`（`.sha256` 同步，`release/installer/linux/` 镜像同步；tar.gz 被 `.gitignore` 的 `*.tar.gz` 忽略、不入库，仅 `.sha256` 入库）；9 个成员、`--owner=0 --group=0`；`shuyuan-usb-maker/shuyuan-usb-maker.sh` **63,649 B**（1354 行、755、0 CR）与工作树同为 `72713b59…4f8b`；`shuyuan-verify-image.py` 16,363 B `b1a3cfec…` 未变；Windows exe / macOS zip / OpenHarmony HAP 未重建。
- **去重 / 未清旧账**：旧账 D870 第 2 项「Linux `--log`/GUI 日志路径跟随符号链接」——其「预检 + `/tmp` 可预测回退名」部分已由 CR-030（D1057）收口，「校验通过之后按路径重开」残留由本轮 CR-035 收口；D870 其余项（Windows 日志收集器 `File.Copy` 解引用、`patch-3a6000-flash-tool.py` 符号链接、验收镜像 root 自动批准、百工 `ReadFile` 中间目录符号链接等）未动。未清——D952（Windows 自提权）、D1059 遗留（macOS `--log` 非 `O_NOFOLLOW` 句柄级）、D1060 边界（macOS 同 uid 点【准】前换 .app）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）。
- **边界**：WSL bash 5.1 动态复现/验证（GNU `stat -c`、`/proc/self/fd`），不是真实 Linux 桌面 + 真 U 盘；pkexec 子进程用「root 直接 exec 脚本 + `PKEXEC_UID=1000`」模拟（未走真实 polkit 授权弹窗与 env 清洗）；OLD-B 的 chmod 命中靠高频翻转竞争（1–20 次内，非必中；根因同 OLD-A 源码按路径 chmod）；新代码仍有「预检 stat 之后、`exec 9>>` 打开之前」的微秒级窗口——若被换成**悬空**符号链接，root 会以 `O_CREAT` 在攻击者指定路径新建一个空的 root 属主文件，随后 fd 复核不过立即 `exec 9>&-` 丢弃日志（不写内容、不 chmod；比旧版「任意追加/改权限」收敛，但空文件创建残留未收口）；fd 9 无 `O_CLOEXEC`，可被 root 侧子进程继承（同信任域无害）；非 pkexec 的 root 直跑（`sudo shuyuan-usb-maker.sh --log X`）不做校验（执行者本就是 root，非边界）。

---

## CR-036：macOS「铸简台」提权子进程 --log 一次性路径校验（校验后按路径 >> / 2>> 重开）→ 同 uid 换符号链接让 root 追加日志到任意文件（D1063，2026-12-25，CR-032/D1059 遗留收口）

- **类别 / 定级**：CWE-367（TOCTOU）/ CWE-59（链接跟随）｜**P2 条件性 / 本地**（需与调用者同 uid 的本地进程 + 管理员在系统授权框输密码触发 `osascript … with administrator privileges`；实害为 root 任意文件追加受控程度有限的日志行，可污染/撑爆目标文件，未证到提权）
- **位置**：`scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker`（HEAD `43f0f6c`，旧 47,733 B / 1062 行，sha256 `c26a0ce4e9bd42e4bcd34ceb336968fbb849dab2418a381838b7c844ec3d1241`）— `log_file_setup_elevated` 旧 201–220（一次性路径预检后 `LOG_ELEVATED_OK=1; return 0`，旧 218）、`log_line()` 旧 65–79（旧 72–73 `mkdir -p` + `printf … >> "${LOG_FILE}"`）、`elevated_write` 旧 562/564 `local dd_err="${LOG_FILE:-/dev/null}"` + `dd … 2>>"${dd_err}"`、旧 581–583 `"${DISKUTIL}" list "${DEVICE}" >> "${LOG_FILE}" 2>&1 || true`。
- **根因**：CR-032（D1059）加的提权子进程 `--log` 校验是**一次性路径级**检查（`--caller-uid` 数字 / `-f` / `! -L` / `path_has_symlink` / `file_owner_uid == CALLER_UID`）；校验通过后 root 仍按路径重开文件（`log_line()` 的 `mkdir -p "$(dirname …)"` + `>> "${LOG_FILE}"`；`dd` 的 `2>>"${dd_err}"`；`diskutil list` 的 `>> "${LOG_FILE}"`，bash 重定向跟随符号链接）。与调用者同 uid 的进程只要在预检之后把路径原子替换为指向任意文件的符号链接，root 就会把日志行追加进该文件。
- **动态 PoC（修前，`d1063_verify.sh`：WSL bash root；不经过 osascript，直接以 root 跑提权子进程形态 `/bin/bash <app>/shuyuan-usb-maker --elevated-write --device /dev/disk9 --image /mnt/c/…/sy-usb-fixture/usb-fixture.img --log /srv/d1063/logs/u.log --sha d173a88b… --size 6308352 --device-id 'node=/dev/disk9|name=YuanJian|bytes=68719476736|protocol=USB|whole=Yes|internal=No|uuid=D1063-TEST' --caller-uid 1000 --verify-pl /srv/d1063/pl/shuyuan-verify-image.pl --verify-pl-sha 72602565…`；`/srv/d1063/app_old`、`app_new` 为 root 属主副本；victim = `/srv/d1063/victimdir/secret.txt` root:root 0644 1 行；uid1000 经 `setpriv --reuid=1000 --regid=1000 --clear-groups` 执行 `ln -sfn victim u.log.tmp && mv -Tf u.log.tmp u.log`）**：
  - **OLD-A（追加）**：起跑 30 ms 后换符号链接 → 连跑 3 次分别 **4/5、3/5、4/5 命中**（未中的 1–2 次：换链接落在旧版预检之前，被旧版 `-L` 预检挡下）；victim 由 1 行变 **4 行**，snapshot = `ORIGINAL-VICTIM-LINE|[2026-12-25 12:47:42] INFO 提权写入启动：device=/dev/disk9 image=/mnt/…/usb-fixture.img|[2026-12-25 12:47:42] INFO 镜像校验通过: …（6308352 bytes, SHA-256 d173a88bc733d89d277f3b06efde40dd60f3fb41fdb4dbadf6ec76c8e5cc6679）|[2026-12-25 12:47:42] FAIL /dev/disk9 不是外接物理整盘（diskutil list external physical 未找到），拒绝写入`；属主/权限仍 `0:0 644`。
- **CR-036 修复（`shuyuan-usb-maker` 1062 → 1105 行、47,733 → 50,271 B；sha256 `641038b1de7a0827ef99bcf2b875f123916b2b25cbcf32d504b90c02aed48657`；diff +48/−5）**：
  - 全局新增 `LOG_FD=""`（line 28，紧随 `LOG_ELEVATED_OK`）。
  - `log_file_setup_elevated`（209–254）：路径预检（`-L`/`-f`/`path_has_symlink`/`file_owner_uid == uid`）保留；通过后 `perl_bin=/usr/bin/perl`（不可执行则 `command -v perl`，为空 → stderr `找不到 perl，无法复核日志 fd（已丢弃文件日志）` + `LOG_FILE=""` + return）；`if ! { exec 9>>"${f}"; } 2>/dev/null; then …丢弃…`；`fd_meta="$(perl -e 'open(my $h, "<&=", 9) or exit 2; my @s = stat($h); @s or exit 3; printf "%u %d", $s[4], (($s[2] & 0170000) == 0100000) ? 1 : 0;' 2>/dev/null || true)"`；`if [ "${fd_meta}" != "${uid} 1" ]; then exec 9>&-; stderr '忽略不安全的日志路径（打开对象不是调用者所有的普通文件）'; LOG_FILE=""; return 0; fi`；`LOG_FD=9; LOG_ELEVATED_OK=1; return 0`。
  - `log_line()`（65–83）：`if [ -n "${LOG_FD}" ]; then printf '[%s] %s\n' "${ts}" "${msg}" >&9 2>/dev/null || true; else mkdir -p …; printf … >> "${LOG_FILE}" 2>/dev/null || true; fi`（stderr 那行 `>&2` 不动；非提权/未钉 fd 的路径行为不变）。
  - `elevated_write`：`local dd_err="${LOG_FILE:-/dev/null}" dd_rc=0`；`if [ -n "${LOG_FD}" ]; then dd if="${IMAGE}" of="${raw}" bs=1048576 2>&9 || dd_rc=$?; else dd … 2>>"${dd_err}" || dd_rc=$?; fi`；`if [ "${dd_rc}" -ne 0 ]; then die "dd 写入失败"; fi`（599–606）；`diskutil list`：`if [ -n "${LOG_FD}" ]; then "${DISKUTIL}" list "${DEVICE}" >&9 2>&1 || true; elif [ -n "${LOG_FILE}" ]; then … >> "${LOG_FILE}" 2>&1 || true; fi`（622–627）。
  - `test-zhuojian-flow.sh` 新增 **T13**（13 条，插在 T9 前）——8 静态：`{ exec 9>>"${f}"; } 2>/dev/null`、`open(my $h, "<&=", 9) or exit 2; my @s = stat($h)`、`if [ "${fd_meta}" != "${uid} 1" ]; then`、`exec 9>&-`、`LOG_FD=9`、`printf '[%s] %s\n' "${ts}" "${msg}" >&9 2>/dev/null || true`、`"${DISKUTIL}" list "${DEVICE}" >&9 2>&1 || true`、`dd if="${IMAGE}" of="${raw}" bs=1048576 2>&9 || dd_rc=$?`；5 行为级（仅 root 下跑，source 脚本后直调）——调用者属主文件 → 输出 `LOG_FILE|9|1` 且 `probe-line` 落入文件、属主 99999 → `|` 丢弃、校验后 `rm -f + ln -s victim` 再 `log_line` → victim 仍 `ORIG` 且 `644`。
- **修复后验证（`d1063_verify.sh`）**：**34 PASS / 0 FAIL**（连跑 3 次一致）——OLD-A 3–4/5 命中复现；NEW-A 同 30 ms 换链接 ×5 → victim 0 命中、stderr 5/5 有 `镜像校验通过`、content `ORIGINAL-VICTIM-LINE`、mode 644；`new_after_swap_reject_hint=0/5`（换链接落在 `exec 9>>` 之后 → 走 fd 9，不触发复核丢弃）；NEW-B 起跑即符号链接：旧/新都 `忽略不安全的日志路径`、victim 1 行；NEW-C 子进程打开后 `/proc/<pid>/fd/9` → `/srv/d1063/logs/u.log`，换链接后 → `/srv/d1063/logs/u.log (deleted)`，victim 仍 1 行；NEW-D 正常路径 `提权写入启动` / `镜像校验通过` / `FAIL … 不是外接物理整盘` 经 fd 9 落盘、属主 1000、die rc=1；NEW-E 旧版正常路径落盘对照。
- **回归**：`bash scripts/installer/macos/test-zhuojian-flow.sh` → **126 PASS / 0 FAIL**（113 + T13 13 条；`bash -n` 两文件 OK）。
- **重打包（十三）**：`python3 scripts/installer/macos/build-macos-package.py` → `downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.0.zip` 128,789 B → **129,514 B**，sha256 `5d6fe42a…` → `98e16290776bb3ae448ba908168ad50a25110835e090b98c5576bdd148d561be`（`.sha256` 同步；`release/installer/macos/` zip 与 `.sha256` 镜像 `cmp` 一致）；zip 9 条目、`ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` **50,271 B**（1105 行、mode 755）与工作树同 `641038b1…8657`；`shuyuan-verify-image.pl` 12,933 B `726025658a7fbb1a9553466fce26e4654bde891a1dfaba231b34fff63e86dc2f`、`Info.plist` 1,233 B `6af94614664dbeab…`、`shuyuan-usb-maker.icns` 113,979 B `59787eb20fba3ddc…`、`使用说明.txt` 1,728 B `14d6525606ea864e…` 未变；版本号仍 v2.3.0；Linux tar.gz / Windows exe / OpenHarmony HAP 未重建。
- **去重 / 未清旧账**：旧账 D1059 遗留「macOS `--log` 非句柄级（`O_NOFOLLOW`）」由本轮 CR-036 收口（路径预检 + fd 9 钉死 + perl fstat 复核）；D1059 的 `--caller-uid`/`-L` 预检仍保留为首道门。未清——D952（Windows `Program.Main()` `Application.ExecutablePath`+`runas` 自提权，无签名/ACL/句柄校验）、D1060 边界（macOS 同 uid 点【准】前换 `.app` 内文件，需签名/root helper，P2 预留）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py <root 属主文件> --verify-py-sha <其真摘要>` 直调视为合法 root 行为）、CR-035 残留（Linux 预检 `stat`→`exec 9>>` 间悬空符号链接可让 root 新建空 root 属主文件；fd 9 无 `O_CLOEXEC`）、D870 其余项（Windows 日志收集器 `File.Copy` 解引用、`patch-3a6000-flash-tool.py` 符号链接、验收镜像 root 自动批准 `apr_*`、百工 `ReadFile` 中间目录符号链接绕过）。
- **边界**：WSL bash 5.1 + GNU `perl`/`shasum` 动态复现/验证，不是真实 macOS + 真 U 盘；未走真实 `osascript … with administrator privileges` 授权弹窗（直接以 root 跑 `--elevated-write`）；macOS 无 `/proc/self/fd` → 脚本用 perl `open(my $h, "<&=", 9)` dup fd 9 后 `stat($h)`（WSL 验证假设 macOS 自带 `/usr/bin/perl` 行为一致）；`LOG_FD` 固定为 9（bash 3.2 兼容，未用动态 fd 间接）；新代码仍有「预检 → `exec 9>>`」微秒窗口——若被换成**悬空**符号链接，root 会以 `O_CREAT` 在攻击者指定路径新建空的 root 属主文件，随后 fd 复核不过 `exec 9>&-` 丢弃（不写内容、不改权限；同 Linux CR-035 残留）；`dd` 的 `2>&9` 与 `diskutil list` 的 `>&9` 仅静态断言（WSL 无 macOS `diskutil` 与 `/dev/rdiskN`，动态只覆盖 `log_line` 路径，根因相同）；提权子进程的 fd 9 会被 dd/perl/diskutil 子进程继承（同信任域）；非提权父进程（用户自身 uid）写自己日志不校验（非边界）；无 perl 时 fail-closed 丢文件日志（只写 stderr）。

---

## CR-037：Windows「铸简台」自提权按自身路径重开 exe（D952：用户可写目录的 exe 在 UAC 期间被改名替换，点「是」提升的是替换体）（D1064，2026-12-25，D952 遗留收口）

- **类别 / 定级**：CWE-367（TOCTOU）/ CWE-59（路径重开）｜**P2 条件性 / 本地**（需能写工具所在目录的低权进程——同一用户下的低权进程，或工具被放在共享可写目录时的其他用户；受害者在 UAC 框点「是」；实害 = 替换体获管理员权限即本机提权；非管理员会话内未跑真实 UAC，按威胁模型推演）
- **位置**：`scripts/installer/windows/ShuyuanUsbMaker.cs`（HEAD `aa6715e`，旧 3,141 行 / 151,156 B，sha256 `7cfb1b7a1fd126065219d3cab08275252e46d011aac5e02289872aa4de9daff3`）— `Program.Main()` 旧 3114–3134：`if (!IsAdministrator() && !noElevate)`（旧 3114）→ `new ProcessStartInfo(Application.ExecutablePath)`（旧 3118）+ `psi.UseShellExecute = true` + `psi.Verb = "runas"`（旧 3120）+ `extra = classic ? "--classic" : ""` / `--image "…"`（旧 3121–3123）→ `Process.Start(psi)`（旧 3125）；`app.manifest` 恒 `asInvoker`；单文件分发，`scripts/installer/windows/README.md` 使用步骤「将 `shuyuan-usb-maker.exe` 放在安装镜像同目录…双击运行」（用户可写目录）。
- **根因**：ShellExecuteEx 的 `runas` 按**路径字符串**解析可执行文件；`Process.Start(psi)` 返回前 Windows 允许对正在运行的 exe 改名（loader 以 `FILE_SHARE_DELETE` 打开映像），于是「合法进程已启动 → 弹出 UAC 框 → 用户点『是』」这段时间里，能写该目录的低权进程可把运行中的 exe 改名、在原路径放同名替换体——用户确认 UAC 后提升的是替换体。旧代码没有任何句柄锁、哈希或路径校验。
- **动态 PoC（修前，`d1064_verify.ps1` A1–A6：Windows 宿主非管理员；语义模型——与旧代码同形的 `new ProcessStartInfo(自路径){UseShellExecute=true, Arguments="--stage2"}`，模型省去 `runas`，不弹真实 UAC、不跑旧 exe）**：模型 exe `--stage1` 起跑（`IS_ADMIN=0`）→ `[IO.File]::Move` 把**正在运行**的 exe 改名 `shuyuan-usb-maker.original.exe`、`Copy-Item` 把替换体放回原路径（实测路径哈希 == 替换体哈希）→ 放行 → `Process.Start` 按路径重开：**实际执行了替换体**（`repl_marker.txt`：`REPLACEMENT_EXECUTED` / `ARGS=--stage2` / `EXE=…\oldmodel\shuyuan-usb-maker.exe`），原 exe 的 `stage2_ran.txt` 不存在 → A1–A6 全 PASS。
- **CR-037 修复（`ShuyuanUsbMaker.cs` 3,141 → 3,281 行、151,156 → 161,323 B；sha256 `b3a97d74a4f953ae1f95a3ac7787773183a040a844f87f93dd9d1da288b9355f`；diff +147/−7）**：
  - `selfImageLock` + `HashSelfImageLocked`（3068–3093）：`new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read)`（**不共享 Delete/Write**）句柄存入静态字段一直持有到进程退出，同一句柄上算 SHA-256 —— 运行期间（含 UAC 框挂着时）exe 不能改名/写/删。
  - `BuildElevateStartInfo`（3147–3161）：`FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe")`；`UseShellExecute = true`、`Verb = "runas"`、`WindowStyle = Hidden`、`Arguments = "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + Base64(UTF-16LE 固定脚本)`（`Encoding.Unicode`）。
  - `BuildElevateScript`（3100–3143）：脚本仅三处变量——`$src = '<exe 路径>'`（单引号字面量，`'` → `''`）、`$want = '<64 位 hex>'`、`$argB64 = '<Base64(UTF-8 的 --classic/--image 参数)>'`；流程：`[IO.Path]::IsPathRooted($src)` / `$want -notmatch '^[0-9a-f]{64}$'` 预检 → `$root = Join-Path $env:ProgramFiles 'ShuyuanUsbMaker\elev'` → 清旧 `run-*`（只删非重解析点）→ `$dir = run-<guid32>` → `DirectorySecurity` + `SetAccessRuleProtection($true, $false)` + `@('S-1-5-18', 'S-1-5-32-544')` FullControl → `[IO.Directory]::CreateDirectory($dir, $acl)` → `[IO.File]::Copy($src, $dst, $false)` → 副本 SHA-256 `$hex -ne $want` 即 `[IO.Directory]::Delete($dir, $true)` + `throw '快照摘要与源文件不一致，已拒绝启动'` → `ProcessStartInfo`（`$psi.FileName = $dst`、`Arguments = $argLine`、`WorkingDirectory = GetDirectoryName($src)`、`UseShellExecute=$false`）→ `Process.Start($psi)`；catch → `MessageBox`「无法以管理员身份启动：…」+ `exit 1`。
  - `Program.Main()` 自提权块（3242–3274）：`HashSelfImageLocked` 失败 → 弹「无法确认程序自身完整性，已停止以管理员身份启动」`return 1`；`BuildElevateStartInfo`；`File.Exists(psi.FileName)` 否 → 弹「找不到系统自带的 Windows PowerShell，已停止以管理员身份启动…」`return 1`；`Process.Start(psi)`；取消 UAC（1223）仍静默返回 1。
  - 测试钩子 `--elevate-plan <文件> [--elevate-plan-wait <毫秒>]`：`RunElevatePlan`（3165–3189）、解析 3212–3213、分派 3226；走同一构建路径（含自身锁 + 摘要）只写计划文件（`FileName/Arguments/UseShellExecute/Verb/SourceExe/SourceSha256/ScriptBase64`），不弹 UAC。
- **修复后验证（`d1064_verify.ps1`，对重打包后的下载 exe 109,568 B / `930a5ff4…`，非管理员 pwsh 7）：39 PASS / 0 FAIL / 0 SKIP，连跑 2 次一致**：
  - A1–A6 旧模型复现（见上）；B1–B3 静态（git HEAD 源码命中旧形态且无启动器标记；新源码无 `new ProcessStartInfo(Application.ExecutablePath)`，有 `HashSelfImageLocked` / `EncodedCommand` / `SetAccessRuleProtection($true, $false)`）；C1 `--version --silent` → `shuyuan-usb-maker 2.1.1` rc=0，C2 `--check-image --silent` fixture（6,308,352 B）rc=0。
  - D1–D8（真实 exe `--elevate-plan`）：`FileName = C:\WINDOWS\system32\WindowsPowerShell\v1.0\powershell.exe`；`SourceSha256` == 实算（`930a5ff4…`）；`-EncodedCommand` UTF-16LE 解码 == `ScriptBase64`（ScriptLen 2353）；`Verb=runas`、`UseShellExecute=True`；脚本 11 条必含片段全中、`$psi.FileName = ` 仅 1 处；`--classic --image "C:\fake dir\my "img" file.img"` 经 `$argB64` 还原为 `--classic --image "C:\fake dir\my img file.img"`；exe 路径含 `'`（`o'brien\`）→ `$src` 写成 `o''brien`、脚本不含未转义 `o'brien`。
  - E（真 Windows PowerShell 5.1 跑**解码出的脚本**；仅把 `$env:ProgramFiles` 换成测试根、SID 列表加当前用户、MessageBox 换成写 stderr 文件）：**E1** dummy 目标——快照落 `<testroot>\ShuyuanUsbMaker\elev\run-<32hex>\shuyuan-usb-maker.exe`、argv 原样（`ARGV=4`、`ARG3=a b`）、快照 sha == dummy sha、**ACL：目录 `AreAccessRulesProtected=True`，SIDs 恰 {S-1-5-18, S-1-5-32-544, 当前用户}，无 Users/Everyone**，文件同 3 SID；**E2** `run-OLDSTALE` 被清、junction `run-LINKSTALE` 被跳过且目标 `keep.txt` 完好；**E3** 源文件追加 1 字节（摘要不符）→ rc=1、`ELEV_FAIL: 快照摘要与源文件不一致，已拒绝启动`、未启动、`run-*` 残留 0；**E4** `$want` 非 hex → `摘要格式不正确` rc=1；**E5** `$src` 相对路径 → `源路径不是绝对路径` rc=1；**E6** 真 exe 作 `$src` 过启动器 → 快照副本实际运行，`SourceExe` == 快照路径、`SourceSha256` == 新 exe sha。
  - F1–F6 自身锁：`--elevate-plan <f> --elevate-plan-wait 7000` 期间 `[IO.File]::Move` 改名被拒（`The process cannot access the file because it is being used by another process.`）、`ReadWrite` 打开被拒、`[IO.File]::Delete` 被拒；进程退出（rc=0）后同一 exe 改名成功（对照）。
- **重打包（十四）**：`build-exe.ps1 -OutDir downloads\usb-maker` → `downloads/usb-maker/shuyuan-usb-maker.exe` 102,912 B → **109,568 B**，sha256 `7c93d1d8…` → `930a5ff4bee6f1c5ba9ba6d84464d0f241a040fb071b3fbfb3f516f061c7ed23`（`.sha256` 同步：`930a5ff4…`）；`release/installer/windows/` 的 exe + `.sha256` 同步为同一字节（`Get-FileHash` 一致）；版本号仍 **v2.1.1**；Linux tar.gz、macOS zip、OpenHarmony HAP 未重建。
- **去重 / 未清旧账**：旧账 D952（Windows `Program.Main()` 按 `Application.ExecutablePath` + `runas` 自提权）由本轮 CR-037 收口。未清：D1010、D929-2、D870 其余项（Windows 日志收集器 `File.Copy` 解引用、`patch-3a6000-flash-tool.py` 符号链接、验收镜像 root 自动批准 `apr_*`、百工 `ReadFile` 中间目录符号链接绕过）、CR-035 残留（Linux 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`）、D1060 边界（macOS 同 uid 点【准】前换 `.app`）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）。
- **边界 / 残留**：**非管理员会话，未真的走 UAC 同意框、也未以管理员实跑新提权链**（真实 `Verb=runas` 弹框无法在非交互会话点「是」）；旧版复现是语义模型（同形 `ProcessStartInfo(自身路径)`，省 `runas`），不是旧 exe 真提权；E 组脚本在测试根上验证（`$env:ProgramFiles` 重定向 + 放行当前用户 SID + MessageBox 换写文件），`%ProgramFiles%\ShuyuanUsbMaker\elev\` 的真实创建与真 ACL 仅在真管理员环境发生；**残留边界**：同一用户下的低权进程若在「进程启动 → `HashSelfImageLocked` 打开句柄」的极短窗口里换掉 exe，父进程会哈希到替换体并验证通过（与 macOS CR-033 / Linux CR-034 的「同 uid 点【准】前换文件」边界同源；需代码签名 / 特权 helper，P2 预留）；启动前换 exe 属「运行了假文件」不在本漏洞范围；UAC 框程序名显示 Windows PowerShell（不是「枢元启动盘制作」）；提权后子进程 `Application.ExecutablePath` 指向快照副本（`%ProgramFiles%\ShuyuanUsbMaker\elev\run-*\shuyuan-usb-maker.exe`），`--classic` 表单的 `shuyuan-usb-maker.log` 随之写进快照目录，`FindDefaultImage` 靠 `WorkingDirectory`（原 exe 目录）+ `Downloads` 兜底仍能找到镜像；旧 `run-*` 在下次提权时清（运行中实例的目录删不动就跳过）。

---

## CR-038：百工 `ReadFile` 只防最终组件 `O_NOFOLLOW`，中间目录符号链接绕过 `/data/shuyuan/baigong/` 前缀（+ 夹具/日志 root `fopen("w")` 跟随符号链接覆写/截断任意文件）（D1065，2026-12-25，D870 第 4 项收口）

- **类别 / 定级**：CWE-59（符号链接跟随）/ CWE-367（TOCTOU 窗口：开机抢建目录）｜**P1 条件性 / 本地（中高）**——前置 = system(1000) 或能写 `/data/shuyuan` 的进程在百工（root，boot `once`）拉起前抢建 `/data/shuyuan/baigong` 目录或在其内预放符号链接（设备 init `shuyuan_token_init.cfg` 把 `/data/shuyuan` 建为 `0775 system:system`）；实害 = ① 百工以 root 读任意可读文件（结合 D864 已确认的 `file.read` label 由调用方自报：label=0 的“公开文件”直接 ALLOW、不需审批，审批门被绕过）；② `EnsureFixtures` 以固定内容（`shuyuan public fixture\n` / `shuyuan private fixture: 7f9c2a1d\n`）覆写/截断任意可写文件，`result.log` 的 `fopen("w")` 可截断任意可写文件（均会 `chmod 0644`）。实际可利用性受 SELinux 域与目标文件可写性限制；本轮仅在 WSL 主机模型上验证，未在真机 enforcing 下验证。
- **位置**：`src/foundation/shuyuan/tools/shuyuan_baigong/main.cpp`（HEAD `79931cd`，旧 641 行 / 28,854 B，sha256 `90b957f5e256fdc114cb6e69199f8e2da9052ccc5449f2cfaa3f94f11fd5a674`）：
  - `ReadFile` 旧 186–216 行：`if (path.rfind("/data/shuyuan/baigong/", 0) != 0 || path.find("..") != std::string::npos) return false;`（旧 190）→ `open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)`（旧 193）→ `fstat` 普通文件 + ≤64 KiB → 读。`O_NOFOLLOW` 只约束路径**最后一个组件**，中间目录是符号链接时照常跟随（如 `/data/shuyuan/baigong/linkdir/secret.txt`，`linkdir -> /tmp/...`）。
  - `EnsureFixtures` 旧 163–184：`mkdir("/data/shuyuan", 0755)` / `mkdir(kBaigongDir, 0755)` 只容忍 `EEXIST`，不校验属主/权限；夹具 `std::fopen(pair.first, "w")`（旧 175）按字符串路径打开 → 跟随符号链接、截断目标；`chmod(pair.first, 0644)`（旧 181）同样跟随。
  - `RunProbe` 旧 287–291：`(void)mkdir("/data/shuyuan", 0755); (void)mkdir(kBaigongDir, 0755); g_log = std::fopen(kResultLog, "w");`（旧 291）——同样是 root 按路径 `fopen("w")`。
  - 设备口径：`src/foundation/shuyuan/init/shuyuan_token_init.cfg` `"mkdir /data/shuyuan 0775 system system"`（`/data/shuyuan` 属 system(1000)、组可写 0775）；`shuyuan_baigong.cfg` root/once/boot 拉起百工；`ReadFile` 的 prefix 与 `..` 检查挡不住 system(1000) 预建的目录/链接。
- **动态 PoC（修前，`d1065_verify.sh`：WSL Ubuntu 22.04 root + g++ 11.4；旧模型从 `git show HEAD:…/main.cpp` 抽出 `EnsureFixtures`–`ReadFile` 同一段函数文本编译，新模型从工作树 `main.cpp` 抽出同一段函数文本编译，`-std=c++17 -Wall -Wextra -Werror`）**：
  - 设备口径铺底：`/data/shuyuan` 建为 `1000:1000 0775`；`baigong` 由 “system(1000)” 抢建为 `1000:1000 0775`。
  - **A1** 旧 `ReadFile("/data/shuyuan/baigong/linkdir/secret.txt")`（`linkdir -> outside`，`outside/secret.txt` 内容 `OUTSIDE_SECRET_42`）→ `read=1 bytes=17 content=OUTSIDE_SECRET_42`（前缀检查通过、最终组件是普通文件、中间目录符号链接被跟随）。
  - **A2** 旧 `ReadFile("…/baigong/direct.txt")`（最终组件就是符号链接）→ `read=0`（对照：旧版只挡最终组件）。
  - **A3** 旧 `ReadFile("…/baigong/../baigong/linkdir/secret.txt")` → `read=0`（`..` 检查有效，对照）。
  - **A4** 旧 `EnsureFixtures()`，`baigong/public.txt -> victim`（root 属主 0644，内容 `VICTIM-ORIGINAL-DATA-1234567890`）→ `ensure=1`，victim 被覆写为 `shuyuan public fixture`（`fopen("w")` 截断 + `chmod 0644` 跟随）。
  - **A5** 旧 `RunProbe` 的 `fopen(kResultLog, "w")` 形态，`baigong/result.log -> victim2`（root 属主 0644）→ `log=1`，victim2 被截断写成 `probe-log`。
- **CR-038 修复（`main.cpp` 641 → 772 行、28,854 → 32,751 B；sha256 `c8b17be9408d426e5626a6539ebc1897a83bb87cc06ddce9ebe58f5243896aa5`；diff +151/−20）**：读取与写入一律改为 **dirfd 锚定 + openat 逐级 `O_NOFOLLOW`**，不再把字符串路径交给 `open()`/`fopen()`：
  - 常量：新增 `kBaigongParent = "/data/shuyuan"`、`kBaigongLeaf = "baigong"`、`kResultLogLeaf = "result.log"`；删 `kResultLog`（全路径）。
  - `OpenBaigongDir(bool create)`（173–200）：`open("/data/shuyuan", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)` → `fstat` 必须是目录（`/data/shuyuan` 按设备 init 口径属 system(1000) 0775，**不**要求 root 属主，否则真机探针全灭）→ `create` 时 `mkdirat(parent, "baigong", 0755)`（`EEXIST` 容忍）→ `openat(parent, "baigong", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)` → `fstat` 要求 `S_ISDIR && st.st_uid == 0 && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0`，不符 `close` 返回 −1（fail-closed）。
  - `OpenBaigongFileForWrite(dirfd, leaf)`（202–215）：`openat(dirfd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0644)` → `fstat` 只认 `S_ISREG && st.st_uid == 0` → `fchmod(fd, 0644)`。
  - `WriteAll`（217–231，`EINTR` 续写）、`WriteFixture`（233–242）、`EnsureFixtures`（244–259）：`mkdir(kBaigongParent)` → `OpenBaigongDir(true)` → `WriteFixture(dirfd, "public.txt" …)` + `WriteFixture(dirfd, "private.txt" …)`；夹具文件不再 `fopen("w")`/`chmod(path)`。
  - `OpenResultLog()`（261–276）：`OpenBaigongDir(true)` → `OpenBaigongFileForWrite(dirfd, kResultLogLeaf)` → `::fdopen(fd, "w")` 存入 `g_log`；`RunProbe` 422 行改调 `OpenResultLog();`（删掉旧 290–291 的 `mkdir(kBaigongDir)` + `g_log = std::fopen(kResultLog, "w")`）。
  - `ReadFile`（278–348）：`root = kBaigongDir + "/"` 前缀校验 + `path.find("..")` + `path.find('\0')` → `OpenBaigongDir(false)` → 余下部分按 `/` 逐段：空段 / `.` / `..` / 结尾 `/` 一律拒；中间段 `openat(dir, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)` + `fstat`（目录、root 属主、组/其他不可写）；末级 `openat(dir, rest, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)` + `fstat` 只认 root 属主普通文件（`O_NONBLOCK` 防目录里被放 FIFO 时 `open` 挂死）；`read` 循环 `EINTR` 续读；`ReadFile` 不再出现 `open(path.c_str())`。
  - 头部注释同步：`文件读取限制在 /data/shuyuan/baigong/ 下：dirfd 锚定、逐级 openat O_NOFOLLOW（CR-038）、普通文件、<=64 KiB`。
- **修复后验证（`d1065_verify.sh`）：26 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致**：
  - **S1–S5 静态**：旧源码 `std::fopen`×2 + `open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)`×1；新源码 `std::fopen`×0、`open(path.c_str()`×0、`= openat(`×4、`O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW`×3、`O_NOFOLLOW | O_NONBLOCK`×1、`st_uid != 0`×4；模型里末级 openat 行与源码一致。
  - **B1** 设备口径（`/data/shuyuan` 1000:1000 0775）：新 `ensure=1`，`baigong` 属主/权限 `0:0 755`，public `bytes=23` / private `bytes=34` 读取正常；**B2** root 建的 `sub/nested.txt` 仍可读（保留嵌套语义，`read=1 bytes=9 content=nested-ok`）；**B3** root 属主 0755 的 `baigong` 内被植入 `linkdir -> outside`：新 `read=0`、旧仍 `read=1 … OUTSIDE_SECRET_42`（拦截来自新代码，非状态差异）；**B4** system(1000) 抢建 `baigong`（1000:1000 0775）+ 中间链接：新 `read=0`、旧 `read=1`；**B5** 同目录 `public.txt -> victim`：新 `ensure=0`、victim 原样（`VICTIM-ORIGINAL-DATA-1234567890`）；**B6** `baigong` 自身是符号链接 → 新 `ensure=0`/`read=0`，目标目录 0 文件；**B7** `baigong` root 属主但 0775（组可写）→ `ensure=0`/`read=0`；**B8** 合法目录末级符号链接 → `read=0`；**B9** `..` / 空名（`baigong/`）/ `baigong//etc/passwd` / `baigong/./public.txt` / `sub//nested.txt` 全 `read=0`；**B10** `mkfifo baigong/fifo.txt` → `timeout 5` 内 `read=0`、rc=0 不阻塞；**B11** 嵌套中间符号链接（`sub2/x -> outside`）→ `read=0`；**B12** 非 root 属主文件（chown 1000）与非 root 属主中间目录 `sub3` → `read=0`；**B13** `result.log -> victim2`：新 `log=0`、victim2 原样；`rm` 链接后 `log=1`、`result.log` 内容 `probe-log`、`0 644`；**B14** 前缀外 `/etc/passwd` → `read=0`；**B15** `/data/shuyuan` 被换成符号链接 → `read=0`/`ensure=0`（`O_NOFOLLOW` 挡住父目录）；**B16** 清掉攻击者目录后重新 `ensure=1` 且 `public.txt` 读取恢复。
- **去重 / 未清旧账**：旧账 **D870 第 4 项**（百工 `ReadFile` 中间目录符号链接绕过，2026-12-20 静态 + `deep4_baigong_path.cpp` 单点 PoC）由本轮 CR-038 收口，并把同文件两处 root `fopen("w")`（`EnsureFixtures`、`result.log`）一并改 dirfd。仍未清：D870 其余项（Windows 日志收集器 `File.Copy` 解引用、`scripts/loongarch/patch-3a6000-flash-tool.py` 符号链接、验收镜像 root 自动批准任意 `apr_*`）、CR-035 残留（Linux 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`）、D1060 边界（macOS 同 uid 点【准】前换 `.app`）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）；以及 D864「`file.read` label 由调用方自报」本身（本轮只在影响面里引用，未修）。
- **边界 / 残留**：① WSL 主机模型验证（从真实 `main.cpp` 抽出同一段函数文本编译，`-std=c++17 -Wall -Wextra -Werror`），**未在 OHOS/OpenHarmony 工具链（GN/ninja）下编译、未上 QEMU、未上真机**；② 未验证 SELinux 域策略：百工（root 域）对 `/data/shuyuan/baigong` 的 `openat`/`mkdirat`/`fstat` 是否触发新 AVC 未测，若设备策略原本按路径名放行应一致，但未证；③ `/data/shuyuan` 按设备 init 仍为 `0775 system:system` → system(1000) 仍可**替换/删除/重命名** `baigong` 目录（新代码对此 fail-closed：拒绝读取、`ensure` 失败，但 DoS 面仍在；根治需把父目录收归 root 或换专属目录，本轮不改 init/镜像）；④ `OpenBaigongDir(true)` 在 `baigong` 不存在且调用方非 root 时理论上可被低权进程抢先创建目录（随后 root 的属主校验会拒）；⑤ 未把 `--probe` 的其它断言重跑（无 OHOS 运行环境），`main.cpp` 其余逻辑未动；⑥ 文件名 `result.log` / 夹具名仍为固定名，同目录下若已有 root 属主普通文件则 `O_TRUNC` 属预期语义（目录本身不可被非 root 写入）。

---

## CR-039：Windows 日志收集器 `collect-install-log.ps1` 计划后 `File.Copy` 按路径解引用（`Get-ReportPlan` 后换 NTFS junction → 目录外文件进 `install-logs/` 并可 `-Upload`）（D1066，2026-12-25，D870 第 6 项收口）

- **类别 / 定级**：CWE-59（链接跟随）/ CWE-367（TOCTOU）｜**P2 条件性 / 本地（中低）**——前置 = 计划完成后、复制开始前有本机另一进程把已通过检查的目录换成 junction（同用户低权进程即可改 `%TEMP%` 下的解压目录；可写介质方也可改 U 盘上的报告目录）；实害 = 把收集者有权读取的目录外文件以普通文件形式复制进 `install-logs/<id>/`，`-Upload` 时随报告提交/上传；收集器本身不提权（文档建议管理员 PowerShell 运行，故可能是管理员权限的读取与回传）。
- **位置**：`scripts/installer/windows/collect-install-log.ps1`（HEAD `d5769b0`，旧 477 行 / 21,577 B，sha256 `e3f7b5170c4b6ea1411a5a12edf96a0b2528f0c916fbd2eccf6eb332b4d66170`）：
  - `Get-ReportPlan`（旧 201–235）：扫描时用 `Test-ReparsePoint` 拒 junction/符号链接、`SyFileLinkCount.GetLinkCount` 拒硬链接、198 成员 / 20 MiB 上限，但计划只保存 `FileInfo` 路径。
  - 复制循环旧 407–413（关键行旧 412）：`[System.IO.File]::Copy($f.FullName, $outFile, $true)` 按字符串路径重新打开 → 计划到复制之间把任何已检查目录换成 junction 即被解引用；复制后 `Get-ReportBytes`（旧 243–268）与 `Test-ReportComplete`（旧 270–285）检查的是 staging 中已是普通文件的结果，看不到来源替换。
- **动态 PoC（修前，`d1066_poc.ps1` + `d1066_watcher.ps1`，Windows 宿主 pwsh 7.6.4、非管理员；真 NTFS junction）**：
  - 报告 `rep-001`：四件套（`meta.txt` 500 KB / `install.log` 3 MB / `dmesg.txt` 500 KB / `probe.txt` 500 KB）+ `p001.dat`…`p100.dat`（各 150 KB）+ `zzz\a.txt` = `INSIDE-REPORT-OK`（`zzz` 按字母序最后被复制）；`outside\a.txt` = `OUTSIDE_SECRET_D1066`。
  - watcher 轮询 `$dest\.staging-*`，staging 一出现即 `Directory.Move(zzz, zzzReal)` + `New-Item -ItemType Junction -Path zzz -Target outside`。
  - **TRY 1 即中**：collector `rc=0`、watcher `rc=0`、输出 `[ok] collected: install-logs\rep-001`；`install-logs\rep-001\zzz\a.txt` = `OUTSIDE_SECRET_D1066`（`leaked=OUTSIDE_SECRET_D1066`），源 `rep-001\zzz` 变为 `LinkType=Junction, Target=…\try1\outside`。
- **CR-039 修复（477 → 643 行、21,577 → 28,826 B；sha256 `5a031897e7c6ae0c7551c277b1f400ba6760b2663c6618c233af34e7a82a5576`；diff +167/−1）**：复制改为**句柄绑定 + 同一句柄复核最终路径**，不再把字符串路径交给 `File.Copy`：
  - 新增 C#（C#5 兼容，PS 5.1 + pwsh 7 均可编译）类 `SySafeCopy`（145 行 `if (-not ("SySafeCopy" -as [type])) { Add-Type … }`）：P/Invoke `CreateFileW`、`GetFileInformationByHandle`（自带 `BY_HANDLE_FILE_INFORMATION`）、`GetFinalPathNameByHandleW`、`GetLongPathNameW`；`StripPrefix` 去 `\\?\` / `\\?\UNC\`；`LongFullPath` = `Path.GetFullPath` + `GetLongPathNameW`（处理 `$env:TEMP` 为 `YANGME~1` 短路径时的比较）。
  - `CopyRegularFile(string srcPath, string dstPath, string expectedPath, long maxBytes)`（214–291）：`CreateFileW(srcPath, GENERIC_READ 0x80000000, FILE_SHARE_READ 1, OPEN_EXISTING 3, FILE_FLAG_OPEN_REPARSE_POINT 0x00200000 | FILE_FLAG_SEQUENTIAL_SCAN 0x08000000)` 打开 → `GetFileInformationByHandle` 拒 `ATTR_REPARSE 0x0400` / `ATTR_DIRECTORY 0x0010` / `NumberOfLinks != 1`（`source has multiple links`）→ `GetFinalPathNameByHandleW`（首调 1024 buffer，不足按返回长度重调；0 抛 Win32Exception）→ `StripPrefix(got)` 与 `LongFullPath(expectedPath)` `OrdinalIgnoreCase` 不等抛 `source path resolved elsewhere: <got>` → 句柄大小 `0 <= size <= maxBytes`（否则 `source size out of bounds`）→ 以同一句柄 `FileStream(h, Read, 65536)` 循环读、写到 `FileStream(dstPath, FileMode.CreateNew, Write, Share.None, 65536, SequentialScan)`（每轮 `total > maxBytes` 抛 `source grew beyond size limit`）→ `wr.Flush(true)`，返回实际字节数。
  - 复制循环（新 566–580）替换旧 407–413：`$copiedBytes = [int64]0`、`$maxReportBytes = [int64](20 * 1024 * 1024)`；每个文件 `$remain = $maxReportBytes - $copiedBytes`、`$remain -lt 0` 即 throw、`$copiedBytes += [int64][SySafeCopy]::CopyRegularFile($f.FullName, $outFile, $f.FullName, $remain)`；保留 `$rel` / `$outFile` / `$outDir` / `CreateDirectory`；注释标明 CR-039。`Get-ReportPlan`、`Get-ReportBytes`、`Test-ReportComplete`、`Test-ReparsePointInPath`、`SyFileLinkCount` 等未改。
  - 行为：任一文件被换（reparse/硬链接/路径漂移/超限）整份报告在复制阶段 `[warn] report <id> skipped during copy: …` 并跳过，不落半成品；全部跳过时按原有口径输出 `没有收集到任何有效报告包…` 并 `rc=1`。
- **修复后验证（`d1066_verify.ps1`：12 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；原生 Windows pwsh 7.6.4 + Windows PowerShell 5.1）**：
  - **S1–S5 静态**：旧源码 `[System.IO.File]::Copy($f.FullName, $outFile, $true)`×1；新源码该行×0，含 `public static class SySafeCopy`、`[SySafeCopy]::CopyRegularFile($f.FullName, $outFile, $f.FullName, $remain)`、`GetFinalPathNameByHandleW`、`FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000`、`FileMode.CreateNew`、`GetLongPathNameW`、`ATTR_REPARSE`、`info.NumberOfLinks != 1`、`source size out of bounds`、`source path resolved elsewhere`、`$maxReportBytes = [int64](20 * 1024 * 1024)`、`$remain = $maxReportBytes - $copiedBytes`。
  - **A1** 旧版同竞态：`rc=0 watcher_rc=0 leaked=OUTSIDE_SECRET_D1066`（REPRODUCED）。
  - **B1/B2** 新版同竞态两次：`watcher_rc=0 rc=1 leaked=[]`，无 `dest\rep-001`，日志 `[warn] report rep-001 skipped during copy: Exception calling "CopyRegularFile" with "4" argument(s): "source path resolved elsewhere: C:\Users\yangmengke\AppData\Local\Temp\d1066_verify\B1\outside\a.txt"`。
  - **C1** 新版正常路径（小型报告 + `sub\nested.txt`）：`rc=0`、`nested=nested-ok`、`collected.json` 在；**C2** 源内硬链接仍被拒 `rc=1`、输出含 `hardlink`；**C3** `-FromPath` 为 junction 仍拒 `rc=1`；**C4** Windows PowerShell 5.1 正常路径 `rc=0`、`nested ok`。
- **去重 / 未清旧账**：旧账 **D870 第 6 项**（Windows 日志收集器 `File.Copy` 解引用，2026-12-20 静态列出）由本轮 CR-039 收口。未清：D870 其余项（`scripts/loongarch/patch-3a6000-flash-tool.py` 符号链接跟随 + 备份名可预测、验收镜像 root 自动批准任意 `apr_*`）、CR-035 残留（Linux 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`）、D1060 边界（macOS 同 uid 点【准】前换 `.app`）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① 本机非管理员、无文件符号链接创建权限，竞态只用**目录 NTFS junction**；「最终组件被换成 file symlink」路径未动态复现，由静态 S4 的 `ATTR_REPARSE` 句柄属性检查覆盖（未在真机跑）；② 未实测 `-Upload` 之后的上传链路（`upload-install-log.sh` → 接收端 / git 提交）；③ 未在管理员会话、真实 U 盘卷（FAT32/exFAT）上复测；④ `FileMode.CreateNew` 在 staging 目标已存在时会抛错（staging 为新建 `.staging-<guid32>`，正常不触发）；⑤ 竞态里 `Directory.CreateDirectory((Join-Path $staging $rel))` 先建的是 staging 内真目录，后续 `CopyRegularFile` 以 `$f.FullName` 为 `expectedPath` 复核被拒，未扩大到写入侧。

---

## CR-040：`patch-3a6000-flash-tool.py` 按路径跟随符号链接 + 备份名可预测（预置 `flash.sh.bak.shuyuan.<秒级时间戳>` 链接 → `copy2` 覆盖目录外文件；`flash.sh` / `flash_tool` 为链接时读穿写穿）（D1067，2026-12-25，D870 第 7 项收口）

- **类别 / 定级**：CWE-59（符号链接跟随）/ CWE-377（可预测临时文件名）｜**P2 条件性 / 本地（中低）**——前置 = 以 root（或开发机当前用户）运行修补脚本的 `vendor/.../flash_tool` 目录可被另一方写入或预置符号链接（例如解压来的不可信源码树 / 共享构建缓存），且补丁能命中（`flash.sh` 内容是攻击者可控的合法 shell 脚本）；实害 = 预置 `flash.sh.bak.shuyuan.<秒级时间戳>` 链接被 `shutil.copy2` 跟随，把攻击者可控的 `flash.sh` 内容（含 mode）写到任意可写路径（root 运行时即 root 文件覆盖，可指向 `/etc/profile.d/*.sh` 一类被 root 执行的位置）；`flash.sh` 自身、`flash_tool` 目录为符号链接时读/写穿到目录外文件。
- **位置**：`scripts/loongarch/patch-3a6000-flash-tool.py`（HEAD `679eb85`，旧 149 行 / 6,438 B，sha256 `98b1908f657d70e90b24ec10933faf50400517be8ef2a13158ab1431859fafa5`）：
  - 旧 107：`if not target.is_file():`（跟随符号链接）；旧 111：`original = target.read_text(encoding="utf-8")`。
  - 旧 138–141：`stamp = time.strftime("%Y%m%d-%H%M%S")`；`backup = target.with_name(f"flash.sh.bak.shuyuan.{stamp}")`；`shutil.copy2(target, backup)`（按路径重开、覆盖已有文件、跟随预置符号链接并 `copystat` mode）；`target.write_text(patched, encoding="utf-8")`（跟随末级链接、就地截断）。
  - `--dry-run` 分支（旧 128–136）同样经 `read_text` 跟随链接读取。
- **动态 PoC（`d1067_verify.py`，WSL Ubuntu 22.04 root，真符号链接；旧脚本 = `git show HEAD:` 副本 `d1067_old_patch.py`，新脚本 = 工作树文件；夹具为含 5 处 `OLD_*` 片段各 1 次、带攻击者可控注释载荷的 `flash.sh`）**：
  - **A1** `flash_tool` 内预置 `flash.sh.bak.shuyuan.<前后 ± 时间窗>` → `victim`（0644，`VICTIM-ORIGINAL-DATA-D1067`）：旧脚本 `rc=0`，victim 被 `copy2` 覆写为 `flash.sh` 原字节、mode 由 0644 变 `0750`（`copystat` 跟随后 chmod）。
  - **A2** `flash.sh -> outside_flash.sh`（目录外，0644）：旧 `rc=0`，`write_text` 写穿，目录外文件被改成 patched 字节、符号链接保留。
  - **A3** `flash_tool -> outside_tool`（目录符号链接）：旧 `rc=0`，目录外目录里的 `flash.sh` 被修补。
  - **A4** 正常路径基线：旧 `rc=0`，备份名 `flash.sh.bak.shuyuan.20261225-142337`（秒级、可预测），mode 0o750 保留。
- **CR-040 修复（149 → 317 行、6,438 → 13,561 B；sha256 `1e7ad81b8ae6620f57123fe241679f11a4f8ffa4aca800f953cd97b20633ea57`；diff +209/−40）**：改为 **dirfd 逐级 `O_NOFOLLOW` 打开 + 独占备份 + 同目录独占临时文件 + `os.replace` 原子替换**：
  - `open_target_dir(root)`：`os.open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)`（`root` 是调用方给的信任锚点）→ 对 `PATH_PARTS = ("vendor","loongson","ls3a5000","tools","flash_tool")` 逐级 `os.open(comp, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW, dir_fd=cur)` → 返回 `flash_tool` 的 dirfd；任一级缺失/非目录/为符号链接抛 `OSError`（`ENOENT`/`ENOTDIR`/`ELOOP`）。
  - `read_regular_file(dir_fd, "flash.sh")`：`os.open(name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, dir_fd=dir_fd)` → `os.fstat` 只认 `S_ISREG`（FIFO 不挂死）→ 1 MiB 分块读完；返回 `(raw, st)`；`raw.decode("utf-8")` 后做 `\r\n`/`\r` → `\n` 归一（保持旧 `read_text` 通用换行语义）。
  - `create_exclusive(dir_fd, prefix, suffix, attempts=16)`：`os.open(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600, dir_fd=dir_fd)`，名字 = 前缀 + `secrets.token_hex(6)`（12 hex）+ 后缀；`FileExistsError` 重试，16 次失败抛 `EEXIST`。
  - 备份：`flash.sh.bak.shuyuan.<YYYYMMDD-HHMMSS>.<12hex>` 独占创建，写 `raw`（同一 dirfd 读到的原字节）→ `os.fchmod(bfd, mode)` → `os.fsync(bfd)`；失败清理半成品并 `rc=1`，此时目标未改。
  - 写回：同目录独占临时文件 `.flash.sh.shuyuan-<12hex>.tmp` 写 `patched.encode("utf-8")` → `fchmod` → `fsync`；再 `os.stat(TARGET_NAME, dir_fd=dir_fd, follow_symlinks=False)` 复核 `S_ISREG` 且 `(st_dev, st_ino) == ident`（否则删临时文件、`[FAIL] 目标在修补期间被替换或变化，未写回`、`rc=1`）；通过后 `os.replace(tmp_name, TARGET_NAME, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)`（只换目录项，不解引用末级链接）+ `fsync_dir(dir_fd)`。
  - 错误面：符号链接（路径组件或 `flash.sh` 自身）→ `[FAIL] 路径含符号链接或不是目录（拒绝跟随）` / `[FAIL] 目标路径是符号链接（拒绝跟随）` `rc=1`；非普通文件 → `[FAIL] … 不是普通文件（拒绝修补）` `rc=1`；缺 `O_NOFOLLOW` 等标志的平台 → `rc=1` 拒绝运行。
  - 移除 `shutil` / `Path` / `is_file` / `read_text` / `write_text`；D684 的 `missing_patches` 五处最终形态校验与「含 `SENTINEL` 但补丁不完整 → `[FAIL]` `rc=1`」逻辑原样保留。
- **修复后验证（`d1067_verify.py`：15 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致）**：
  - **S1–S3 静态**：旧 `target.is_file()`×1 / `target.read_text(`×1 / `shutil.copy2(target, backup)`×1 / `target.write_text(patched`×1 且无 `O_NOFOLLOW`；新代码区（去 docstring/注释）无 `shutil` / `copy2` / `.read_text(` / `.write_text(` / `.is_file(`，含 `os.O_NOFOLLOW`×3、`os.O_DIRECTORY`×2、`os.O_EXCL`、`os.O_CREAT`、`src_dir_fd=dir_fd`、`dst_dir_fd=dir_fd`、`os.replace(tmp_name, TARGET_NAME`、`os.fstat(`、`os.fchmod(`×2、`os.fsync(`×2、`secrets.token_hex`、`dir_fd=cur`；`follow_symlinks=False`、`(cur.st_dev, cur.st_ino) != ident`、两处 `stat.S_ISREG`。
  - **B1** 新版同 A1（预置 `flash.sh.bak.shuyuan.<stamp>` 符号链接 → victim）：`rc=0`、victim 原样（0644、`VICTIM-ORIGINAL-DATA-D1067`）、新备份为正规文件 `flash.sh.bak.shuyuan.<stamp>.<12hex>`（0o750、原字节）、目标 patched（0o750）、无 `.tmp` 残留。
  - **B2** `flash.sh` 为符号链接：`rc=1`、stderr 含 `符号链接`、目录外文件原样、目录内零备份零临时文件；**B3** `flash_tool` 为目录符号链接：`rc=1`、stderr 含 `符号链接`、目录外只剩 `flash.sh` 原样。
  - **B4** 正常路径：`rc=0`、备份/替换/mode 0o750 保留 → 二跑 `[SKIP]` 且不新增备份 → 新夹具 `--dry-run` `rc=0`、diff 含 `+REQUIRED_TOOLS=`/`partprobe`、目录仅 `flash.sh`。
  - **B5** `flash.sh` 为 FIFO：`rc=1`、stderr 含 `不是普通文件`、8 s 超时内返回不挂死；**B6** 含 `SENTINEL` 但补丁不完整：`rc=1`、`补丁不完整`、零写入；**B7** root 不存在 / 中间组件缺失：`rc=1`、`找不到`；**B8** 预置同名单秒 `flash.sh.bak.shuyuan.<stamp>` 普通文件不被覆盖，新备份另取随机名。
- **去重 / 未清旧账**：旧账 **D870 第 7 项**（`patch-3a6000-flash-tool.py` 符号链接跟随、备份名可预测，2026-12-24 静态列出）由本轮 CR-040 收口（D870 七项中最后一项；第 2 项残留 CR-035 仍记）。未清：验收镜像 root 自动批准任意 `apr_*`（`tools/shuyuan_status/cross_owner_probe.cpp:392-422` + `tools/shuyuan_approver/etc/init/shuyuan_approver_delay.sh`，高·条件性·仅验收镜像）、验收镜像 root 脚本/工具 `fopen` 跟随 `/data/local/tmp/*.log`、`/data/shuyuan_v2_approver.log` 等、CR-035 残留（Linux 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`）、D1060 边界（macOS 同 uid 点【准】前换 `.app`）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root 动态验证（Python 3.10，真符号链接），**未在 3A6000 真机 / OH 构建树实际运行、未真正刷盘**；② `root` 参数是调用方给的信任锚点，`/root/oh` 本身是符号链接时仍能打开（`root` 以下逐级 `O_NOFOLLOW`）；③ `os.replace` 原子换目录项 → 目标 inode 变化，原 `write_text` 的「就地截断保留 inode/硬链接」语义不再（若有人硬链接 `flash.sh`，替换后旧链接仍指向旧内容）；④ 未测 NFS/FUSE 上 `O_NOFOLLOW` / `dir_fd` / `fsync(dir)` 语义；⑤ 未测两进程并发修补同一文件（`os.replace` 原子、不会写半截，后写者覆盖前者）；⑥ 夹具含攻击者可控注释载荷但未执行 `flash.sh`（脚本本身仍只改脚本不碰磁盘）。

---

## CR-041：Linux「铸简台」root 侧文件日志的 CR-035 残留——预检 `stat` → `exec 9>>` 之间换悬空符号链接让 root 以 `O_CREAT` 新建任意路径空文件 + 日志 fd 9 无 `O_CLOEXEC` 被所有子进程继承（收口 CR-035 残留）

- **类别 / 定级**：CWE-59（符号链接跟随）/ CWE-367（TOCTOU）/ CWE-668（资源暴露给错误域）｜**P2 条件性 / 本地（中低）**——前置同 CR-035：管理员经「铸简台」GUI 触发 `pkexec`（`PKEXEC_UID=调用者 uid`），同 uid 本地进程有短暂窗口；实害 = ① root 以 `O_CREAT` 在攻击者指定路径新建一个 **0 字节、root:root、0644** 的空文件（不写内容、不 chmod，随后即因属主复核不过关闭丢弃）；空文件本身可被利用（如 `/etc/nologin` 存在即拒非 root 登录 → 本地 DoS；或空配置/标记文件）；② 打开后的日志文件 fd 9 无 `O_CLOEXEC`，被 root 侧所有子进程（`python3` 校验器、`sha256sum`、`lsblk`、`dd`…）继承（同信任域，防御纵深/句柄卫生，未证到独立提权）。两条都是 CR-035（D1062）修复时在「边界」里自记的残留，本轮收口。
- **位置**：`scripts/installer/linux/shuyuan-usb-maker.sh`（HEAD `9da036c`，旧 1354 行 / 63,649 B，sha256 `72713b59e84d38fd667ef9e0f6231d31d72d9834c0cabb0dff5bb5e7c6234f8b`）。
  - 旧 91：`if [[ -L "${LOG_FILE}" || ! -f "${LOG_FILE}" || "$(stat -c '%u' -- "${LOG_FILE}" 2>/dev/null)" != "${PKEXEC_UID}" ]]; then`（路径级预检；`stat` 子进程返回后到 `open` 之间存在窗口）。
  - 旧 98：`if ! { exec 9>>"${LOG_FILE}"; } 2>/dev/null; then`——bash `>>` = `O_WRONLY|O_APPEND|O_CREAT` 且**跟随符号链接**：悬空链接 → 先在链接目标处新建 0 字节文件；旧 105–115 的 `/proc/self/fd/9` 属主/类型复核在此之后才发生（只能丢弃日志，撤不掉已落地的空文件）。
  - 旧 98/108/115：fd 9 由 bash 打开，未设 `O_CLOEXEC`（全脚本 `CLOEXEC|F_SETFD` 0 处）→ 子进程继承。
- **动态 PoC（`d1068_verify.sh`，WSL root + `setpriv` 模拟调用者 uid 1000；旧脚本 = `git show HEAD:` 副本；子进程按 pkexec 形态 `PKEXEC_UID=1000 /bin/bash … --device /dev/sdz --image <fixture> --verify --yes --log /srv/d1068/logs/u.log` 以 root 运行；`TARGET=/srv/d1068/victimdir/created_by_root.txt` 位于 root:root 0755 目录、调用者不可写、预先不存在）**：
  - **手法① 自然竞争（OLD-A）**：uid1000 flipper 高频原子翻转 `u.log`：普通文件（1000:1000 0644）↔ 指向 `TARGET` 的悬空符号链接；旧版每轮 20 次、连跑 3 轮分别 **命中 5 / 11 / 5 次** → `TARGET` 落地为 `regular empty file | root:root | 0644 | 0 B`，stderr 同时出现 `忽略不安全的日志路径（打开对象不是调用者所有的普通文件）`（说明空文件在属主复核之前已经创建）。
  - **手法② 放大窗口（OLD-B）**：PATH 前置 `stat` 慢门 shim（真 `stat` 先把「uid=1000 普通文件」的结果拿到手 → 发信号让 uid1000 把 `u.log` 换成悬空链接 → 0.05 s 后才把真 `stat` 输出交回脚本；对应真实代码 `stat` 子进程返回后到 `open` 的窗口，只是拉长，不改脚本一行）→ 100% 复现：旧版 `TARGET` = `regular empty file | 0:0 | 644 | 0`，stderr 出现属主复核丢弃，脚本继续跑到 `镜像校验通过` 后 `rc=1`；`victim` 原样。
  - **手法③ 子进程 fd 继承（OLD-D）**：PATH 前置 `readlink` shim 记录调用进程 `/proc/self/fd` → 旧版 root 侧子进程 fd 表含 **`9 -> /srv/d1068/logs/u.log`**（日志文件句柄被 `python3` 校验器等继承）。
- **CR-041 修复（1354 → 1465 行、63,649 → 68,740 B；sha256 `0ebb503286c4626976a1d25624f98cbfb5bff496cd9e9dff8512138daee447a3`；diff +126/−15）**：root 侧日志改由 **python3 日志接收器子进程**（`LOG_SINK_PY`，新 49–75，只用标准库）一次 `open` 定音，bash 不再按路径打开日志文件：
  - 接收器（`python3 -c "${LOG_SINK_PY}" <日志路径> <调用者 uid>`，`log_file_setup` 新 168–219）：`os.open(path, O_WRONLY|O_APPEND|getattr(os,"O_NOFOLLOW",0))`——**不带 `O_CREAT`**：悬空符号链接 → `ELOOP`（`Too many levels of symbolic links`）且不新建任何文件；不存在 → `ENOENT`；`os.fstat(fd)` 复核 `stat.S_ISREG` 且 `st_uid == uid`（不符关 fd 丢弃）；`os.fchmod(fd, 0o600)`；`fcntl.fcntl(fd, fcntl.F_SETFD, fcntl.FD_CLOEXEC)`（日志文件 fd 不再被 exec 继承）；`os.read(0, 65536)` 循环 + `os.write` 写全落盘。拒绝时 stderr 白话警告 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件: …）` / `（打开对象不是调用者所有的普通文件）`。
  - **拒绝/异常也把管道读到 EOF 再退出（退出 0）**：bash 对已关闭的进程替换管道写一行会被 `SIGPIPE` 杀掉整脚本（已实测：`bash -c 'exec 7> >(exit 0); sleep 0.2; printf x >&7'` 不输出后续 `echo`），所以接收器只在 stdin EOF 后退出，`log()` 永不 EPIPE。
  - bash 侧（新 205–211）：第一道门路径预检保留（快速拒，文案不变）；`if ! exec {LOG_FD}> >("${py_bin}" -c "${LOG_SINK_PY}" "${LOG_FILE}" "${PKEXEC_UID}"); then …`——**动态 fd**（`{LOG_FD}>`，实测 `LOG_FD` = 10/11，不再固定 9，也不与 GUI 的 `exec 9>"${fifo}"` 抢号）；`exec` 不加 `2>/dev/null`（`exec` 的重定向会永久改当前 shell → 吞掉整段 stderr 日志；`{ exec …; } 2>/dev/null` 又会让进程替换 fork 的接收器继承 `/dev/null` → 拒绝警告上不了屏——两种写法都踩过并已避开）；`LOG_SINK_PID="$!"`。
  - 落盘时序：`main`（新 1415–1421）把 EXIT trap 改为 `log_sink_close; rm -rf -- "${SCRIPT_DIR}"`（`sy-elev.*` 快照副本）/ `trap 'log_sink_close' EXIT`（其余）；`log_sink_close`（新 222–232）`eval "exec ${fd}>&-"` 关管道写端后 `wait "${pid}"`，保证退出前接收器已把日志写完（GUI 父进程 `wait` 后立即读日志不会缺末行）。
  - `log()`（新 234–245）逐字不变（只写 `>&"${LOG_FD}"`，不再按路径 `>>`）；非 pkexec root / 非 root 路径（新 214–218 `mkdir/touch/chmod`）与 `LOG_FILE` 路径分支行为不变；`test-zhuojian-flow.sh` T13（393 起）改写为 **7 静态 + 5 行为级**（O_NOFOLLOW 不 O_CREAT 打开、fstat 属主/普通文件复核、fchmod 0600、FD_CLOEXEC、旧 `exec 9>>` 0 处、`log()` 写 `>&"${LOG_FD}"`、EXIT trap 含 `log_sink_close`；行为级：属主非 PKEXEC_UID 丢弃、调用者普通文件被接受并拿到动态管道 fd（≥10）/ 接收器 chmod 600、日志落盘可见、换符号链接 victim 不被追加且权限不变）。
- **修复后验证（`d1068_verify.sh`：55 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；`test-zhuojian-flow.sh`：126 PASS / 0 FAIL，连跑 3 次一致）**：
  - **NEW-A** 同放大窗口：`TARGET` 始终不存在（`target=[none]`）；stderr 出现 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件` + `Too many levels of symbolic links`；脚本照常跑到 `镜像校验通过` 并 `rc=1`（未被 SIGPIPE 误杀）；victim 原样 0644。
  - **NEW-B** 自然竞争 15 次：`TARGET` 落地 0/15；15/15 `rc=1`；victim 原样。
  - **NEW-C** 正常路径：`wait` 返回时日志已含 `镜像校验通过` 与末行 `FAIL /dev/sdz 不是块设备`（EXIT trap 等接收器，无需 sleep）、带时间戳、`600:1000`、普通文件非链接、stderr 仍打印日志、`rc=1`。
  - **NEW-D** 子进程 fd 对照：旧版 `9 -> /srv/d1068/logs/u.log`；新版记录中**没有任何子进程 fd 指向日志文件**，只继承到管道写端 `10 -> pipe:[…]`（shim 确实被调用）。
  - **NEW-E** 接收器自身：抓到 python 接收器持有日志文件 fd，`/proc/<pid>/fdinfo` `flags=02502001` → 含 `O_CLOEXEC`（02000000）+ `O_APPEND`（02000）+ 只写（01）。
  - **NEW-F** 回归：非 pkexec root `--check-image` `rc=0`、日志 600:0 照旧落盘；非 root `rc=0`、日志 600:1000；启动即符号链接 old/new 都走第一道门拒 `忽略不安全的日志路径（须为调用者所有的普通文件）`、victim 原样；`--version` 不变（`shuyuan-usb-maker (Linux) 2.3.0`）。
  - **重打包（十五）**：`downloads/usb-maker/shuyuan-usb-maker-linux-v2.3.0.tar.gz` 51,443 → **54,732 B**，sha256 `12fff85354a82edf464d139066884d26a38d255c4df892610b18dbb13b23ef5d` → `827f4f1cbbe1f1bf8e61fefdafe72c67126f90160f3653eb9f6f9711cf1c15a9`（`build-linux-package.sh` 产出，`.sha256` 同步，`release/installer/linux/` 同字节镜像；tar 内 `shuyuan-usb-maker/shuyuan-usb-maker.sh` 68,740 B / 1465 行、sha256 与工作树一致 `0ebb5032…47a3`；`shuyuan-verify-image.py` 16,363 B / `b1a3cfec…` 未变）；Windows exe / macOS zip / OpenHarmony HAP 未重建。
  - 测试脚本：`scripts/installer/linux/test-zhuojian-flow.sh`（HEAD 旧 434 行 / 25,303 B，sha256 `865b449e…`）→ 435 行 / 25,699 B，sha256 `a0acea4cc07e9effa4f6ca7e62cdee52f3419221f6919d523df46bdd6ed22e76`（diff +15/−14）。
- **去重 / 未清旧账**：旧账 **CR-035 残留**（「Linux 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`」，D1062 边界自记、D1063–D1067 历轮列为未清）由本轮 CR-041 收口。未清：验收镜像 root 自动批准任意 `apr_*`（`tools/shuyuan_status/cross_owner_probe.cpp:392-422` + `tools/shuyuan_approver/etc/init/shuyuan_approver_delay.sh`，高·条件性·仅验收镜像）、验收镜像 root 脚本/工具 `fopen` 跟随 `/data/local/tmp/*.log`、`/data/shuyuan_v2_approver.log` 等、macOS CR-036 同型残留（`exec 9>>"${f}"` 的预检→open 窗口与 perl dup 的 fd 9 继承，本轮未动）、D1060 边界（macOS 同 uid 点【准】前换 `.app`）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root 动态验证（bash 5.1 + Python 3.10 + GNU stat），**不是真实 Linux 桌面 + polkit 授权框 + 真 U 盘**；pkexec 子进程以「root 直接 exec + `PKEXEC_UID=1000`」模拟；② 自然竞争 OLD-A 命中率随调度波动（5–11/20，非必中）；放大窗口 OLD-B/NEW-A 依赖 PATH shim 拉长真实窗口（不改脚本一行）；③ **pipe 写端（动态 fd，如 10）仍被 root 侧子进程继承**——bash 无法对自身打开的 fd 设 `O_CLOEXEC`；它不是日志文件句柄（指向接收器管道），子进程与 root 同信任域，可写管道伪造日志行的能力不超过它们本来就能写日志文件/stderr 的能力；日志文件 fd 只在接收器进程里且已 `FD_CLOEXEC`；④ 若系统缺 `python3`（`/usr/bin/python3` 与 PATH 均无），root 侧丢弃文件日志（只看 stderr + GUI 诊断缺子进程日志），这是 fail-closed 的可用性降级，不是安全问题；⑤ GUI 路径下子进程 stderr 本就重定向到 `/dev/null`（`zj_spawn_writer`），接收器拒绝警告只显在 CLI 终端；⑥ 接收器是独立进程：root 侧脚本被 SIGKILL 时接收器读 EOF 后落盘退出（`wait` 来不及但数据不丢）；⑦ 未测 NFS/FUSE 上 `O_NOFOLLOW` 语义。

---

## CR-042：macOS「铸简台」root 侧文件日志的 CR-036 残留——预检 `stat`/`lstat` → `exec 9>>` 之间换悬空符号链接让 root 以 `O_CREAT` 新建任意路径空文件 + 日志 fd 9 无 `O_CLOEXEC` 被所有子进程继承（收口 CR-036 残留）

- **类别 / 定级**：CWE-59（符号链接跟随）/ CWE-367（TOCTOU）/ CWE-668（资源暴露给错误域）｜**P2 条件性 / 本地（中低）**——前置同 CR-036：管理员经「铸简台」GUI 触发 `osascript … with administrator privileges`（提权命令带 `--caller-uid 调用者uid`），同 uid 本地进程有短暂窗口；实害同 CR-041：① root 以 `O_CREAT` 在攻击者指定路径新建一个 **0 字节、root:root、0644** 的空文件（不写内容、不 chmod，随后才因属主复核不过 `exec 9>&-` 丢弃；空文件本身可被利用，如 `/etc/nologin` 存在即拒非 root 登录 → 本地 DoS）；② 打开后的日志文件 fd 9 无 `O_CLOEXEC`，被 root 侧所有子进程（`shasum`、perl 校验器、`diskutil`、`dd`…）继承（同信任域，句柄卫生/防御纵深，未证到独立提权）。两条都是 CR-036（D1063）修复时在「边界」里自记的残留，本轮收口。
- **位置**：`scripts/installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker`（HEAD `576293a`，旧 1105 行 / 50,271 B，sha256 `641038b1de7a0827ef99bcf2b875f123916b2b25cbcf32d504b90c02aed48657`）。
  - 旧 220：`owner="$(file_owner_uid "${f}" 2>/dev/null || true)"`（`stat -c '%u' || stat -f '%u'` 子进程）+ 旧 221 `if [ ! -f "${f}" ] || [ -L "${f}" ] || path_has_symlink "${f}" || [ "${owner}" != "${uid}" ]; then`（路径级预检；`stat`/`lstat` 返回后到 `open` 之间存在窗口）。
  - 旧 239：`if ! { exec 9>>"${f}"; } 2>/dev/null; then`——bash `>>` = `O_WRONLY|O_APPEND|O_CREAT` 且**跟随符号链接**：悬空链接 → 先在链接目标处新建 0 字节文件；旧 244–249 的 perl `open(my $h, "<&=", 9)` + `stat($h)` 复核 `"${uid} 1"` 在此之后才发生（只能丢弃日志，撤不掉已落地的空文件）。
  - 旧 239/244：fd 9 由 bash 打开，未设 `O_CLOEXEC`（全脚本 `CLOEXEC|F_SETFD` 0 处）→ 子进程继承。
- **动态 PoC（`d1069_verify.sh`，WSL root + `setpriv` 模拟调用者 uid 1000；旧脚本 = `git show HEAD:` 副本；按 `.app` 布局放 `Contents/MacOS/shuyuan-usb-maker` + `Contents/Resources/shuyuan-verify-image.pl`；子进程 `--elevated-write --device /dev/disk9 --image <fixture> --log /srv/d1069/logs/u.log --sha … --size 6308352 --device-id '…' --caller-uid 1000 --verify-pl <pl> --verify-pl-sha …` 以 root 运行；`TARGET=/srv/d1069/victimdir/created_by_root.txt` 位于 root:root 0755 目录、调用者不可写、预先不存在）**：
  - **手法① 自然竞争（OLD-A）**：uid1000 C `flipper`（`renameat2(RENAME_EXCHANGE)` 原子翻转 `u.log`：普通文件（1000:1000 0644）↔ 指向 `TARGET` 的悬空符号链接，约 ~1 μs 一次）；旧版每轮 60 次（3×20）、连跑 3 轮分别 **命中 4 / 3 / 4 次** → `TARGET` 落地为 `regular empty file | root:root | 0644 | 0 B`，stderr 同时出现 `忽略不安全的日志路径（打开对象不是调用者所有的普通文件）`（说明空文件在属主复核之前已经创建），脚本继续跑到 `镜像校验通过` 后 `rc=1`；perl 进程内 flipper 20 次命中 0/20（窗口太小），故改 C 原子交换。
  - **手法② 闸门放大窗口（OLD-B）**：LD_PRELOAD `gate.so` 钩 `lstat`，对 `LOGF` 的第 2 次调用（`[ -L ]` 是第 1 次、`path_has_symlink` 末级组件是第 2 次）先调真 `lstat` 拿到「换链前」的普通文件结果 → 写 `gate.sig` → 等 uid1000 swapper 把 `u.log` 原子换成指向 `TARGET` 的悬空链接并回 `gate.ack` → 0.05 s 后交回缓存的真结果；只拉长「预检→open」真实窗口、不改脚本一行 → 100% 复现：旧版 `TARGET` = `regular empty file | 0:0 | 644 | 0`，stderr 出现属主复核丢弃，脚本继续跑到 `镜像校验通过` 后 `rc=1`；`victim` 原样。
  - **手法③ 子进程 fd 继承（OLD-D）**：PATH 前置 `shasum` shim 记录调用进程 `/proc/self/fd` → 旧版 root 侧子进程 fd 表含 **`9 -> /srv/d1069/logs/u.log`**（日志文件句柄被 `shasum`/perl 校验器等继承）。
- **CR-042 修复（1105 → 1184 行、50,271 → 54,147 B；sha256 `07127fa46a0b78fb18057b900f9fe156ce0e521bacf081e53800179e78ce72cd`；diff +101/−22）**：root 侧日志改由 **perl 日志接收器子进程**（`LOG_SINK_PL`，新 36–110，只用核心模块 `use strict; use Fcntl ();`，**不含单引号**、整段放 bash 单引号串不做展开；macOS 自带 perl 5.30 与 WSL perl 5.34 兼容）一次 `sysopen` 定音，bash 不再按路径打开日志文件：
  - 接收器（`/usr/bin/perl -e "${LOG_SINK_PL}" <日志路径> <调用者 uid>`，`log_file_setup_elevated` 新 284–333）：`Fcntl::O_WRONLY()/O_APPEND()/O_NOFOLLOW()` 缺任一 → 拒绝并丢弃文件日志；`sysopen($h, $path, $o_wronly|$o_append|$o_nofollow)`（新 57，**不带 `O_CREAT`**：悬空符号链接 → `ELOOP`（`Too many levels of symbolic links`）且不新建任何文件；不存在 → `ENOENT`）；`stat($h)`（新 61–63）复核 `($st[2] & 0170000) == 0100000` 且 `$st[4] == $uid`；`chmod(0600, $h)`（新 64）；`fcntl($h, F_SETFD, FD_CLOEXEC)`（新 67–70，日志文件 fd 不再被 exec 继承）；`read(STDIN,$buf,65536)` + `syswrite` 写全落盘。拒绝时 stderr 白话 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件: …）: <path>` / `（打开对象不是调用者所有的普通文件）: <path>`。
  - **拒绝/异常也把 stdin 管道读到 EOF 再退出（exit 0）**：bash 对已关闭的进程替换管道写一行会把整脚本 `SIGPIPE` 杀掉，所以 `reject()` 先 `drain_pipe()` 再 `exit 0`，`log_line` 永不 EPIPE。
  - bash 侧（新 308–331）：第一道门路径预检保留（快速拒，文案不变）；缺 perl（`/usr/bin/perl` 与 `command -v perl` 都没有）→ `无法安全打开日志文件（缺少 perl；已丢弃文件日志）` + `LOG_FILE=""`；`if ! exec 9> >("${perl_bin}" -e "${LOG_SINK_PL}" "${f}" "${uid}"); then …` —— **fd 9 只是管道写端**（macOS 自带 bash 3.2 无 `{var}>` 动态 fd 间接，不能像 Linux CR-041 那样动态分配，所以固定 9；它不是日志文件句柄）；`LOG_SINK_PID="$!"`（非数字归零）、`LOG_FD=9`、`LOG_ELEVATED_OK=1`；`exec` 不加 `2>/dev/null`（`exec` 的重定向会永久改当前 shell → 吞掉整段 stderr 日志；`{ exec …; } 2>/dev/null` 又会让进程替换 fork 出的接收器继承 `/dev/null` → 拒绝警告上不了屏）。
  - 落盘时序：新增 `log_sink_close()`（新 151–159：`eval "exec ${fd}>&-"` 关管道写端 + `wait "${pid}"` 等接收器落盘）；`elevated_write` EXIT trap（新 607–608）改为 `sy-elev.*) trap 'log_sink_close; rm -rf "$(dirname "${SELF}")" 2>/dev/null || true' EXIT ;;` / `*) trap 'log_sink_close' EXIT ;;`。
  - `log_line()`（新 125 起）、`dd … 2>&9 || dd_rc=$?`（新 679）、`diskutil list >&9 2>&1` 只写 `>&9` 的逻辑不变（fd 9 改为管道写端）；非提权路径（`mkdir -p` + `>> "${LOG_FILE}"`）与 `--check-image` / `--version` 行为不变；`test-zhuojian-flow.sh` T13 改写为 **9 静态 + 11 行为级**（旧 `exec 9>>` 0 处、sysopen O_NOFOLLOW 不 O_CREAT、stat 复核、chmod 0600、FD_CLOEXEC、`exec 9> >(perl …)`、log_line 写 fd 9、`dd 2>&9`、EXIT trap 含 `log_sink_close`；行为级：接受并 `LOG_FILE|9|1`、日志经接收器落盘且 600、属主 99999 丢弃、启动即悬空链接拒且目标未新建、打开后换链接 victim 未被追加仍 644、直接喂接收器悬空链接 `rc=0` 不新建文件 + stderr 含 ELOOP 文案）。
- **修复后验证（`d1069_verify.sh`：88 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；`test-zhuojian-flow.sh`：133 PASS / 0 FAIL，连跑 3 次一致）**：
  - **NEW-A** 同闸门：`TARGET` 始终不存在；stderr 出现 `忽略不安全的日志路径（无法以 O_NOFOLLOW 打开调用者的日志文件` + `Too many levels of symbolic links`；脚本照常跑到 `镜像校验通过` 并 `rc=1`（未被 SIGPIPE 误杀）；victim 原样 0644；`LOGF` 仍是悬空符号链接。
  - **NEW-B** 自然竞争 45 次（3×15）：`TARGET` 落地 0/45；45/45 `rc=1`；victim 原样。
  - **NEW-C** 正常路径：`wait` 返回时日志已含 `提权写入启动` / `镜像校验通过`（`6308352 bytes, SHA-256 d173…6679`）/ 末行 `FAIL /dev/disk9 不是外接物理整盘`、首行带时间戳+INFO、`regular file|1000:1000|600`、stderr 仍打印、`rc=1`。
  - **NEW-D** 子进程 fd 对照：旧版 `9 -> /srv/d1069/logs/u.log`；新版记录中**没有任何子进程 fd 指向日志文件**，只继承到管道写端 `9 -> pipe:[30009]`。
  - **NEW-E** 接收器自身：抓到 perl 接收器（`comm=perl`，cmdline 含 `O_NOFOLLOW` 与日志路径）持有日志文件 fd，`/proc/<pid>/fdinfo` `flags=02502001` → 含 `O_CLOEXEC`（02000000）+ `O_APPEND`（02000）+ 只写（01）。
  - **NEW-F** 回归：`--version` 仍 `shuyuan-usb-maker (macOS) 2.3.0`；非提权 root `--check-image` 好镜像 `rc=0`、坏镜像 `rc=1`、日志照写；非 root `--check-image` `rc=0`、日志属主 1000；启动即悬空链接 old/new 都走第一道门拒 `忽略不安全的日志路径（须为调用者所有的普通文件、非符号链接）`、`TARGET` 未落地。
  - **重打包（十六）**：`downloads/usb-maker/shuyuan-usb-maker-macos-v2.3.0.zip` 129,514 → **130,989 B**，sha256 `98e16290776bb3ae448ba908168ad50a25110835e090b98c5576bdd148d561be` → `828234b6582909ea79233330ff8b63b9e76d036ec74426d4fd76eba2ce1f07c9`（`build-macos-package.py` 产出，`.sha256` 同步，`release/installer/macos/` 同字节镜像；zip 内 `Contents/MacOS/shuyuan-usb-maker` 54,147 B / 1184 行、sha256 `07127fa4…72cd` 与工作树一致、属性 0755；`Contents/Resources/shuyuan-verify-image.pl` 12,933 B / `72602565…dc2f` 未变）；Linux tar.gz / Windows exe / OpenHarmony HAP 未重建。
  - 测试脚本：`scripts/installer/macos/test-zhuojian-flow.sh`（HEAD 旧 455 行 / 26,521 B，sha256 `2910bd09…1fca`）→ 475 行 / 28,870 B，sha256 `087db66895200b7eb4d55cf84eabb341f937d9c90369a430bd30404e6b828982`（diff +37/−17）。
- **去重 / 未清旧账**：旧账 **CR-036 残留**（「macOS 预检→`exec 9>>` 间悬空链接空文件创建；fd 9 无 `O_CLOEXEC`」，D1063 边界自记、D1068 未清列表点名）由本轮 CR-042 收口；至此 CR-035 / CR-036 同型残留（Linux/macOS）均已清。未清：验收镜像 root 自动批准任意 `apr_*`（`src/foundation/shuyuan/tools/shuyuan_status/cross_owner_probe.cpp:392-422` + `tools/shuyuan_approver/etc/init/shuyuan_approver_delay.sh`，高·条件性·仅验收镜像）、验收镜像 root 脚本/工具 `fopen` 跟随 `/data/local/tmp/*.log`、`/data/shuyuan_v2_approver.log` 等、D1060 边界（macOS 同 uid 点【准】前换 `.app` 内文件）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root 动态验证（bash 5.1 + perl 5.34 + GNU stat），**不是真实 macOS + osascript 授权框 + 真 U 盘**；未走真实 `osascript … with administrator privileges`（直接 root 跑 `--elevated-write`）；perl 5.34 而非 macOS 自带 perl 5.30（`O_NOFOLLOW`/`F_SETFD`/`FD_CLOEXEC` 用 `eval { Fcntl::…() }` 兜底，macOS 的 Fcntl 由模块导出）；② 自然竞争 OLD-A 命中率随调度波动（C `RENAME_EXCHANGE` flipper 60 次 3–4 次，perl 进程内 flipper 0/20，非必中）；放大窗口 OLD-B/NEW-A 靠 LD_PRELOAD `lstat` 闸门拉长真实窗口（不改脚本一行）；③ **管道写端 fd 9 仍被 root 侧子进程继承**——macOS 自带 bash 3.2 没有 `{var}>` 动态 fd，固定 9 无法加 `O_CLOEXEC`；它不是日志文件句柄（指向接收器管道），子进程与 root 同信任域，可写管道伪造日志行的能力不超过它们本来就能写日志文件/stderr 的能力；日志文件 fd 只在 perl 接收器进程里且已 `FD_CLOEXEC`；④ 缺 perl 时丢弃文件日志（fail-closed 可用性降级）；⑤ GUI 提权路径 launcher stderr 本为 `>/dev/null 2>&1`，接收器拒绝警告只在 CLI/测试可见；⑥ 接收器被 SIGKILL 的场景未单测（正常拒绝/读错路径都 `drain_pipe` 到 EOF 再退）；⑦ 未测 NFS/FUSE 上 `O_NOFOLLOW` 语义，未上 3A6000 真机。

---

## CR-043：验收镜像 root 审批探针盲批 system 可写申请单里的任意 `apr_*`（审批人分离名存实亡）+ 探针族 root `std::fopen` 与 delay 脚本 `>>` 跟随符号链接

- **类别 / 定级**：CWE-269（权限管理不当）/ CWE-863（授权错误）/ CWE-59（符号链接跟随）/ CWE-367（TOCTOU）｜**高 · 条件性 · 仅验收镜像**：验收镜像的跨 UID 审批三段式用 `/data` 下的文件在 system(1000) 与 root(0) 之间传话，而 `/data` 根属主是 system（可写）；任意 uid 1000 进程可向 `/data/shuyuan_approval_ids.txt` 塞自己 `RequestApproval` 签出的 `apr_*` 凭证，root 侧 `--approve-cross-owner` 旧实现见前缀就 `Approve` → 审批人分离名存实亡（system 持 root 盖的章即可调 `FinishTaskWithApproval` / `AttachTaskWithApproval` 等对 root 任务做跨属主动作）。同批 root 探针族旧 `std::fopen("w"/"a")` 与 delay 脚本 root `>>` 重定向跟随 `/data`（system 可写）与 `/data/local/tmp`（属主 2000 可写）里预置的符号链接（P2 本地条件性：需预置链接 + 对应 root 探针在建/跑）。
- **位置**：`src/foundation/shuyuan/tools/shuyuan_status/cross_owner_probe.cpp`（HEAD `ab40643`，旧 931 行 / 41,437 B，sha256 `0db2053cdb44367114ca7f2856bf9425e7975b3b6d36c7461943f871039d0161`）。
  - 旧 392–422 `RunApproveApprovals()`：旧 405 `if (lines[i].rfind("apr_", 0) != 0) { continue; }` 只按前缀筛行 → 旧 410 `const int32_t ret = jingzhi->Approve(lines[i], reason);` 直接盖章（旧 403–413 循环），旧 414–420 `std::fopen(APPROVAL_OK_FILE, "w")` 写放行标记。
  - 旧 668–708 `RunStructuredApproverApprove()`：旧 684 `const int32_t approveRet = jingzhi->Approve(approvalId, reason);`——读申请单 4 行（`lines[0..3]`）后直接批，不看凭证实际绑定的 subject / action / resource / label / 摘要。
  - 旧 `fopen`：旧 180 `ROOT_TASK_FILE`（`/data/local/tmp/shuyuan_root_task.txt`）`"w"`、旧 376 `APPROVAL_IDS_FILE`（`/data/shuyuan_approval_ids.txt`）`"w"`、旧 649 `STRUCTURED_APPROVAL_FILE`（`/data/shuyuan_structured_approval.txt`）`"w"`、旧 699 `STRUCTURED_APPROVAL_OK_FILE` `"w"`、旧 897 `g_crossLog = std::fopen(logPath.c_str(), "a")`、旧 200 `RunCrossOwnerProbe` `"r"`、旧 268 `ReadLines` `"r"`。
  - `approval_probe.cpp`（旧 196 行 / 6,647 B，`bf8a0e56a3d9be2e7d8981497ed77379fa9a3eb2c44027c4625cbe696d279251`）旧 165 `g_approverLog = std::fopen(logPath.c_str(), "a")`（delay 脚本 root 传 `--log /data/local/tmp/shuyuan_approver.log`）；`status_client.cpp`（旧 197 行 / 6,934 B，`e09611a64c75c10a1a2f34ec3f2a18196ee86941ba726bfb8dabff7abffaf7fe`）旧 139 `AppendRunLog` `FILE *fp = std::fopen(path, "a")`（`/data/shuyuan/<name>.log`，`shuyuan_status_boot` 以 root 跑）。
  - `src/foundation/shuyuan/tools/shuyuan_approver/etc/init/shuyuan_approver_delay.sh`（旧 29 行 / 1,221 B，`9e1a91a1c3040b6f3ded76626489abec48ea12d91626cae55df64cecc0b60a06`，root）：旧 9–12 `--create-root-task … > /data/local/tmp/shuyuan_root_task_stdout.log 2>&1` + 旧 11 `echo "create_root_task_rc=$?" >> /data/local/tmp/shuyuan_cross_owner.log`；旧 22–24 同型 `approve_cross_owner_rc`；旧 26–28 同型 `approver_rc`；旧 29 `sync`。
- **动态 PoC（`d1070_verify.sh`，WSL root + g++ 11.4 + `setpriv` uid 1000 + dash/bash；旧桥 = `git show ab40643:` 的 `shuyuan_security.cpp` + `shuyuan_security_bridge.cpp` 真实现，新代码 = 工作树；内嵌 `d1070_gate_test.cpp` 做「旧逻辑盲批 / 新 gate 拒批」对照；`SUMMARY pass=142 fail=0`）**：
  - **旧逻辑盲批**：攻击者（uid 1000）`RequestApproval("uid:1000", "finish:<T2>")` → 旧桥 `Approve` 成功（`old_blind_approve_attacker_finish_T2_ok`）→ `PreAuthorizeWithApproval` 消费 `ALLOW`（`old_attacker_consumes_finish_T2_allow`）；`attach:<T1>` 同（`old_blind_approve_attacker_attach_T1_ok` / `old_attacker_consumes_attach_T1_allow`）；旧结构化盲批 `file.read(other.txt, label=3)`：`old_structured_blind_approve_attacker_ok` + `old_structured_attacker_consumes_allow`。
  - **新 gate**：`DescribeApproval` 读回攻击者凭证事实（`new_attacker_facts_described`）→ `CheckCrossOwnerApproval` 返回 `not in root expected system request set` 拒批（`new_gate_refuses_attacker_finish_T2`），该凭证仍 `PENDING` 未确认（`new_refused_credential_unconfirmed_pending`）；6 张预期申请过 gate 并批准（`new_gate_accepts_and_approves_expected_6`）→ 消费 `ALLOW`（`new_expected_6_consume_allow`）→ dispatch 重放被拒（`new_expected_dispatch_replay_denied`）；混入法（6 合法 + 1 攻击者 `attach:<T1>`）攻击行拒（`mixed_attacker_attach_T1_refused_by_gate`）/ 合法 6 张仍批（`mixed_legit_6_still_approved`）/ 攻击者凭证未确认（`mixed_attacker_credential_unconfirmed`）；结构化合法申请 gate 接受（`structured_gate_accepts_legit_request`）→ 批准 → 消费 `ALLOW`；9 种变异全拒（taskId 不符 / 空、uid、subject、action、resource、label、digest、state=NOT_FOUND）；`CONFIRMED` 双批拒（`structured_gate_rejects_confirmed_double_approve`）；新结构化 gate 拒攻击者请求（`new_structured_gate_refuses_attacker_request`）。
  - **`shuyuan_safe_file.h`**：正常建 / 追加 / 截断；符号链接 `ELOOP` 不碰 victim（`safe_append_rejects_symlink_eloop` / `safe_truncate_rejects_symlink_eloop`）；悬空链接不新建（`safe_truncate_dangling_symlink_no_create`）；`chown 1000` 他属主 `EPERM` 且不截断（`safe_truncate_rejects_other_owner_without_truncate`）；硬链接 `EPERM` 不截断 victim（`safe_rejects_hardlink_without_truncate`）；目录拒（`safe_rejects_directory`）；`ReadOwnedLines` 基本 / 链接空 / 目录空 / `/dev/zero` 空 / FIFO 写不阻塞（`safe_write_rejects_fifo_without_blocking`、`safe_read_rejects_fifo_without_blocking`）/ 读空 / 70000 B 拒（`safe_read_rejects_oversized_file`）/ 100 行截 64 行（`safe_read_caps_at_64_lines`）。
  - **uid 1000 侧（`setpriv --reuid=1000 --regid=1000 --clear-groups`）**：写自家新文件 / 追加 OK；0666 root 属主文件被 euid 复核拒（`EPERM`）；符号链接 `ELOOP`；截断写符号链接被拒且不截断受害文件；root 写 uid1000 预建文件被拒（`EPERM`）；root 可读 uid1000 普通文件（读侧不查属主）。
  - **delay 脚本 `set -C`**（dash+bash）：旧 `echo >>` 跟随符号链接写入 victim（`shc:旧 echo >> 跟随符号链接写入 victim`）；`set -C` 下 `>` 遇预置符号链接失败（`rc!=0`）、victim 未变、链接仍在；`rm -f` 后正常新建；已存在普通文件 `>` 失败且内容不变。
  - **静态**：旧 / 新 `std::fopen` 行数 cross_owner_probe 8→0、approval_probe 1→0、status_client 1→0；旧 delay `>>` 3 → 新非注释 `>>` 0、`echo` 0、`set -C` 1；`sh -n` / `bash -n` 通过。
- **CR-043 修复**：
  - 新头 `src/foundation/shuyuan/tools/shuyuan_status/approver_gate.h`（168 行 / 6,455 B，sha256 `f3c8c4eff45d75fc8dc845fb61a41e504f5af2d2289ddebe6f1d427c72680b11`）：`APPROVAL_STATE_NOT_FOUND/PENDING/CONFIRMED/EXPIRED = 0..3`、`struct ApprovalFacts`、`ApprovalAsciiLower`（旧接口动作串的 ASCII 小写）、`LegacyArgsDigest(subject, normalizedAction) = "sha256:" + Sha256Hex(subject + "|" + normalizedAction)`、`StructuredArgsDigest(path, label)`（自 `cross_owner_probe.cpp` 上移，root 审批门共用同一份规范摘要）、`ExpectedCrossOwnerApprovals(rootTasks)`（需 ≥4 行；subject=`uid:1000`，6 对：`task.dispatch:dispatch:<T1>`、`task.finish:finish:<T1>`、`task.attach:attach:<T3>`、`task.deadline:deadline:<T1>`、`task.transition:transition:<T3>`、`task.deadline:deadline:<T4>`）、`CheckCrossOwnerApproval(facts, expected)`（要求 state=PENDING、requesterUid=1000、subject=`uid:1000`、taskId=`legacy-task-1000`、resource=`ipc:preauthorize`、动作 + 摘要命中清单，否则返回原因串，不在清单 `not in root expected system request set`）、`CheckStructuredApproval(facts, fileTaskId, privatePath, expectedLabel)`（state=PENDING、uid 1000、subject=`uid:1000`、action=`file.read`、resource==`privatePath`、dataLabel==expectedLabel、argsDigest==规范摘要、taskId 非空且 == 申请单第一行）。
  - 新头 `src/foundation/shuyuan/tools/shuyuan_status/shuyuan_safe_file.h`（124 行 / 4,548 B，sha256 `4bbb12c9fba93771cbfea946a9d80c4cf9b69b30ba5d75ce6a6e5971a0b8d761`）：`kSafeReadMaxBytes = 64*1024`、`kSafeReadMaxLines = 64`；`OpenOwnedRegularFile(path, truncate)`：`open(O_WRONLY|O_CREAT|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK|(truncate ? 0 : O_APPEND), 0644)` → `fstat` 要求 `S_ISREG && st_uid == geteuid() && st_nlink == 1`（否则 close + `errno=EPERM`）→ 复核通过才清 `O_NONBLOCK` → truncate 时复核后才 `ftruncate(fd, 0)` → `fdopen(fd, truncate ? "w" : "a")`；`ReadOwnedLines(path)`：`open(O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)` + `fstat` 普通文件且 `0 ≤ size ≤ 64 KiB`，清 `O_NONBLOCK`，`fgets` 512 B 缓冲最多 64 行。
  - 桥：`jingzhi/security/include/shuyuan_security_bridge.h` 增 `enum class ApprovalState { NOT_FOUND=0, PENDING=1, CONFIRMED=2, EXPIRED=3 }`（新 60）、`struct ApprovalSnapshot`（新 72：state / approvalId / subject / action / taskId / resource / argsDigest / effectDigest / requesterUid（-1）/ dataLabel（-1）/ approverUid（-1）/ issuedAtEpoch / ttlSeconds）、`bool DescribeApproval(const std::string&, ApprovalSnapshot&, std::string&)`（新 124）；`shuyuan_security_bridge.cpp` 新 578 `DescribeApproval`：空 / 超 `kMaxApprovalIdBytes` → false（`empty approval id` / `approval id exceeds limit`）；加锁查 `pendingApprovals_`，缺失时 `KnownExpiredLocked` → EXPIRED 否则 NOT_FOUND；存在则填 `pending.request.*` / `pending.approval.*` / `dataLabels.front()`（空 → -1）；`now > issuedAtEpoch + ttlSeconds` → EXPIRED（只读：不清理、不记墓碑）；`pending.approved` → CONFIRMED（`confirmed by uid=<approverUid>`）；否则 PENDING。
  - IPC：`i_jingzhi_service.h` 尾部追加 `GET_APPROVAL_INFO = 10`（新 45）+ `APPROVAL_INFO_NOT_FOUND/PENDING/CONFIRMED/EXPIRED = 0..3`（新 50–53）+ 虚方法 `GetApprovalInfo(approvalId, state, requesterUid, dataLabel, subject, action, taskId, resource, argsDigest, reason)`（新 151），不改既有槽位；`jingzhi_service_proxy.h/.cpp` 同步（写 approvalId → `SendRequest(GET_APPROVAL_INFO)` → ok 时读 3 个 int32 + 5 个 string + reason）；`jingzhi_service_stub.cpp` 新 125 `case GET_APPROVAL_INFO:`；`jingzhi_service.cpp` 新 568 服务实现：`IPCSkeleton::GetCallingUid() != SHUYUAN_UID_ROOT` → reason `approver uid not allowed: <uid>` + `SHUYUAN_ERR_PERMISSION_DENIED`（新 577–578），`DescribeApproval` 失败 → `SHUYUAN_ERR_INVALID_PARAM`，成功映射 state + 9 字段；**root-only、只读、不消费、不写审计**。
  - `cross_owner_probe.cpp`（旧 931 行 / 41,437 B → 1034 行 / 47,085 B，sha256 `dccbb7df1dd88724c355371d506e06d37d6a4a7ca2e2a82d8dd0a0faecff5a45`，diff +154/−51）：include `<cerrno>` + 两头（新 40–41）；`ReadLines` 体改 `return ReadOwnedLines(path);`（新 267–270）、删本地 `StructuredArgsDigest`（新 286 注释）；`RunCreateRootTask`（新 185）/ `RunRequestApprovals`（新 361）/ `RunStructuredApproverRequest`（新 703）/ `RunStructuredApproverApprove` OK 标记（新 790）/ `g_crossLog`（新 992）全改 `OpenOwnedRegularFile`（旧 8 处 `std::fopen` → 0）；`RunApproveApprovals`（新 386）：`WaitLines(ROOT_TASK_FILE, 4, 10, rootTasks)`（新 394）→ `ExpectedCrossOwnerApprovals` → 每张 `apr_` 行 `GetApprovalInfo`（新 423）→ `CheckCrossOwnerApproval`（新 436）不过 `CrossLog("refuse approve id=%s ret=%d reason=%s")`（新 438）并 continue、过则 `granted[k]=true`（新 446）后 `Approve`（新 455）+ `CrossCheck("approve_request", …)`（新 458）；循环后 `CrossCheck("approve_expected_complete", grantedCount == expected.size(), 87)`（新 466）——6 张预期申请没全部批到不写 OK 标记（fail-closed）；`RunStructuredApproverApprove`（新 722）：`GetApprovalInfo`（新 751）→ `CheckStructuredApproval(facts, taskId, STRUCTURED_PRIVATE_PATH, 2)`（新 764）不过 `CrossCheck("structured_root_approve_gate", false, 109)` 并 `return 109`（新 769–770），过则 `CrossCheck(..., true, 0)`（新 772）再 `Approve`；CLI 结尾写 `create_root_task_rc=` / `approve_cross_owner_rc=` 行（新 1028 / 1030）。
  - `approval_probe.cpp`（旧 196 行 / 6,647 B → 207 行 / 7,417 B，sha256 `1cadb3bfb1c2658c97c1d0147c042b3aafdc92004d86714400baab1bb3bd2b85`）：include `<cerrno>` + 新头；新 171 `g_approverLog = OpenOwnedRegularFile(logPath, false)`；新 185（jingzhi 不可达 rc=60）/ 204 写 `ApproverLog("[shuyuan-approver] approver_rc=%d", rc)`；打不开日志 stderr 带 `errno=`（rc=67 不变）。
  - `status_client.cpp`（旧 197 行 / 6,934 B → 203 行 / 7,475 B，sha256 `2e7a96ce0be88dc9155c4d149a9a1a98a4983ea0c5451705b203af57cf4f7146`）：新 30 include、新 145 `AppendRunLog` 改 `OpenOwnedRegularFile(path, false)`（预置链接 / 他人文件时本次写失败，按旁路约定跳过，不改退出码）。
  - `shuyuan_approver_delay.sh`（旧 29 行 / 1,221 B → 39 行 / 1,993 B，sha256 `87f2f751ab25e25173592526942c2dfa2e81ae5e317b293522ebb0496838e134`）：新 17 `set -C`（noclobber，`>` 只 `O_EXCL` 新建），新 19 / 32 / 36 先 `rm -f` 三个 `/data/local/tmp/*stdout.log` 再 `>`，删旧 11 / 24 / 28 三条 `echo … >>`（rc 行改由工具写进各自 `--log` 的 `O_NOFOLLOW` 句柄），注释新 9–16 说明代价（抢在 `rm -f` 后放回同名链接只会让该次重定向失败：该步自检不跑、不写放行标记 → 同 uid 可做的 DoS，不会把 root 写入引走）。
  - `security_core_test.cpp`（旧 1343 行 / 62,187 B → 1441 行 / 67,758 B，sha256 `32bf2db3f5b976a4691193471a5c80b848705188816275f22ce10c06eae7a47d`，+98）：新 556 `TestDescribeApproval()` 17 个 Expect（`describe_empty_rejected` / `describe_oversized_rejected` / `describe_unknown_not_found` / `describe_legacy_request_pending` / `describe_legacy_fields` / `describe_readonly_still_pending` / `describe_legacy_approve_ok` / `describe_confirmed_state` / `describe_confirmed_consume_allow` / `describe_consumed_not_found` / `describe_structured_request_pending` / `describe_structured_fields` / `describe_ttl_request_pending` / `describe_expired_state` / `describe_expired_approve` / `describe_expired_tombstone` / `describe_audit_chain_valid`），main 在 `TestApprovalTtl()` 后调用（新 1428），host 215 → 232。
- **修复后验证（`d1070_verify.sh`：142 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 6,930 B，sha256 `4ca95c4270a34c76e2b5644d9cfb37b49d720924c5ce0d89b816f9efa9f9aebf`；`run_host_tests.sh` rc=0）**：`security_core_test 232/232`、`admin_plane_policy_test 147/147`、`system_guard_policy_test 165/165`、`pep_contract_test 137/137`、`describe 用例 17 项`、无 FAIL；静态：旧 / 新 `std::fopen` 行数 cross_owner_probe 8→0、approval_probe 1→0、status_client 1→0，旧 delay `>>` 3 → 新非注释 `>>` 0 / `echo` 0 / `set -C` 1 / `sh -n` + `bash -n` 通过；C++ 74 + static 35 + uid1000 13 + shc 13 + host 7 = 142。
- **去重 / 未清旧账**：本条对应 D1065 的 commit message 点名旧账「验收镜像 root 自动批准任意 `apr_*`（`cross_owner_probe.cpp:392-422` + `shuyuan_approver_delay.sh`）+ 验收镜像 root 脚本/工具 `fopen` 跟随 `/data/local/tmp/*.log`、`/data/shuyuan_v2_approver.log` 等」——本轮收口该旧账（审批门 + 句柄级读写 + `set -C`）。未清：D1060 边界（macOS 同 uid 点【准】前换 .app 内文件）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）、**D1070 残留**（期望清单锚在 `/data/local/tmp/shuyuan_root_task.txt`，2000+1000 协作可替换；需审批前向灵台/令终复核任务属主==root）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + g++ 11.4 + `setpriv` uid 1000 + dash/bash 动态验证，**未用 OHOS 工具链编译 `cross_owner_probe.cpp` / `jingzhi_service`、未上 QEMU/3A6000 真机**；旧版复现是主机编译 `ab40643` 的真实桥（`shuyuan_security.cpp` + `shuyuan_security_bridge.cpp`），不是镜像里跑旧二进制；新 gate 是探针侧纯函数 + 桥只读快照；② **敬止服务端仍允许 root 批任意凭证（root 是审批人，设计如此）**，本门只约束自动审批脚本按清单批；`GetApprovalInfo` 为只读快照，describe→Approve 之间若凭证被消费 `Approve` 返回非 OK → `CrossCheck("approve_request")` 失败（fail-closed）；③ **残留**：期望清单锚在 `ROOT_TASK_FILE=/data/local/tmp/shuyuan_root_task.txt`——该目录属主 2000 可写（unlink + 新建替换），`ReadOwnedLines` 读侧不查属主（有意，system 读 root 文件），shell(2000) 与 system(1000) 协作可替换清单让 gate 接受非预期申请（单 uid 1000 不行）；`/data` 根 0775 system 可写，system 仍可塞满 64 张待审批表 / 删申请单做 DoS；`--approve <id>` 单张确认路径不走本门；结构化通道仍以申请单文件第一行的 taskId 为绳（已核对凭证绑定 taskId == 该行）；④ 未测 NFS/FUSE 上 `O_NOFOLLOW` 语义；`shuyuan_safe_file.h` 依赖 `st_uid == geteuid()`，只适用同 uid 本地探针（root 读 uid1000 的普通文件在 `ReadOwnedLines` 下可读 —— 读侧不查属主是有意）。


## CR-044：验收镜像 root 审批门的期望清单锚在 2000 可写任务表——换表即换清单（D1071，2026-12-25，D1070 残留收口）

- **类别 / 定级**：CWE-269（权限管理不当）/ CWE-862（缺少授权）/ CWE-367（TOCTOU：两段式之间文件被换）｜**高 · 条件性 · 仅验收镜像**：前置 = shell(2000) 能写 `/data/local/tmp`（属主 2000）+ system(1000) 按同一份文件向 root 提申请（两 uid 协作；单 1000 或单 2000 不可达）。实害 = system(1000) 拿到 root 对**非预期动作**的盖章（`finish:T3`、`dispatch:T3`、`deadline:T3`），可跨属主收口 / 派发 / 改 root 的任务 T3——CR-005 V2 / CR-010 / CR-024 建立的「跨属主写必须 root 逐张审批」被同一份可写文件架空。
- **位置**：`src/foundation/shuyuan/tools/shuyuan_status/cross_owner_probe.cpp`（HEAD `35b4c87`，旧 1034 行 / 47,085 B，sha256 `dccbb7df1dd88724c355371d506e06d37d6a4a7ca2e2a82d8dd0a0faecff5a45`）`RunApproveApprovals()` 旧 392–402：
  - 旧 394 `if (!WaitLines(ROOT_TASK_FILE, 4, 10, rootTasks))` —— 在**审批时**重读 `/data/local/tmp/shuyuan_root_task.txt`（目录属主 2000 可写，`ReadOwnedLines` 读侧不查属主），旧 398 `const std::vector<ExpectedLegacyApproval> expected = ExpectedCrossOwnerApprovals(rootTasks);` 用它生成 6 张期望清单。system(1000) 的 `RunRequestApprovals()`（旧 328）读的是**同一份文件**：换成 `[T3,T2,T3,T4]`（T1:=T3）后，system 按换后的表申请 `dispatch:T3` / `finish:T3` / `attach:T3` / `deadline:T3` / `transition:T3` / `deadline:T4`，root 按同一张表生成 6 张预期 → `CheckCrossOwnerApproval` 全过 → `Approve` 全批。
  - 旧 `shuyuan_approver_delay.sh`（旧 39 行 / 1,993 B，`87f2f751ab25e25173592526942c2dfa2e81ae5e317b293522ebb0496838e134`）旧 19–21 把 `--create-root-task` 的 stdout 重定向进 `shuyuan_root_task_stdout.log` 后即丢弃，没有把创建时的任务 id 交回 root 的审批进程；旧 33–34 `--approve-cross-owner --log …` 不带任何任务表参数。
- **动态 PoC（`d1071_verify.sh`，WSL root + g++ 11.4 + dash；旧头 = `git show HEAD:` 的 `approver_gate.h`，新头 = 工作树；各编一份主机模型 `d1071_old_poc.cpp` / `d1071_new_test.cpp`）**：
  - **旧版复现**（`d1071_old_poc` 5 PASS）：把 `ExpectedCrossOwnerApprovals` 喂进被 2000 换过的表 `[T-…-13, T-…-12, T-…-13, T-…-14]` → 6 张预期全命中：`OLD_POC action=dispatch:T-…-13 reason=[]`、`finish:T-…-13 reason=[]`、`deadline:T-…-13 reason=[]`（`old_poc:root_gate_approves_6_of_6` / `old_poc:root_gate_approves_finish_T3_on_root_task` / `old_poc:root_gate_approves_dispatch_T3_on_root_task`）。
  - **新版阻断**（`d1071_new_test` 24 PASS）：同样那 6 张「被换表后的申请」对着 root 捕获的真任务表生成的期望清单 → `finish:T3` / `dispatch:T3` / `deadline:T3` 全部 `reason=[not in root expected system request set]`，只有同时也在真清单里的 `attach:T3` / `transition:T3` / `deadline:T4` 3 张通过（`new:sim_a_granted_3_of_6_only_legit_pairs`）→ `grantedCount(3) != expected.size()(6)`，`approve_expected_complete` 失败、rc 87、不写 OK 标记（`new:sim_a_approve_expected_complete_would_fail_rc87_no_ok_marker`）；未换表正向 6/6（`new:sim_b_legit_requests_granted_6_of_6`）；申请单额外塞 `finish:T3` / `attach:T4` 被拒且不放宽（`new:sim_c_extra_finish_T3_and_attach_T4_refused`）；`ParseRootTaskList` 14 个正 / 负例（空、无标记、3 / 5 个 token、重复、尾随空 token、shell 元字符、空格、两条标记行、空标记、超 200 字符 token 全部拒绝）。
  - **dash 模型**（把真实 `shuyuan_approver_delay.sh` 的 `/system/bin/shuyuan_status`、`/data/local/tmp/` 等路径改写进 `/tmp` + 桩 `shuyuan_status`；11 项）：新脚本 `root_tasks=$(...)` 捕获 `shuyuan_root_tasks=T-11,T-12,T-13,T-14`，虽然桩在 create 后已把磁盘任务表换成 `T-13…`，approve 的 argv 仍是 `--approve-cross-owner --expect-tasks shuyuan_root_tasks=T-11,T-12,T-13,T-14 --log …`；旧脚本模型 approve 是 `--approve-cross-owner --log …`、全程无 `--expect-tasks`；create 后对方预置 `shuyuan_root_task_stdout.log` 符号链接时 `set -C` 让诊断 `printf` 失败（`cannot create … File exists`）但脚本 rc=0、受害文件仍 `VICTIM-ORIGINAL`、approve 仍收到真任务表。
  - **静态**（29 项）：旧审批门 `WaitLines(ROOT_TASK_FILE, 4, 10` 1 处、新 0 处（`WaitLines(ROOT_TASK_FILE` / `ReadLines(ROOT_TASK_FILE` 0）；旧头无 `ParseRootTaskList` / `ROOT_TASKS_MARKER`、新头有；旧 probe `int RunApproveApprovals()` → 新 `int RunApproveApprovals(const std::string& expectTasks)` 且调用点传 `expectTasks`；旧 delay 无 `root_tasks=\$(`、新 1 处；旧 `--approve-cross-owner --log` 1 处 → 新 0、`--expect-tasks "$root_tasks"` 1 处（非注释）；非注释 `>>` 0、`eval` 0；`sh -n` / `bash -n` 通过。
- **CR-044 修复**：
  - `approver_gate.h`（旧 168 行 / 6,455 B，`f3c8c4eff45d75fc8dc845fb61a41e504f5af2d2289ddebe6f1d427c72680b11` → 新 249 行 / 9,503 B，sha256 `484e84f1de5165f1e17359ca0c8facf6b7b6fac8d159a2d17adf9898c7c8124b`，+81）：新增 `ROOT_TASKS_MARKER = "shuyuan_root_tasks="`、`IsSafeTaskIdToken`（非空、≤128、仅 `[0-9A-Za-z._:-]`）、`ParseRootTaskList(text, out)`（逐行找标记行：恰好一条、逗号分隔恰好 4 个合法且互不相同的 token；否则清空 out 返回 false）。
  - `cross_owner_probe.cpp`（旧 1034 行 / 47,085 B，`dccbb7df…5a45` → 新 1052 行 / 48,458 B，sha256 `475c1255352a5947a22ac2f0d533918d7462142eaecf3cbd297f6576de3142a7`，+30/−12）：`RunCreateRootTask` 写完 `ROOT_TASK_FILE` 后把 `shuyuan_root_tasks=<T1>,<T2>,<T3>,<T4>` 打到 stdout（`std::printf("%s%s,%s,%s,%s\n", ROOT_TASKS_MARKER, …)` + `fflush`）；`RunApproveApprovals(const std::string& expectTasks)` 先 `ParseRootTaskList(expectTasks, rootTasks)`，失败即 `refuse approve: missing or invalid --expect-tasks …` 并 `return 86`，`WaitLines(ROOT_TASK_FILE, 4, 10, …)` 整段删除；CLI 新 `--expect-tasks <value>` 并传入 `RunApproveApprovals(expectTasks)`，usage 行更新。
  - `shuyuan_approver_delay.sh`（旧 39 行 / 1,993 B，`87f2f751…e134` → 新 47 行 / 2,810 B，sha256 `74fa57c0fa69a877f31c465f5126dbb029ce31031528f98f9b66706896ea5c13`，+11/−3）：`root_tasks=$(/system/bin/shuyuan_status --create-root-task --log … 2>&1)`（不落盘）；`printf '%s\n' "$root_tasks" > /data/local/tmp/shuyuan_root_task_stdout.log 2>/dev/null || true` 诊断副本（`set -C` 下写失败不阻断）；`--approve-cross-owner --expect-tasks "$root_tasks" --log /data/shuyuan_v2_approver.log`；注释补 D1071 段。
- **修复后验证（`d1071_verify.sh`：84 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 5,520 B，sha256 `0209fb5928810a0f453731d2def297291f63d6613d5d95940d2d22cf5216f988`；`run_host_tests.sh` rc=0）**：环境指纹 2 + 静态 29 + 编译 / 退出码 7 + `d1071_old_poc` 5 + `d1071_new_test` 24 + dash 模型 11 + host 6 = 84；host `security_core_test 232/232`、`admin_plane_policy_test 147/147`、`system_guard_policy_test 165/165`、`pep_contract_test 137/137`、无 FAIL。工作区：`d1071_verify.sh`（496 行 / 25,088 B，`b864ee6beb5ff8ea7ca237bd2c8649d379b9b8429311408fdd844f3c6f5d1e77`）、`d1071_old_poc.cpp`（98 行 / 3,837 B，`2f4cb9feefd92868738ca2f592c91be31cf19f7729f7e01c82c4efc5fdbbe3c7`）、`d1071_new_test.cpp`（171 行 / 7,631 B，`a7912f3ba2a607548076115909b8493c0496d3155b027d6ad6d8c6d14e0575f3`）、`d1071_last_run.txt`（105 行 / 5,520 B，`0209fb59…f988`）。**未重打包下载物、未重编验收镜像**（`shuyuan_status` 镜像内二进制需下次 `system.img` 重打包带入新源码）。
- **去重 / 未清旧账**：旧账 **D1070 残留**（「期望清单锚在 `/data/local/tmp/shuyuan_root_task.txt`——2000 可写，shell(2000) 与 system(1000) 协作可替换清单让 gate 接受非预期申请」，CR-043 边界自记）由本轮 CR-044 收口。未清：D1060 边界（macOS 同 uid 点【准】前换 `.app` 内文件）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + g++ 11.4 + dash 主机模型验证，**未用 OHOS 工具链编译 `cross_owner_probe.cpp` / `status_client.cpp`、未上 QEMU/3A6000 真机、未重打包验收镜像**；旧版复现是主机编译 HEAD 快照的 `approver_gate.h` 纯函数模型（没跑镜像旧二进制）；dash 模型是把真实脚本路径改写到 `/tmp` + 桩 `shuyuan_status`（桩只回显标记行并记 argv），不验证 `shuyuan_status` 真二进制对 `--expect-tasks` 的解析（由 `d1071_new_test` 的 `ParseRootTaskList` + 静态签名检查覆盖）；② 信任锚 = root 自己的 shell 变量与 argv（`/system/bin/shuyuan_approver_delay.sh` 在只读 system 镜像、root:root），不是新的内核强制点——若攻击者能改 root 的脚本 / 进程内存则另当别论（超出本轮威胁模型：2000+1000 两 uid 协作）；③ 2000 换表现在只能让 system 的申请对不上真清单 → `approve_expected_complete` 失败（rc 87）、不写 OK 标记（**DoS**，已测 `sim_a`）；2000 在 rm -f 后预置诊断 stdout 路径的符号链接仍只是让诊断副本写失败（`set -C`，已测，不阻断审批）；④ `/data` 根 0775 system 可写，system 仍可塞满 64 张待审批表 / 删申请单做 DoS（未变）；`--approve <id>` 单张确认路径不走本门（未变）；结构化通道仍以申请单文件第一行 taskId 为绳（已核对凭证绑定 taskId == 该行，未变）；⑤ `ROOT_TASK_FILE` 仍由 `--create-root-task` 写出、仍被 system 侧（`--cross-owner-probe` / `--request-cross-owner-approvals` / TTL 探针）读取作为「要申请哪 6 张」的来源——它只是 system 的申请清单，不再是 root 的信任锚；⑥ 真机 toybox `sh` 上的 `$(...)` + `set -C` 组合未测（dash / bash 已测）。

## CR-045：root 令终服务 WAL 落在 system(1000) 可写目录，裸 open() 跟随符号链接——任意 root 文件被截断 / 覆写 + 预置「WAL」被回放（D1072，2026-12-25，新挖）

- **类别 / 定级**：CWE-59（Improper Link Resolution Before File Access：跟随符号链接）/ CWE-367（TOCTOU）/ CWE-732（关键资源权限过宽：`/data/shuyuan` 0775 `system:system`）｜**高 · 条件性 · 本地 · uid 1000（system）可达**：前置 = `lingzhong_service` 以 root 运行（CR-024）、首选 WAL 目录 `/data/shuyuan` 由 system(1000) 拥有且 0775（`shuyuan_token_init.cfg` / `shuyuan_native.cfg` 的 `mkdir /data/shuyuan 0775 system system`），system(1000) 可在其中建 / 删 / 换目录项。实害 = ① 任意 root 属主、末字节非 `\n` 的文件被 `ftruncate`（截到最后一个 `\n`+1，全文无换行截成 0），截空后 `OpenWal` 返回 OK 并被当 WAL 持续追加（`SHUY1` / `SHUYR1` 行覆写原文件）；② `.compact` 抢建符号链接时 `Compact()` 用 `O_TRUNC` 把任意 root 文件整文件覆写成 WAL 快照，且 `rename` 后主 WAL 路径变成该符号链接；③ 预置「属主 1000 的普通文件 + 合法 WAL 内容」被 root 当自己的账本重放（伪造任务记录 / 资源租约 units，突破 CR-024 令终账本的信任边界）。条件：app(2000) 不在攻击面（`/data/shuyuan` 0775、owner system → other 只读）；需 uid 1000 进程 + 令终服务（重）启动或显式 `Compact()` / `RestoreWalFile` 路径。
- **位置**（HEAD `380fd47`；`lingzhong_service.cfg` `uid: root`；`lingzhong_service.cpp` `CLOSURE_WAL_PATHS[0] = "/data/shuyuan/closure.wal"`、`RESOURCE_WAL_PATHS[0] = "/data/shuyuan/resource.wal"`）：
  - `src/foundation/shuyuan/lingzhong/closure/src/shuyuan_task_closure.cpp`（旧 1213 行 / 38,342 B，sha256 `505092fad32c5d3d0b9cc14c637a2ba45b2c2463dfd5b65850f23901c5794b5f`）：旧 532 `open(walPath.c_str(), O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC, 0600)`（`TaskLedger::OpenWal`，无 `O_NOFOLLOW` / 无 `fstat` 属主校验）；`LoadLocked` 旧 738 `ReadFdContents(walFd_, content)`，旧 742–751 尾行无换行 → 旧 747 `ftruncate(walFd_, validBytes)`（`validBytes = (lastNewline == npos) ? 0 : lastNewline + 1`）→ 截空后 `ParseWalContent("")` 通过、`OpenWal` 返回 `SHUYUAN_OK`；旧 598 `ValidateWalFile` 的 `open(path, O_RDONLY | O_CLOEXEC)`；旧 377/381 `CopyFileContents` 的 `open(from, O_RDONLY|O_CLOEXEC)` 与 `open(to, O_CREAT|O_TRUNC|O_WRONLY|O_CLOEXEC, 0600)`；旧 793–794 `CompactLocked` 的 `open(tmpPath, O_CREAT | O_TRUNC | O_RDWR | O_APPEND | O_CLOEXEC, 0600)`（`tmpPath = walPath_ + ".compact"`，旧 822 `rename(tmpPath, walPath_)`）。
  - `src/foundation/shuyuan/lingzhong/closure/src/shuyuan_resource_ledger.cpp`（旧 787 行 / 23,932 B，sha256 `43f7f60a6d7d3cb6df7a1e01e1a2c5506cb1ec72535a13b63fc5643b771bdcd2`）：旧 265 `ResourceLedger::OpenWal` 同一行裸 `open(walPath…)`；旧 416–417 `CompactLocked` 裸 `open(tmpPath, O_CREAT | O_TRUNC | O_RDWR | O_APPEND | O_CLOEXEC, 0600)`；`LoadLocked` 旧 512–519 同样的「尾行无换行 → 旧 485 `ftruncate`」，资源租约可被伪造回放。
  - 服务身份与目录：`src/foundation/shuyuan/lingzhong/services/src/lingzhong_service.cpp`（注释 85–86 行自述 `/data/shuyuan` 由 `system(1000)` 拥有、`/data/service/el1/public` 是 root 0711）；`src/foundation/shuyuan/init/shuyuan_token_init.cfg:5` 与 `scripts/loongarch/shuyuan_native.cfg:43` 的 `mkdir /data/shuyuan 0775 system system`（CR-038 边界已记 `/data/shuyuan` 仍 0775 system:system）。
- **动态 PoC（`d1072_verify.sh`，WSL root + g++ 11.4 + `setpriv` 切 uid 1000；旧 = `git show HEAD:` 快照源码，新 = 工作树；同一份 `d1072_old_poc.cpp` 驱动两份模型；`$D/dev` = 0775 `1000:1000` 模拟 `/data/shuyuan`，`$D/root` = 0700 root 放受害文件，攻击侧一律 `setpriv --reuid=1000 --regid=1000 --clear-groups`）**：
  - **旧版复现（HEAD `380fd47`，22 PASS）**：A. task 符号链接 `closure.wal -> root 37 B 无换行文件`：`open_rc=0 wal_open=1`、`create_rc=0 size=1`、受害文件前 5 字节 `SHUY1`、原内容消失（37 → 93 bytes）；B. 资源符号链接 `resource.wal -> root 无换行文件`：`open_rc=0 wal_open=1`、`acquire_rc=0 units=7 size=1`、前 6 字节 `SHUYR1`；C. root 自建 `closure.wal`（root 0600）后 1000 抢建 `closure.wal.compact -> 受害 root 文件`：`compact_rc=0 size=2`、受害文件被覆写为 WAL 快照（前 5 字节 `SHUY1`、原内容消失）、`closure.wal` 被换成指向受害文件的符号链接；D. 1000 属主 0644 普通文件（合法 WAL）分别作 `closure.wal` / `resource.wal`：`open_rc=0 wal_open=1 size=1 get_rc=0 state=CREATED` / `units=7`（root 回放对方伪造账本）。
  - **修复后阻断（工作树，43 PASS）**：A′/B′ 符号链接 WAL → `open_rc=-9 wal_open=0`、无 `create` 行、受害文件摘要 / 内容不变、符号链接仍在（未 `unlink` 对方路径）；C′ `.compact` 符号链接 → `compact_rc=-9 size=2`、受害文件摘要 / 首行不变、`closure.wal` 仍是普通文件、`.compact` 符号链接仍在、WAL 重开 `size=2 get_rc=0 state=CREATED`；C2′ `.compact` 换成 1000 属主普通文件 → `compact_rc=-9`、对方文件仍在（未 `unlink`、仍属主 1000）、WAL 完整；D′ 1000 属主 WAL → `open_rc=-9 wal_open=0 size=0 get_rc=-2 state=-`、对方文件摘要不变（resource 同：`units=0`）；H′ 硬链接变体（root 文件 `ln` 成 `closure.wal`，属主 root、`nlink=2`）→ `open_rc=-9`（`st_nlink == 1` 守卫）、受害文件不变；E1–E3 正向对照：root 私有目录 / 0775 `1000:1000` 共享目录新建 WAL → `open_rc=0 wal_open=1`、新 WAL `0 600 1`、重开 `size=1 get_rc=0 state=CREATED`、无抢占时 `Compact` `compact_rc=0 size=2`、`.archive.1` 为 root 0600 普通文件、资源 `acquire_rc=0 units=7 size=1` + `compact_rc=0`。
  - **静态（26 项）**：旧两文件 `O_NOFOLLOW` 0、`geteuid` 0、`FdIsTrustedWalFile` 0；旧 task / resource 裸 `open(walPath…)` 各 1；旧 task / resource 裸 `.compact` `O_TRUNC` 各 1；旧 task `ValidateWalFile` 裸 `O_RDONLY` 1、`CopyFileContents` 裸 in/out 1/1；新 task `FdIsTrustedWalFile` 定义+5 调用=6、resource 定义+2 调用=3；新 task `O_NOFOLLOW` 10 行、resource 6 行；新 `OpenWal` 带 `O_NOFOLLOW` 各 1、旧式裸 open 0；新 `ValidateWalFile` / `CopyFileContents` in+out / `CompactLocked` 两行 open 均带 `O_NOFOLLOW`；新两文件 `S_ISREG && uid == ::geteuid()` 与 `(st_mode & (S_IWGRP | S_IWOTH)) == 0 && st_nlink == 1` 各 1；新 task 拒绝分支 `if (!FdIsTrustedWalFile(` 5 处、resource 2 处；`unlink(tmpPath)` 仍各 1 处（拒绝分支不 unlink 对方路径）。
- **CR-045 修复**：
  - `shuyuan_task_closure.cpp`（旧 1213 行 / 38,342 B，`505092fa…4b5f` → 新 1259 行 / 40,389 B，sha256 `9299d4a295ea97e50aceefd9a1ee346c97342e8734f1030a363fa006ef269ad3`，+52/−6）：文件头补 `#ifndef O_NOFOLLOW` 保护；匿名命名空间新增 `FdIsTrustedWalFile(int fd)`（新 321，`fstat` 后要求 `S_ISREG(info.st_mode)`、`info.st_uid == ::geteuid()`、`(info.st_mode & (S_IWGRP | S_IWOTH)) == 0`、`info.st_nlink == 1`）；`OpenWal`（新 564）、`ValidateWalFile`（新 634）、`CopyFileContents`（in 新 397 + out 新 405）、`CompactLocked`（新 835–836）共 5 处 open 加 `O_NOFOLLOW` 并在 open 成功后校验，失败 close 后返回 `SHUYUAN_ERR_IO` / false；`CompactLocked` 拒绝时不 `unlink(tmpPath)`、`CopyFileContents` 的 out 拒绝时不 `unlink(to)`（不碰不属于自己的 inode）。
  - `shuyuan_resource_ledger.cpp`（旧 787 行 / 23,932 B，`43f7f60a…dcd2` → 新 818 行 / 25,446 B，sha256 `a4c27e00cbafd1926a9df8ad7df44fef9bc7a58d06efce07709e8c917fda7317`，+34/−3）：同一份 `FdIsTrustedWalFile`（新 148）+ `O_NOFOLLOW` 保护；`OpenWal`（新 286）、`CompactLocked`（新 443–444）共 2 处 open 加 `O_NOFOLLOW` 并校验。`git diff --stat`：2 源文件 +86/−9。
- **修复后验证（`d1072_verify.sh`：106 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 7,230 B / 118 行，sha256 `c19638fcb781692c9916370ebdc47e6902b4df59b9dbbbdaa33223803c7c1c85`）**：环境指纹 3 + 静态 26 + 编译（`-Wall -Wextra -Werror`，旧 / 新两份模型）4 + 旧 HEAD 快照 PoC 22 + 新树阻断 / 正向 43 + host 8 = 106；host `closure/tests/run_host_tests.sh` rc=0：`closure-test 202/202`、`lingzhong-input 19/19`、`lingzhong-write 20/20`、`resource-policy 54/54`、19 个 WAL 故障注入模式（`LD_PRELOAD` 部分写 / `fsync` / `rename` / 父目录 `fsync` / 归档 / 恢复）全 PASS、无 FAIL、`git diff --check` 干净。工作区：`d1072_verify.sh`（307 行 / 22,517 B，`4593df72309304220b4aa799bb43a4064265cab534dc181d03c806c1acf3f8da`）、`d1072_old_poc.cpp`（147 行 / 5,107 B，`7fa33e5b1e86428e10ca2d977ba8c7662e2014d60699aac9d1eac69da16db678`）、`d1072_last_run.txt`（118 行 / 7,230 B，`c19638fc…1c85`）。**未用 OHOS 工具链编译 `lingzhong_service` / closure、未重编验收镜像、未上 QEMU/3A6000 真机**。
- **去重 / 未清旧账**：本轮为**新挖**（`git log` 检 closure 两文件近 8 次提交与 17 号文档，此前无 WAL 符号链接条目）；非旧账收口。未清沿用：D1060 边界（macOS 同 uid 点【准】前换 `.app` 内文件）、D1061 边界（Linux 同 uid 点【准】前换 app；pkexec 框显示 `/bin/bash`；umask 002 的 775 目录 E10）、D1061 自记（`--verify-py` 直调视为合法 root 行为）、D864（`file.read` label 由调用方自报）。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + g++ 11.4 + `setpriv` 主机模型验证，**未用 OHOS 工具链编译 `lingzhong_service` / closure、未上 QEMU/3A6000 真机、未重打包验收镜像**；旧版复现是主机编译 HEAD 快照 closure 源码（没跑镜像旧二进制 / 真 `lingzhong_service`），设备侧目录 / 属主用 `/tmp` 下 0775 `1000:1000` 目录 + `setpriv` 模拟（非 SELinux 标签环境，**未验 SELinux AVC**）。② 修的是**末级路径的符号链接 / 属主 / 硬链接**信任：`/data/shuyuan` 本身仍 0775 `system:system`（CR-038 已记），system 仍可删除 / 换掉 root 建的 `closure.wal`、抢建 `.compact` / `.archive.N`、或把 `/data/shuyuan` 目录项换掉（若 `/data` 根可被 system 改写目录项）→ 只余 DoS（压缩失败 → WAL 持续增长；删 WAL / 换目录 → 重启回落新账本 / 记忆丢失）；本轮**未改目录属主 / 权限，不声称防住目录级替换**。③ 拒绝后行为：路径 1 `/data/shuyuan/closure.wal` 失败即回退路径 2 `/data/service/el1/public/...`（父目录 root 0711）、路径 3 `/data/local/tmp/...`（依赖 sticky bit 保护 root 名）；全部失败 → memory-only degraded。升级自旧镜像时遗留的 `system(1000)` 属主 `/data/shuyuan/*.wal` 会被拒（fail-closed，旧账本不重放，回退下一路径）。④ `CopyFileContents` 的 `to` / `CompactLocked` 的 `.compact` 若被抢建成 1000 属主普通文件，`open(O_CREAT|O_TRUNC)` 会先把**对方自己的**文件截为 0 再被 `fstat` 拒绝（不 `unlink`、不写内容）——对方可截断自己的文件，不构成越权。⑤ 未验：`/data/shuyuan` 真正 SELinux 上下文 / `restorecon` 后 `system` 是否仍有写权限、真实 `uid: root` 下 `FdIsTrustedWalFile` 的 `geteuid()==0` 分支只在主机以 root 跑过（未在设备上以 root 服务验证）。

## CR-046：验收镜像以 root 运行的 shuyuan_demo_client 在 system(1000) 可写 /data 根按路径 fopen("w") 写标记 + chmod(path, 0644)——符号链接让 root 截断 / 覆写任意文件并被改成 0644（D1073，2026-12-25，新挖）

- **类别 / 定级**：CWE-59（Improper Link Resolution Before File Access：跟随符号链接）/ CWE-367（TOCTOU）/ CWE-732（关键资源权限过宽：`/data` 根 0771 `system:system`）｜**高 · 条件性 · 本地 · 仅 loongarch 验收探针路径**：前置 = `shuyuan_demo_client` 以 root 运行（`scripts/loongarch/shuyuan_native.cfg` L15 / L19 `shuyuan_demo_native` `uid: root`；`scripts/loongarch/shuyuan_verify.cfg` L9 `uid: root` 起 `/system/bin/sh /system/bin/shuyuan_verify.sh`，`shuyuan_verify.sh:31` 以 root 跑 `/system/bin/shuyuan_demo_client`），且 `/data` 根 `chown system system /data; chmod 0771 /data`（`45-真机试跑前系统预检报告.md:66`）→ system(1000) 可在 `/data` 根建 / 换目录项。实害 = ① system 预置 `/data/shuyuan_demo_task.txt -> 任意 root 文件`：root `std::fopen(path, "w")` 截断并写入任务 ID（任意 root 文件被覆写）；② `done.txt` / `close_probe.txt` 同法截断覆写后还被 `chmod(path, 0644)` 改成全局可读（原 0600 root 文件被降密）；③ 悬空链接 → root 在任意路径新建 root 属主文件（内容 `T-DEMO-OLD-1\n` 等）；④ 读侧 `/data/local/tmp/shuyuan_guard_task.txt` 属主 2000（shell）可写：换成指向 root 可读文件的链接 → root 把该文件首 token 读进 `0644` 的 close_probe 标记；⑤ 读侧路径换成 FIFO → root 阻塞在 `fopen(path, "r")`（验收脚本 `shuyuan_verify.sh` 被卡住）。条件：`shuyuan_demo_test` 族 x86 验收流以 uid 1000 跑 demo（`evidence/2026-12-15-system-close-acl/qemu-boot-close_acl29.log:969`），不受影响；app(2000) 对 `/data` 根只有 `--x`，写入面是 system(1000)。
- **位置**（HEAD `9629ef5`；`src/foundation/shuyuan/tools/shuyuan_demo_client/demo_client.cpp` 旧 303 行 / 12,326 B，sha256 `4dd6f0ee22834ebfcded0a2efce8c4156ede8466582ca285cf8decfd99ac26ff`）：
  - 旧 L143–147 `std::FILE* taskFile = std::fopen("/data/shuyuan_demo_task.txt", "w")` + `std::fprintf(taskFile, "%s\n", taskId.c_str())`（task 标记，无 chmod）；
  - 旧 L235–241 `std::fopen("/data/shuyuan_demo_done.txt", "w")` + `std::fprintf(doneFile, "%s uid:%d state:%s\n", …)` + 旧 L240 `(void)chmod("/data/shuyuan_demo_done.txt", 0644)`；
  - 旧 L271–285 `while (std::chrono::steady_clock::now() < probeDeadline) { std::FILE* taskFile = std::fopen("/data/local/tmp/shuyuan_guard_task.txt", "r"); … std::fscanf(taskFile, "%255s", taskBuf) … }`（读侧，`/data/local/tmp` 属主 2000 可写）；
  - 旧 L293–298 `std::fopen("/data/shuyuan_demo_close_probe.txt", "w")` + `std::fprintf(probeFile, "ret=%d task=%s\n", …)` + 旧 L297 `(void)chmod("/data/shuyuan_demo_close_probe.txt", 0644)`；
  - 身份 / 权限来源：`scripts/loongarch/shuyuan_native.cfg` L15 / L19（`shuyuan_demo_native` `uid: root`）、`scripts/loongarch/shuyuan_verify.cfg` L4–12（`shuyuan_verify` `uid: root`，`/system/bin/sh /system/bin/shuyuan_verify.sh`）、`scripts/loongarch/shuyuan_verify.sh:31`（`/system/bin/shuyuan_demo_client > /data/shuyuan_demo.log 2>&1`）、`45-真机试跑前系统预检报告.md:66`（init `chown system system /data; chmod 0771 /data`）；`src/foundation/shuyuan/tools/shuyuan_demo_client/BUILD.gn` 旧 sha256 `4f1080944e770cad6bbf48ad9f1429b8734567d78c8dc124e7160edc491c0209`（`include_dirs` 无 `tools/shuyuan_status`）。
- **动态 PoC（`d1073_verify.sh`，WSL root + g++ 11.4 + `setpriv` 切 uid 1000；旧 = `git show HEAD:` 快照 `demo_client.cpp` + `d1073_old_poc.cpp`（逐字复刻旧 L143 / L235 / L273 / L293 的 fopen / fprintf / fscanf / chmod 序列）；新 = 从工作树 `demo_client.cpp` 抽出的真实 helper 文本（`WriteMarkerFile` / `ReadGuardTaskFile`）+ 工作树真实 `shuyuan_safe_file.h` + `d1073_new_main.cpp` 驱动，`-Wall -Wextra -Werror`；`$D/sb/dev` = 0775 `1000:1000` 模拟 `/data` 根，`$D/sb/localtmp` = 0775 `1000:1000` 模拟 `/data/local/tmp`，`$D/sb/root` = 0700 root 放受害文件，攻击侧一律 `setpriv --reuid=1000 --regid=1000 --clear-groups`）**：
  - **旧版复现（HEAD `9629ef5`，22 PASS）**：old-1 `task.txt` 符号链接 → `written=1`、root 0600 受害文件被截断为 `T-DEMO-OLD-1`、sha 变、权限仍 `0 600`；old-2 `done.txt` 符号链接 → `written=1`、受害文件变 `T-DEMO-OLD-1 uid:0 state:done` 且被 `chmod` 成 `0 644`；old-3 `close_probe.txt` 符号链接 → `written=1`、受害文件变 `ret=-4 task=T-1` 且 `0 644`；old-4 悬空链接 → `written=1`、root 在链接目标处新建 `T-DEMO-OLD-1` 属主 0 文件；old-5 读侧符号链接 → `read=1`、root 0600 受害文件首 token `GUARD-SECRET-TOKEN-7f3a` 被读出；old-6 读侧 FIFO → `timeout 3` 杀，`rc=124`（root 阻塞）；old-7 / old-8 正常路径写 done 标记（`0 644`）/ 读 `T-GUARD-2000` 正常。
  - **修复后阻断（工作树，49 PASS）**：new-1 / new-2 / new-3 三个标记符号链接 → `written=0`、`errno=40`（ELOOP）、受害文件 sha 与 `0 600` 不变、符号链接原样保留；new-4 悬空链接 → `written=0`、目标未创建、悬空链接未被替换；new-5 属主 1000 的普通文件（0640）→ `written=0`、`errno=1`（EPERM）、内容 / 属主 / 权限不变；new-6 root 属主硬链接 `nlink=2` → `written=0`、`errno=1`、受害文件不变；new-7 FIFO → `rc=0` 不阻塞、`written=0`、`errno=6`（ENXIO）；new-8 目录 → `written=0`、`errno=21`（EISDIR）；new-9 正常 task 标记 → `written=1`、`0 644 1`；new-10 预置 root 0600 的 done 标记 → `written=1`、同一已复核 fd 上 `fchmod` 成 `0 644`；new-11 读侧符号链接 → `read=0`、token 为空、输出不含 `GUARD-SECRET`；new-12 正常读（前导空白 + 多 token）→ `read=1`、`T-GUARD-2000`；new-13 70,002 字节文件 → `read=0`（超 64 KiB 上限）；new-14 读侧 FIFO → `rc=0`、`read=0`；new-15 读侧目录 → `read=0`；new-16 uid 1000 自写 done → `written=1`、`1000 644`、`uid:1000`。
  - **静态（21 项）**：旧 `std::fopen` 4、`std::fscanf` 1、按路径 `(void)chmod` 2、`std::fprintf` 3、`O_NOFOLLOW` / `fchmod` / `OpenOwnedRegularFile` / `ReadOwnedLines` 全 0、无 `shuyuan_safe_file.h`；新代码行 `std::fopen` 0、`std::fscanf` 0、按路径 `(void)chmod` 0、`std::fprintf` 1（仅 `WriteMarkerFile` 内）、`#include "shuyuan_safe_file.h"` 1、`OpenOwnedRegularFile(path, true)` 1、`ReadOwnedLines(path)` 1、`fchmod(fileno(fp), 0644)` 1、`WriteMarkerFile(` 4（定义 + 3 调用）、`ReadGuardTaskFile(` 2（定义 + 1 调用）、三个标记路径各 1、读侧路径 1；旧 `BUILD.gn` 无 `tools/shuyuan_status`、新 1 处且紧跟 `heming/interfaces/innerkits/include`（位于 `shuyuan_demo_client` 目标内）；`shuyuan_safe_file.h` sha 与 HEAD 一致（未改）。
- **CR-046 修复**：
  - `demo_client.cpp`（旧 303 行 / 12,326 B，`4dd6f0ee…26ff` → 新 340 行 / 14,642 B，sha256 `0b0807d197cdc28bf56dbbb4b60ca27f965a5d8554017db37e950ed1a3fbe7a7`，+64/−27）：includes 加 `<cerrno>` / `<vector>` / `"shuyuan_safe_file.h"`（L41）；匿名命名空间新增 `WriteMarkerFile(const char* path, const std::string& text, bool worldReadable)`（L111：`std::FILE* fp = OpenOwnedRegularFile(path, true)` → `std::fprintf` → `std::fflush` → `worldReadable` 时 `fchmod(fileno(fp), 0644)`（L121）→ `std::fclose`；失败 `std::printf("[shuyuan-demo] marker %s not written (errno=%d)\n", …)` 返回 false）与 `ReadGuardTaskFile(const char* path, std::string& taskId)`（L128：`ReadOwnedLines(path)` → 首行首个空白分隔 token，≤255 字节，空则 false）；旧 L143–147 换 L195 `(void)WriteMarkerFile("/data/shuyuan_demo_task.txt", taskId + "\n", false);`；旧 L235–241 换 L284–286 `WriteMarkerFile("/data/shuyuan_demo_done.txt", taskId + " uid:" + std::to_string(getuid()) + " state:" + status + "\n", true)`；旧 L271–285 循环体换 L320 `if (ReadGuardTaskFile("/data/local/tmp/shuyuan_guard_task.txt", guardTask)) { break; }`（保留 500 ms 睡眠与 `probeDeadline`）；旧 L293–298 换 L333–335 `WriteMarkerFile("/data/shuyuan_demo_close_probe.txt", "ret=" + … + " task=" + guardTask + "\n", true)`。写失败 / 读不到只跳过旁路标记，不改退出码（与原语义一致）。
  - `BUILD.gn`（旧 sha `4f108094…0209` → 新 93 行 / 3,937 B，sha256 `7a5f81d5b123630b9e7b2a605a3fbccd1b0c40ef6a0d9e45cdd5eba2b0cf7d4b`，+2）：`ohos_executable("shuyuan_demo_client")` 的 `include_dirs` 在 `"//foundation/shuyuan/heming/interfaces/innerkits/include",`（L16）后加注释与 `"//foundation/shuyuan/tools/shuyuan_status",`（L17–18）。`git diff --stat`：2 文件 +66/−27。
- **修复后验证（`d1073_verify.sh`：111 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 7,093 B / 123 行，sha256 `84cebfff2bcc871961b6a80be1c4627fa827c880a3b732b9c613cee6a6ab8e05`）**：环境 7 + 静态 21 + 编译 4（`-Werror` 零告警，旧 / 新两份模型）+ 旧 HEAD 快照模型 22 + 新模型 49 + host 8 = 111；host `closure/tests/run_host_tests.sh` rc=0：`closure-test 202/202`、`lingzhong-input 19/19`、`lingzhong-write 20/20`、`resource-policy 54/54`、19 个 WAL 故障注入模式全 PASS、无 FAIL、`git diff --check` 干净。工作区：`d1073_verify.sh`（319 行 / 22,104 B，`6a09cd9af8256bf4a76b8ee43e5758b26ad70e736b4c529a30b959e71feaf3f7`）、`d1073_old_poc.cpp`（73 行 / 2,489 B，`3412945c6f7014cf84afa4400a2bcd5a2ddc90d0977d95d9df7e77ba42c524b4`）、`d1073_new_main.cpp`（35 行 / 1,390 B，`78e9c818749e2e4d4b60098de67fc4e3e33893b4e4ab90ce5c0137a93ca5622c`）。**未用 OHOS 工具链编译 `shuyuan_demo_client`、未重编验收镜像、未上 QEMU/3A6000 真机**。
- **去重 / 未清旧账**：本轮为**新挖**（`git log` 与 17 号文档 CR-043 / CR-044 / CR-045 段此前均无 `demo_client` 符号链接条目；CR-043 只改了 `cross_owner_probe.cpp` / `approval_probe.cpp` / `status_client.cpp`）。未清沿用：D1060 边界、D1061 边界与自记、D864。**新记未清**：`scripts/loongarch/shuyuan_verify.sh`（root 起）多处 `> /data/shuyuan_selinux.log` / `>>` / `> /data/shuyuan_status.log` / `> /data/shuyuan_demo.log`（L13 / L15 / L17 / L18 / L22 / L24 / L28 / L29 / L31 / L32）同样是 root 的 shell 重定向，会跟随 system 可写 `/data` 根里预置的符号链接（同 CR-043 类型），本轮未纳入，留待下一轮按 `set -C` / 句柄级方式收口。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + g++ 11.4 + `setpriv` 主机模型验证，**未用 OHOS 工具链编译 `shuyuan_demo_client`、未上 QEMU/3A6000 真机、未重打包验收镜像**；旧版复现是 `d1073_old_poc.cpp` 逐字复刻旧代码 syscall 序列（`fopen("w")`+`fprintf`+`chmod`；`fopen("r")`+`fscanf("%255s")`）的模型（非镜像旧二进制）；新版是「抽取真实 helper 文本 + 真实 `shuyuan_safe_file.h`」的模型（未连 OHOS IPC / `iface_cast`，main 其余部分未编译）。② 场景目录 `/tmp` 下 0775 `1000:1000` 模拟 `/data` 根（设备上是 `0771 system:system`，属主可写语义一致），**未验 SELinux AVC**；`/data/local/tmp` 设备属主 2000、主机用 1000 代（同为「非 root 可写」）。③ 未改 `/data` 根权限：system 仍可删 / 换 root 的 `shuyuan_demo_*.txt` 标记文件、抢建同名条目 → 新代码 fail-closed（拒写 / 读不到）只余 DoS（验收标记缺失，不影响主链路退出码）。④ 读侧 `ReadOwnedLines` 不校验属主（与 CR-043 留下的口径一致）：system 仍可写一个合法普通文件喂任意任务 ID 给 `UpdateTaskStatus(id, "done")`（demo 的顶层 `guardTask` 信任问题），本轮只封「符号链接 / FIFO / 超大文件」的越界读取。⑤ `shuyuan_verify.sh` 的 shell 重定向未修（见上）。⑥ 未验：真实 loongarch 镜像里 `shuyuan_verify.cfg` 起 `shuyuan_demo_client` 时 SHUYUAN 的 SELinux 域与 `/data` 根写权限（脚本与 cfg 是本次静态读出的依据）。

## CR-047：验收镜像以 root 运行的 shuyuan_verify.sh 在 system(1000) 可写 /data 根用 `>` / `>>` 写三份日志——符号链接让 root 截断 / 追加覆写任意文件、悬空链接新建、预置 FIFO 阻塞（D1074，2026-12-25，收口 CR-046 新记未清）

- **类别 / 定级**：CWE-59（Improper Link Resolution Before File Access：跟随符号链接）/ CWE-367（TOCTOU）/ CWE-732（关键资源权限过宽：`/data` 根 0771 `system:system`）｜**高 · 条件性 · 本地 · 仅 loongarch 验收探针路径**：前置 = `scripts/loongarch/shuyuan_verify.cfg` L9 `"uid": "root"`、L5–8 `path` = `/system/bin/sh /system/bin/shuyuan_verify.sh`（`scripts/qemu-smoke-test-loongarch.sh` L381 / L383 注入进 QEMU 验收镜像的 userdata/system），且 `/data` 根 `chown system system /data; chmod 0771 /data`（`45-真机试跑前系统预检报告.md:66`）→ system(1000) 可在 `/data` 根建 / 换目录项。实害 = ① system 预置 `/data/shuyuan_selinux.log` / `shuyuan_status.log` / `shuyuan_demo.log` 指向任意 root 文件：旧脚本 `>` 先截断、`>>` 续写 → selinux 日志（`enforce=` / `ls -l` / `config=` / 5 行 `pid=`）整份写进受害文件，status / demo 日志（`shuyuan_status` / `shuyuan_demo_client` 输出 + `status_rc=` / `demo_rc=`）覆写受害文件；② 悬空链接 → root 在链接目标处新建 root 属主 0644 文件；③ 预置 FIFO → root 的 `>` 阻塞在 open（验收脚本卡死，冒烟假失败）；④ 属主 1000 的普通文件被 root 截断重写。条件：`shuyuan_verify.sh` 是 loongarch QEMU 冒烟的一次性验证脚本（`shuyuan_verify.cfg` 不在发布镜像），x86 验收流不受影响。
- **位置**（HEAD `b592950`；`scripts/loongarch/shuyuan_verify.sh` 旧 36 行 / 1,554 B，sha256 `9730efcd1002e298fc5639b0140097788d4381708a8e43ce12d60b660aaf2296`）：
  - 旧 L12–16 `echo "enforce=$(cat /sys/fs/selinux/enforce)" > /data/shuyuan_selinux.log` / `echo "enforce=none" > /data/shuyuan_selinux.log`；
  - 旧 L17 `ls -l /system/etc/selinux/targeted/policy/ >> /data/shuyuan_selinux.log 2>&1`；旧 L18 `echo "config=$(cat /system/etc/selinux/config 2>/dev/null)" >> /data/shuyuan_selinux.log`；
  - 旧 L19–26 服务循环里 L22 / L24 `echo "$s pid=…" >> /data/shuyuan_selinux.log` / `echo "$s pid=none" >> /data/shuyuan_selinux.log`；
  - 旧 L28–29 `/system/bin/shuyuan_status > /data/shuyuan_status.log 2>&1` + `echo "status_rc=$?" >> /data/shuyuan_status.log`；
  - 旧 L31–32 `/system/bin/shuyuan_demo_client > /data/shuyuan_demo.log 2>&1` + `echo "demo_rc=$?" >> /data/shuyuan_demo.log`；
  - 身份 / 权限来源：`scripts/loongarch/shuyuan_verify.cfg` L9（`"uid": "root"`，L5–8 `path` 起 `/system/bin/sh /system/bin/shuyuan_verify.sh`）、`45-真机试跑前系统预检报告.md:66`（init `chown system system /data; chmod 0771 /data`）、`scripts/qemu-smoke-test-loongarch.sh` L327–328 / L381 / L383（注入 `verify.cfg` / `verify.sh`）、L389（清旧三份日志）、L421–426（`debugfs_extract_file` 取回三份日志）、L482–503（grep `summary=5/5 ready` / `status_rc=0([^0-9]|$)` / `demo_rc=0([^0-9]|$)`）。
- **动态 PoC（`d1074_verify.sh`，WSL root + dash 0.5.11（`/bin/sh -> dash`）+ bash；旧 = `git show HEAD:` 快照、新 = 工作树文件，同一套路径改写：`/data/` → `$SB/dev/`、`/system/bin/shuyuan_status|shuyuan_demo_client` → `$D/bin/stub_status|stub_demo`、`sleep 25` → `sleep 0`；`$D/sb/dev` = 0775 `1000:1000` 模拟 `/data` 根，`$D/sb/root` = 0700 root 放 root 0600 受害文件；攻击侧一律 `setpriv --reuid=1000 --regid=1000 --clear-groups`）**：
  - **旧版复现（HEAD `b592950`，19 PASS）**：old-1 dash 三链接 → 三个 root 0600 受害文件 sha 全变（selinux 首行 `enforce=none`、`config=` 1 条、`pid=none` 5 行；status 含 `summary=5/5 ready`、末行 `status_rc=0`；demo 含 `task closed, final=done`、末行 `demo_rc=0`），属主 / 权限仍 `0 600`，三链接原样保留；old-2 悬空链接 → root 新建属主 0 的 `created_by_root`（末行 `demo_rc=0`）；old-3 status 位置预置 FIFO → `timeout 4` 杀 `rc=124`（root 阻塞）；old-4 `>` 截断 `ORIG-LINE-DO-NOT-TOUCH` 后 `>>` 追加 5 行 `pid=none`，末行 `jingzhi_service pid=none`；old-5/6 bash 同型（status 受害覆写、demo FIFO `rc=124`）。
  - **修复后（工作树，52 PASS）**：new-1 dash 三链接 → rc=0、三受害文件 sha 与 `0 600` 不变、三份日志是 `rm -f` 后新写的普通文件 `0 644`、内容口径不变（`enforce=none` / `config=` 1 条 / `pid=none` 5 行 / `sa=9901 present=1 ready=1 ret=0` / 末行 `status_rc=0` 且匹配 `status_rc=0([^0-9]|$)` / `collab dispatched: C-1` / 末行 `demo_rc=0` 且匹配 `demo_rc=0([^0-9]|$)`）；new-2 悬空链接 → 目标未创建、日志换普通文件；new-3 预置 FIFO → `rm -f` 清掉、rc=0、日志普通文件；new-4 上一把 root 0600 旧日志 → `rm -f` 重建 `0 644`、`STALE-LINE` 不在；new-5 属主 1000 普通文件（0640）→ 重建属主 0、`ATTACKER-OWN` 不在；new-6 预置目录 → `rm -f` 删不掉、`>` EISDIR 失败但不阻塞、脚本继续、后续 demo 日志照写（末行 `demo_rc=0`）；new-7 干净基线 rc=0；new-8/9/10 bash 同型（三链接受害不变 / FIFO 清掉 / 干净基线含 `summary=5/5 ready`、`status=done final=done`）；new-11 失败桩 `exit 3` / `exit 7` + stderr → 末行 `status_rc=3` / `demo_rc=7`、`status-boom-err` / `demo-boom-err` 仍被 `2>&1` 收进日志；new-12 预置符号链接 → `/dev/null` 被 `rm -f` 清掉、日志普通文件。静态 21：旧 `>` 4 / `>>` 6 / `set -C` 0 / `rm -f` 0；新 `>>` 0 / `>` 3 / `} > /data/` 3 / `set -C` 1 / `rm -f /data/` 3、三个日志名各 2 次、`echo "enforce=none"` / `echo "status_rc=$?"` / `echo "demo_rc=$?"` 各 1、`shuyuan_status 2>&1` / `shuyuan_demo_client 2>&1` 各 1、`sleep 25` / `sync` 各 1、三处 `rm -f` 行号均先于 `} >`、dash -n / bash -n 通过、无 CR、头注 `D1074 / CR-047`。**语义探针 12**（dash/bash）：`set -C` 下 `>` 对已存在符号链接→普通文件（rc≠0、受害不变）与悬空链接（rc≠0、目标未建）均失败；已有 FIFO 时 `set -C` 的 `>` 阻塞（`timeout 2` rc=124，POSIX noclobber 只对普通文件强制失败）；符号链接→`/dev/null` rc=0（非普通文件不拦，只丢日志）。
- **CR-047 修复**：`scripts/loongarch/shuyuan_verify.sh`（旧 36 行 / 1,554 B，`9730efcd…a296` → 新 62 行 / 3,110 B，sha256 `0c99d34f91c0ae5dd3c166357b644518667c83ea892c4cb609b14e520a5e88db`，+44/−18）：L24 `set -C`；头注 L9–23 写明威胁、修法、同口径与边界；L29 `rm -f /data/shuyuan_selinux.log` + L30–46 `{ … } > /data/shuyuan_selinux.log`（enforce 行、`ls -l … 2>&1`、`config=` 行、5 个服务 `pid=` 行全在组内 echo）；L48–52 `rm -f /data/shuyuan_status.log` + `{ /system/bin/shuyuan_status 2>&1; echo "status_rc=$?"; } > /data/shuyuan_status.log`；L54–58 `rm -f /data/shuyuan_demo.log` + `{ /system/bin/shuyuan_demo_client 2>&1; echo "demo_rc=$?"; } > /data/shuyuan_demo.log`；L62 `sync` 不变；全脚本代码行零 `>>`。`shuyuan_verify.cfg` / `qemu-smoke-test-loongarch.sh` / `qemu-clean-userdata.sh` 未改（日志名、输出格式与 grep 期待不变）。`git diff --stat`：1 文件 +44/−18。
- **修复后验证（`d1074_verify.sh`：119 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 7,334 B / 129 行，sha256 `d0b347ba166a0be0925be28287c391a3fe15fc07c69697dcea56f6ef020ad99f`）**：环境 7 + 静态 21 + 旧 HEAD `b592950` 快照模型 19 + 新模型 52 + 语义探针 12 + host 8 = 119；host `closure/tests/run_host_tests.sh` rc=0：`closure-test 202/202`、`lingzhong-input 19/19`、`lingzhong-write 20/20`、`resource-policy 54/54`、19 个 WAL 故障注入模式全 PASS、无 FAIL、`git diff --check` 干净。工作区：`d1074_verify.sh`（361 行 / 24,558 B，`79654ce50cc057551db5b3c354eab5ff40a3483a852df9c0089d78dccdff31dd`）。**未上 QEMU/3A6000 真机、未重打 loongarch 镜像、未在设备 `/system/bin/sh` 上实测 `set -C`**。
- **去重 / 未清旧账**：本条是 D1073 / CR-046「新记未清」的**收口**（17 号文档 CR-046 边界 ⑥ 明确记 `scripts/loongarch/shuyuan_verify.sh` 的 `> /data/shuyuan_*.log` / `>>` 仍跟随符号链接、留待下一轮；D1070 / CR-043 只硬化了 `shuyuan_approver_delay.sh`，D1073 / CR-046 只改了 `shuyuan_demo_client`）。未清沿用：D1060 边界、D1061 边界与自记、D864。**新记未清**：① 设备侧 `/system/bin/sh` 的实现未在主机确认（`45-真机试跑前系统预检报告.md:86` 只记 `/system/bin` 有 `sh`、`toybox`；OpenHarmony 主线 system shell 为 mksh，mksh 的 `set -C` 语义未在主机实测）——若设备 sh 忽略 `set -C`，`>` 对已存在文件按旧语义放行（但 `rm -f` 仍先删掉预置条目，只剩竞态窗），需 QEMU/真机确认；② 同型对照：`wsl/validation/status-test/shuyuan_status_delay.sh:3` 的 `> /data/shuyuan_status.log` 服务 `uid: system`（`shuyuan_status_test.cfg` L5）与 `/data` 属主同 uid，不算跨权界；`scripts/loongarch/shuyuan_native.cfg` L43 `mkdir /data/shuyuan 0775 system system` 属 D1070 `status.log` 句柄化范围；`evidence/` 下历史 root 脚本（`owner-root.sh` 等）是已归档证据、不入运行链。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + dash 0.5.11 + bash 主机模型：旧 / 新脚本是「真实文件文本 + 路径改写（`/data/`→`$SB/dev/`、`/system/bin/shuyuan_*`→固定输出桩、`sleep 25`→`sleep 0`）」，**未上 QEMU/3A6000 真机、未重打 loongarch 镜像、未在设备 sh 上跑**；`/data` 根设备上是 `0771 system:system`、主机用 `0775 1000:1000`（属主可写语义一致）；未验 SELinux AVC。② 不处理中间目录：日志路径固定 `/data/<name>`，`/data` 在 root 属主 `/` 下，system 换不掉它。③ 竞态窗残留（`rm -f` 与 `>` 之间 system 抢放同名条目）：放回符号链接 / 普通文件 → `>` 因 `set -C` 失败 → 该份日志缺失（冒烟判失败）；放回 FIFO → `>` 阻塞（POSIX noclobber 只对普通文件强制失败，dash/bash 实测 rc=124）→ 脚本卡住；均属同 uid 可做的 DoS，不写穿 root 文件。④ 未改 `/data` 根权限且日志仍写 `/data` 根（不迁到 root 专属目录，避免改 `qemu-smoke-test-loongarch.sh` / `qemu-clean-userdata.sh` / 文档里的取回路径）：system 仍可删 / 换三份 root 日志 → 只余 DoS。⑤ 未验：真实 loongarch 镜像里 `shuyuan_verify.cfg` 起 `shuyuan_verify.sh` 时 `/data` 根是否已就绪、`/system/bin/sh` 是否为 dash 兼容实现（脚本与 cfg 是本次静态读出的依据）。

## CR-048：验收镜像以 root 运行的 shuyuan_demo_client 第 9 步「跨属主收口探针」读 2000 可写的任务表再以 root 调 `UpdateTaskStatus(id, "done")`——root 混淆代理替任意属主把任务标终态 + guard 断言必红（D1075，2026-12-25）

- **类别 / 定级**：CWE-269（Improper Privilege Management：root 混淆代理 confused deputy）/ CWE-367（TOCTOU：读任务表与调用之间任务 ID 来自 2000 可写文件）/ CWE-732（关键资源权限过宽：`/data/local/tmp` 属主 2000 可写）｜**高 · 条件性 · 本地 · 仅验收镜像 native/verify 路径**：前置 = `scripts/loongarch/shuyuan_native.cfg` L15 / L19 `shuyuan_demo_native` `uid: root`、L17 `/system/bin/shuyuan_demo_client`，`scripts/loongarch/shuyuan_verify.cfg` L9 `uid: root` 的 root 脚本 `scripts/loongarch/shuyuan_verify.sh` L56 跑 `/system/bin/shuyuan_demo_client`，且 `/data/local/tmp` 属主 2000 可写（D1073 / CR-046 注释、45 号报告）。实害 = ① 任意 uid 2000 / shell / guard 往 `/data/local/tmp/shuyuan_guard_task.txt` 写任务 ID，root 的 demo 轮询读到后以 root 调 `UpdateTaskStatus(id, "done")`：`lingtai_status_policy.h` L133「root(0)：全部状态（运维兜底，仍受迁移表约束）」/ L157 `if (!isOwner && !isRoot)` 放行，属主 1000 / 10001 / 0 / 2000 的任务在 `pending` / `dispatched` / `running` / `approved` 任一态都被标成 `done`（2000 自己直调是 `-4`）；② `guard_test.cpp` L675–676 `system_terminal_cross_denied` 期望 `SHUYUAN_ERR_PERMISSION_DENIED`（-4），root 调用实得 `0` → loongarch 验收流 guard 必红（x86 `shuyuan_demo_test` uid 1000 那条流不受影响，CR-024 evidence 的 `ret=-4` 来自 x86 流）。条件：`shuyuan_native.cfg` / `shuyuan_verify.cfg` 是 loongarch QEMU 验收的一次性配置（不在发布镜像）。
- **位置**（HEAD `429af65`；`src/foundation/shuyuan/tools/shuyuan_demo_client/demo_client.cpp` 旧 340 行 / 14,642 B，sha256 `0b0807d197cdc28bf56dbbb4b60ca27f965a5d8554017db37e950ed1a3fbe7a7`）：
  - 旧 L312 `g_failCode = 24;`；旧 L313–314 `std::printf("[shuyuan-demo] probing system cross-owner close as uid=%d\n", getuid());`；
  - 旧 L315–324 `std::string guardTask;` + 120 秒轮询 `ReadGuardTaskFile("/data/local/tmp/shuyuan_guard_task.txt", guardTask)`（L320，读侧已按 D1073 / CR-046 改成 `ReadOwnedLines` 的 O_NOFOLLOW + 只认普通文件 + 有界）；
  - 旧 L326–329 `int32_t closeRet = SHUYUAN_ERR_TIMEOUT; if (!guardTask.empty()) { closeRet = lingtaiProxy->UpdateTaskStatus(guardTask, "done"); }`（L328 是 root 身份直调）；
  - 旧 L333–335 `WriteMarkerFile("/data/shuyuan_demo_close_probe.txt", "ret=" + … + " task=" + guardTask + "\n", true)`；旧 L336–337 `printf("[shuyuan-demo] system close probe ret=%d task=%s\n", …)`；
  - 白名单来源：`src/foundation/shuyuan/lingtai/services/include/lingtai_status_policy.h` L133（root 全部状态）、L154–161 `isOwner / isRoot / isSystem` + `if (!isOwner && !isRoot)`；L135「system(1000) 非属主：只有审批三态，不能写终态」；
  - 断言来源：`src/foundation/shuyuan/tools/shuyuan_status/guard_test.cpp` L675–676 `Check("system_terminal_cross_denied", closeProbeArrived && closeProbe.ret == SHUYUAN_ERR_PERMISSION_DENIED, 80)`；
  - 身份来源：`scripts/loongarch/shuyuan_native.cfg` L15（`shuyuan_demo_native`）/ L17（`/system/bin/shuyuan_demo_client`）/ L19（`"uid": "root"`）；`scripts/loongarch/shuyuan_verify.cfg` L4 / L7 / L9（`shuyuan_verify`、`/system/bin/shuyuan_verify.sh`、`"uid": "root"`）；`scripts/loongarch/shuyuan_verify.sh` L54–58（`{ /system/bin/shuyuan_demo_client 2>&1; echo "demo_rc=$?"; } > /data/shuyuan_demo.log`）；`/data/local/tmp` 属主 2000 可写（`demo_client.cpp` L318–319 / L375–376 注释）。
- **动态 PoC（`d1075_verify.sh`，WSL root + g++ 11.x + `setpriv` 切 uid 1000 / 2000 / 65534；旧 = `git show HEAD:` 模型，新 = 工作树按 `D1075 / CR-048` 标记整段抽取的 helper + 真实头）**：
  - **旧版复现（HEAD `429af65` 行为模型 + 真实 `lingtai_status_policy.h`，21 PASS）**：攻击侧 uid 2000 在 2000 属主 0771 目录（模拟 `/data/local/tmp`）写的任务表属主 2000；root launcher（uid=0 / euid=0，未降权）下 `UpdateTaskStatus` 对 owner 2000 `pending→done`、owner 1000 `pending→done`、owner 10001 `dispatched→done`、owner 0 `running→done`、owner 2000 `approved→done` 全部 **allow**；对照：uid 2000 直调 owner 0 `pending→done` = `deny_permission`、owner 10001 `running→done` = `deny_permission`（门禁本来拦得住），2000 直调自己任务 `pending→done` = allow（属主自收口不变）；flow：`T-VICTIM-CR048` 被 root 读到、调用身份 euid=0、判 allow、服务端回 0、would=1；guard 期望 -4、实际拿到 0 → `system_terminal_cross_denied` 必红（FAIL）。
  - **修复后（工作树，43 PASS）**：helper 抽取 49 行（≥45），`new_model` 用抽取 helper + 真实 `lingtai_status_policy.h` + 真实 `shuyuan_common.h` + 真实 `seteuid`/`setegid`，`-Wall -Wextra -Werror` 编译通过；root 模式（起始 euid=0）guard 任务 owner 2000 `pending→done` 被拒 **ret=-4**、调用内调用方 euid=1000 / egid=1000、real uid 仍 0（只切 euid，可恢复）、恰好 1 次调用、`identityDropped=1`、返回后 euid/egid 恢复 0、guard `system_terminal_cross_denied` PASS；换 owner 10001 `pending→done` / `dispatched→done`、owner 0 `running→done`、owner 2000 `approved→done` 均 ret=-4 caller=1000；policy 纯函数 system 审批 `pending→pending_approval` 仍 allow、system 属主自己的任务 `pending→done` 仍 allow；`setpriv` uid 1000 启动（起始 euid=1000）→ 直通 calls=1、caller=1000、非属主写终态仍 -4、dropped=1；uid 65534 → 既非 0 也非 1000 → 拒发调用 calls=0、ret=-5、dropped=0（`refused: euid=65534 is neither 0 nor 1000`，fail-closed）；空任务 ID → ret=-5、calls=0、dropped=0；同一份 uid 2000 写的攻击文件 `T-VICTIM-CR048` → 被读到、调用身份 1000（不是 root）、ret=-4（对照旧 0）、would=0。
  - **静态 25**：旧 `lingtaiProxy->UpdateTaskStatus(guardTask, "done")` 1 处、旧 `seteuid` 0 / `setegid` 0 / `RunCrossOwnerCloseProbe` 0、旧 `#include <functional>` 0 / `<unistd.h>` 0；新 `RunCrossOwnerCloseProbe` 3（定义 + 注释 + 调用）、`::seteuid(kProbeUid)` 1 / `::setegid(kProbeGid)` 1、`::seteuid(savedEuid)` 1 / `::setegid(savedEgid)` 2（`seteuid` 失败回滚 + 调用后恢复）、`identityDropped = true` 2、`return SHUYUAN_ERR_TIMEOUT` 4（空 ID / 非 0 非 1000 / setegid 败 / seteuid 败）、`lingtaiProxy->UpdateTaskStatus` 1（只在 lambda 里）、`#include <functional>` 1 / `<unistd.h>` 1、`D1075 / CR-048` 3、抽取标记 begin 1 / end 1、旧调用形态 `if (!guardTask.empty())` 0、`if (guardTask.empty())` / `savedEuid == kProbeUid` / `savedEuid != 0` 各 1、标记行号顺序 `begin < setegid < seteuid < call < restore < end`、`shuyuan_native.cfg` demo uid root、`shuyuan_verify.cfg` L9 uid root、`guard_test.cpp` 期望仍 `SHUYUAN_ERR_PERMISSION_DENIED`、`lingtai_status_policy.h` L133 root 白名单注释 1、新文件无 CR、旧注释 `probing ... as uid=%d` 已消失。
- **CR-048 修复**：`src/foundation/shuyuan/tools/shuyuan_demo_client/demo_client.cpp`（旧 340 行 / 14,642 B，`0b0807d1…e7a7` → 新 401 行 / 18,166 B，sha256 `7734e1ed7944b2276d42d922b255261286e76391306bcc1fe89a1a14b71b55d4`，+67/−6）：L36 `#include <functional>`、L40 `#include <unistd.h>`；L149–197（两侧 `D1075 / CR-048` 抽取标记）匿名命名空间新增 `constexpr uid_t kProbeUid = 1000; constexpr gid_t kProbeGid = 1000;` 与 `int32_t RunCrossOwnerCloseProbe(const std::string& guardTask, const std::function<int32_t(const std::string&, const std::string&)>& updateTaskStatus, bool& identityDropped)`：`identityDropped = false`；空 ID → `SHUYUAN_ERR_TIMEOUT`；`savedEuid == kProbeUid` → 直通调用（`identityDropped = true`）；`savedEuid != 0` → 打印 `refused: euid=%d is neither 0 nor %d` + 返回 `SHUYUAN_ERR_TIMEOUT`（不发调用）；`::setegid(kProbeGid) != 0` → 打印 `refused: setegid errno=%d` + 返回；`::seteuid(kProbeUid) != 0` → 回滚 `(void)::setegid(savedEgid)` + 打印 `refused: seteuid errno=%d` + 返回；成功 → `ret = updateTaskStatus(guardTask, "done")` → `(void)::seteuid(savedEuid)` + `(void)::setegid(savedEgid)` 恢复 → `identityDropped = true` → 返回 `ret`（L191–195）。L370–371 打印改 `probing system cross-owner close: launcher uid=%d euid=%d probe uid=%d`；L383–390 `bool probeIdentityDropped = false; const int32_t closeRet = RunCrossOwnerCloseProbe(guardTask, [&lingtaiProxy](id, status){ return lingtaiProxy->UpdateTaskStatus(id, status); }, probeIdentityDropped);` 并打印 `cross-owner close probe ran unprivileged=%d ret=%d`；L394–398 标记文件与 `system close probe ret=%d task=%s` 不变。`lingtai_status_policy.h` / `guard_test.cpp` / `shuyuan_native.cfg` / `shuyuan_verify.sh` / `shuyuan_verify.cfg` 未改（root 运维兜底保留，只改探针调用身份；guard 期望 -4 修复后自然一致）。`git diff --stat`：1 文件 +67/−6。
- **修复后验证（`d1075_verify.sh`：108 PASS / 0 FAIL / 0 SKIP，连跑 3 次一致；run 文件 6,970 B / 118 行，sha256 `ecc029ce72bf6c485b09788a5a4bebfd383e0df729159c8c37d2ddbf1b7fecfd`）**：环境与指纹 11 + 静态 25 + 旧 HEAD `429af65` 模型 21 + 新模型 43 + host 8 = 108；host `closure/tests/run_host_tests.sh` rc=0：`closure-test 202/202`、`lingzhong-input 19/19`、`lingzhong-write 20/20`、`resource-policy 54/54`、19 个 WAL 故障注入模式全 PASS、无 FAIL、`git diff --check` 干净。工作区：`d1075_verify.sh`（420 行 / 28,889 B，`6eab1747018b21a6fe66978cf9db0ec5c00e9364c985af3774ac45229c99da3f`）。**未用 OHOS 工具链编译 `shuyuan_demo_client`、未上 QEMU/3A6000 真机、未重打包镜像**。
- **去重 / 未清旧账**：本条收口 45 号报告 7.71 边界里「读侧不查属主（system 仍可喂任意 task ID，本轮只封符号链接 / FIFO / 超大文件）」的残留——读侧不查属主本身成立（探针本意就是「非属主写终态须被拒」），但旧实现把这份 2000 可写输入交给了 **root 身份**的调用，等于把「非属主调用」变成「root 代写」。未清沿用：D1060 边界、D1061 边界与自记、D864、P2 签名链 / 官网下载等架构预留。**新记未清**：① OHOS 上 `IPCSkeleton::GetCallingUid()` 取事务 sender_euid（Linux/Android binder 语义即 task_euid，本轮未上真机验证 seteuid 后服务端看到的 `GetCallingUid()` 为 1000）；② `/data/local/tmp` 在设备上属主 2000、gid 1000 存在性（`setegid(1000)`）未在本轮重验；③ 未重打包下载物 / 验收镜像；④ `shuyuan_native.cfg` 里 demo 的其它 root 行为（注册 agent 属主 0、写 `/data` 标记等）不在本条范围。
- **边界 / 残留**：① WSL Ubuntu 22.04 root + g++ 11.x 主机模型：旧模型是行为复刻（root launcher 读 2000 写的任务表 + `geteuid()` 作 caller）+ 真实 `lingtai_status_policy.h`；新模型是工作树按标记整段抽取的真实 helper + 真实 `lingtai_status_policy.h` + 真实 `shuyuan_common.h` + 真实 `seteuid`/`setegid`，**未用 OHOS 工具链编译 `shuyuan_demo_client`、未上 QEMU/3A6000 真机、未重打包镜像**；② `lingtai_status_policy.h` 的 root 白名单未收紧（root 仍可写任意任务状态，属运维兜底设计；本条只把探针调用身份从 root 改为 system(1000)）；③ `shuyuan_native.cfg` 未改（demo 仍 root 拉起：注册 agent 属主 0、写 `/data` 标记仍以 root 进行）；④ `seteuid` 失败可回滚 `setegid`，但 `seteuid(savedEuid)` 恢复失败未再检查（root 且 saved uid 为 0 时 `seteuid(0)` 按 POSIX 必然成功，主机实测返回 0；设备侧未验）；⑤ 降权窗口只覆盖一次 IPC 调用（`updateTaskStatus` 返回即恢复），窗口内若触发信号处理未在本轮建模。

## CR-049：`AdminPlanePolicy::Evaluate` 先推进时钟高水位再验会话/主体/grant——一条未认证的 DENY 请求把 `lastSeenEpoch_` 推到未来，管理员面永久 fail-closed（D1076，2026-12-25）

- **类别 / 定级**：CWE-696（Incorrect Behavior Order：身份/授权校验与状态变更顺序颠倒）/ CWE-754（Improper Check for Unusual or Exceptional Conditions：全局回拨高水位被 DENY 请求推进）/ CWE-400（Uncontrolled Resource Consumption：管理面可用性被单条请求耗尽）｜**中 · 纯策略核 · 未接生产强制点**：前置 = `AdminPlanePolicy` 是纯头文件策略核心（`jingzhi/security/README.md` 边界：未接入 `jingzhi_service`/broker/LSM/seccomp，仓内只有 `tests/admin_plane_policy_test.cpp` 一个调用点；`sessionId`/`nowEpoch`/`policyVersion` 是调用方传入的策略输入，未由 broker/内核绑定）。实害 = 任何能让一条请求走到 `Evaluate` 的调用方，只要请求在 会话未安装 / 已撤销 / 主体不符 / 会话过期 / 无 grant 匹配 / grant 过期 / grant 耗尽 任一 DENY 分支落空，而 `nowEpoch` 取未来值（实测 `4000000000` 与 `INT64_MAX`），旧实现已把全局 `lastSeenEpoch_` 推到该值；此后所有按真实时钟（1010/1011/…）发来的合法请求（会话已安装、主体匹配、会话在有效期内、grant 全字段匹配且配额未用尽）全部被 `admin.clock.rollback` 拒绝。策略没有降回水位的公开方法：只有 `Reset()` 清空整份策略（连 `RevokeSession` / `RevokeGrant` / `InstallGrant` / `InstallSession` 都不改水位）→ 管理员面永久 fail-closed。条件：`Evaluate` 目前无生产调用点——属「接线前必须修好的策略核缺陷」，不是已可利用的线上漏洞。
- **位置**（HEAD `f40b4a6`；`src/foundation/shuyuan/jingzhi/security/include/admin_plane_policy.h` 旧 567 行 / 20,248 B，sha256 `cc3a4ee7ca0c691dbaf2a404373255bbe0614362d211f379fe1934fc5704dc41`）：
  - 旧 L422–424 `if (request.nowEpoch < lastSeenEpoch_) { return MakeDeny("admin.clock.rollback", "trusted clock rollback detected", ""); }`（只读校验，位置正确）；
  - 旧 L425–427 `if (request.nowEpoch > lastSeenEpoch_) { lastSeenEpoch_ = request.nowEpoch; }`（**推进点**，早于下面全部分支）；
  - 旧 L428–430 会话已撤销 `admin.session.revoked`；L431–434 会话未安装 `admin.session.unknown`；L435–439 主体不符 `admin.session.subject_mismatch`；L440–442 会话未生效 `admin.session.not_yet_valid`；L443–445 会话过期 `admin.session.expired`；L446–468 grant 循环（L452–454 grant 未生效、L455–457 grant 过期 `admin.grant.expired`、L458–460 配额耗尽 `admin.grant.exhausted`、L461 `++state.usedCount;` 之后才返回 ALLOW）；L469–470 `admin.default_deny`；
  - 旧 L501–510 `Reset()` 里 L508 `lastSeenEpoch_ = 0;`（唯一降水位路径，清空整份策略）；旧 L560 `int64_t lastSeenEpoch_ = 0;`；
  - 旧账来源：D864 深度审计第 4 项「AdminPlanePolicy 时钟高水位可被未认证请求毒化（中高，最新纯策略）」（台账实测输出 `before=0:admin.allowlist.grant-1 poison=1:admin.session.unknown after=1:admin.clock.rollback`）；本轮收口。
- **动态 PoC（`d1076_verify.sh`，WSL root + g++ 11.x；同一份 `model.cpp` 分别以 `-I` 指向 `git show HEAD:` 旧头快照与工作树新头编译，`-std=c++17 -Wall -Wextra -Werror`）**：
  - **旧版复现（旧头原文，21 PASS）**：合法请求 1010 先放行 `ALLOW:admin.allowlist.grant-watermark`；随后 9 类「只应 DENY、不消耗 grant」的请求之后，紧随的合法请求 1011 全变成 `DENY:admin.clock.rollback`——A 会话未安装 `admin.session.unknown`@4000000000、B 已撤销会话 `admin.session.revoked`、C 主体不符 `admin.session.subject_mismatch`（会话属 1001）、D 会话过期 `admin.session.expired`@1300、E 无匹配 grant `admin.default_deny`（action=`service.reload`）@1150、F grant 过期 `admin.grant.expired`@1100、G 未安装会话 @`INT64_MAX`、I grant 配额耗尽 `admin.grant.exhausted`@1020（maxUses=1）；A 里毒化后连原合法 1010 也被拒 `admin.clock.rollback`；H 对照（1010 放行 → 1009 回拨被拒 → 1011 放行）正常，说明回拨校验本身没坏，坏的是谁能改水位。
  - **修复后（工作树新头，21 PASS，同一份 `model.cpp`）**：A–G、I 的毒化 DENY 口径不变（`admin.session.unknown` / `admin.session.revoked` / `admin.session.subject_mismatch` / `admin.session.expired` / `admin.default_deny` / `admin.grant.expired` / `admin.session.unknown` / `admin.grant.exhausted`），但随后 1011 全部回到 `ALLOW:admin.allowlist.grant-watermark`（水位没被 DENY 请求推进）；A 里 1011 放行后 1010 仍 `DENY:admin.clock.rollback`（放行后才推进）；H 不变（1010 放行 → 1009 回拨被拒 → 1011 放行）；I 里耗尽 DENY 之后 1011 撞 `DENY:admin.grant.exhausted` 而不是 `admin.clock.rollback`（水位停在 1010，没被 1020 推走）。
  - **静态 32**：旧头推进点 1 处且行号（425）< 会话已撤销 / 未安装 / 主体不符 / 过期 / grant 过期 / default_deny 行号各 1，旧头无 D1076、`admin.clock.rollback` 1 处；新头推进点 1 处且行号 467 > `admin.grant.exhausted`(462) / 6 个 DENY 分支行号、< `++state.usedCount;`(469) 各 1；`D1076 / CR-049` 2 处、`lastSeenEpoch_` 8 次、`if (request.nowEpoch < lastSeenEpoch_)` 1 处、`if (request.nowEpoch > lastSeenEpoch_)` 1 处、`"admin.clock.rollback"` 1 处、8 空格缩进 `lastSeenEpoch_ = 0;` 1 处、两段注释各 1 处、新头 575 行；新测试 `TestClockHighWaterNotPoisonedByDeniedRequests` 2 处（L447 定义 + L644 调用）、`D1076 / CR-049` 1 处、3 条断言名、4 空格缩进调用 1 处。
  - **回归 10**：HEAD 旧测试（147 条）对工作树新头 → `PASS total=147 failed=0`（无回归，`TestClockRollback` 继续过）；新测试（166 条）对新头 → `PASS total=166 failed=0`；新测试对旧头 → `FAIL total=166 failed=9`（`rc=1`，9 条 `FAIL:` 行）——新增断言只在旧头失败，判据有效。
  - **host 7**：`security/tests/run_host_tests.sh` rc=0：`security_core_test 232/232`、`admin_plane_policy_test 166/166`、`system_guard_policy_test 165/165`、`pep_contract_test 137/137`、`pep_policy_store_skeleton.sh self-test SELFTEST=PASS`、日志无 `FAIL`。
- **CR-049 修复**：`src/foundation/shuyuan/jingzhi/security/include/admin_plane_policy.h`（旧 567 行 / 20,248 B，`cc3a4ee7…dc41` → 新 575 行 / 21,427 B，sha256 `4765defb90500aad5e0bf9d77874aaedeccc19bc05861fb8b7168c7c044396f5`，+11/−3）：L422–427 新增 `D1076 / CR-049` 注释（只读回拨校验；未放行的请求不得改变策略状态）；删除旧 L425–427 的推进；L464–468 在 `admin.grant.exhausted`（L462）之后、`++state.usedCount;`（L469）之前新增 `D1076 / CR-049` 注释 + `if (request.nowEpoch > lastSeenEpoch_) { lastSeenEpoch_ = request.nowEpoch; }`——唯一推进点，只有「会话已安装 + 主体匹配 + 会话在有效期内 + grant 全字段匹配 + 配额未用尽」的放行请求才会推进高水位；`Reset()`（L516 `lastSeenEpoch_ = 0;`）与成员初值（L568）不变。`src/foundation/shuyuan/jingzhi/security/tests/admin_plane_policy_test.cpp`（旧 577 行 / 22,497 B，`986a9a0e…f16a` → 新 650 行 / 26,415 B，sha256 `062b57ace422e70b7f8200a3630361b319d98b075298ace4c4c9a0ae61715871`，+73/−0）：L447–517 新增 `TestClockHighWaterNotPoisonedByDeniedRequests()`（14 条直接 `Check` + 4 次 `AddSession` 内置 4 条 + 1 次 `InitPolicy` 内置 1 条 = 19 → 147+19=166），L644 在 `TestClockRollback();` 之后调用。`git diff --stat`：2 文件 +84/−3。
- **修复后验证（`d1076_verify.sh`：108 PASS / 0 FAIL / 0 SKIP，连跑 3 次逐字节一致；run 文件 7,454 B / 120 行，sha256 `79e78e5c5a4e88c83273dab128118f21d5b8e17ed0900511891f90c7b4d9ea59`）**：环境与指纹 17 + 静态 32 + 旧头模型 21 + 新头模型 21 + 回归 10 + host 7 = 108。工作区：`d1076_verify.sh`（335 行 / 23,757 B，`a329eb7b01f63fd6643e82cdce832ecec9e8b1531f49de99ace2039d63c3849a`）。**未接入生产强制点、未上 QEMU/3A6000 真机、未重打包镜像**。
- **去重 / 未清旧账**：本条收口 D864 深度审计第 4 项（台账 `D864` 段落）。D864 其余旧项未动：SELinux 跨域类型混用；灵台审批三态与审批凭证脱钩；审批确认审计落错道；知止 `file.read` 敏感标签自报、路径不校验；PEP 契约 `pdpVerdict==ALLOW` 未校验 action/resource/argsDigest 非空（`pep_contract.h` L279–286）；`PolicyEngine::ValidateIdentity` `knownAgents_` 为空放行；`JingzhiService::PreAuthorize` `pending:` 分支绕 `GateLegacyCaller` 且不落审计；`AuditLog::Open/Load/Append` 无 O_NOFOLLOW/大小上限。**新记未清**：① `PepContractEvaluator::Evaluate`（`pep_contract.h` L250–256）在 `ValidateContext` 之后、仍早于 `ValidateOrigins`(L258)/`pdpVerdict`(L279)/`ConsumeApproval`(L284) 推进自己的 `lastSeenEpoch_`——同类「未放行请求也推进水位」形态，但 `ctx.nowEpoch` 由受信 `TrustedContextProvider` 给出（README：仍是主机测试桩），本轮未动；② `AdminPlanePolicy::Reset()` 可清空水位/墓碑/冻结（D882-3 旧账）仍在；③ 本轮未改任何生产服务/SELinux/镜像。
- **边界 / 残留**：① 纯头文件策略核，无生产调用点、未接 broker/LSM/seccomp——「未认证请求」指能走到 `Evaluate` 的任何策略输入，不是已存在的远程攻击面；② `nowEpoch` 由调用方给出，读侧没有可信时钟绑定（README 边界），本修只保证「DENY 请求不改策略状态」，不提供可信时钟；③ `lastSeenEpoch_` 不落盘，重启归零（既有设计）；④ 修复后高水位只在 ALLOW 时推进——合法放行之前的首次回拨不可检测（水位 0），属设计上界：策略原本也无持久化水位；⑤ WSL 主机编译（`-std=c++17 -Wall -Wextra -Werror`），未用 OHOS 工具链编译整仓、未上 QEMU/3A6000 真机。
