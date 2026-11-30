# LoongArch64 移植记录（阶段一）

> 记录日期：2026-11-29
> 范围：把已在 x86_64 QEMU 验证通过的五层 SA 底座，平移到 `qemu-loongarch64-linux-min`。
> 结论：**阶段一已通过**。LoongArch64 QEMU 中五层 SA 全部 `Publish result:0`，`shuyuan_status` 输出 `summary=5/5 ready`，跨 SA demo 走到 `final=done`。

## 1. 最终验收结果

构建（clean 复现）：

```text
[OHOS INFO]  qemu-loongarch64-linux-min build success
[OHOS INFO]  Cost Time:  0:04:13
=====build  successful=====
2026-11-29 09:03:01
```

QEMU 启动后五层发布：

```text
SAFWK: Publish SA:9905 result:0,spend:13ms
SAFWK: Publish SA:9902 result:0,spend:8ms
SAFWK: Publish SA:9904 result:0,spend:5ms
SAFWK: Publish SA:9903 result:0,spend:5ms
SAFWK: Publish SA:9901 result:0,spend:16ms
```

`shuyuan_status`：

```text
[shuyuan-status] samgr=ready
[shuyuan-status] sa=9901 name=lingtai present=1 ready=1 ret=0
[shuyuan-status] sa=9902 name=jianguan present=1 ready=1 ret=0
[shuyuan-status] sa=9903 name=heming present=1 ready=1 ret=0
[shuyuan-status] sa=9904 name=lingzhong present=1 ready=1 ret=0
[shuyuan-status] sa=9905 name=jingzhi present=1 ready=1 ret=0
[shuyuan-status] summary=5/5 ready
```

跨 SA demo：

```text
[shuyuan-demo] snapshot: {"layer":"jianguan","samples":2}
[shuyuan-demo] agent registered: A-1002
[shuyuan-demo] task created: T-2002
[shuyuan-demo] authorize verdict=0 reason=explicit allow rule
[shuyuan-demo] collab dispatched: C-3002
[shuyuan-demo] task closed, final=done
...
[shuyuan-demo] lingzhong ready=1
```

与 x86_64 结果的差异只在进程号、耗时和测试数据序号；五层发布、状态查询、跨 SA 闭环的行为一致。

## 2. QEMU 与固件环境

- QEMU 使用 **8.1.5** 源码构建，只编 `loongarch64-softmmu`：
  ```bash
  ./configure --prefix=/opt/qemu-8.1 --target-list=loongarch64-softmmu \
    --disable-werror --disable-docs --disable-tools --disable-guest-agent \
    --disable-vnc --disable-sdl --disable-gtk --disable-spice \
    --disable-opengl --disable-curses --disable-libssh
  make -j4 && make install
  ```
- `download.qemu.org:443` 在本机网络下超时，源码改从 GitHub codeload 获取。
- LoongArch UEFI 固件来自 `loongson/Firmware` 的 `LoongArchVirtMachine/QEMU_EFI.fd`，安装到 `/usr/share/edk2/loongarch64/QEMU_EFI.fd`。
- QEMU 命令必须用 `-bios QEMU_EFI.fd`，不能省略固件直接 `-kernel`。

## 3. 构建阶段阻塞与修复

| 文件 | 症状 | 修复 |
| :--- | :--- | :--- |
| `third_party/musl/src/ldso/loongarch64/linux/dlvsym.s` | 把 x86 汇编 `mov (%rsp),%rcx; jmp __dlvsym` 放进了 LoongArch 目录，编译报非法寄存器 | 改为 LoongArch 尾调用：`or $a3, $ra, $zero; b __dlvsym` |
| `kernel/linux/linux-5.10/mm/khugepaged.c` | `result` 未声明、`unlock_next` 标签不存在 | `anon_vma` 命中时直接 `mmap_write_unlock(mm); continue;` |
| `kernel/linux/linux-5.10/drivers/staging/hisysevent/hiview_hisysevent.c` | LoongArch 5.10 无 `get_fs/set_fs` | LoongArch 分支改用 `iov_iter_kvec()`，不再切换地址空间 |
| `kernel/linux/linux-5.10/drivers/accesstokenid/access_tokenid.c` | `-Werror=strict-prototypes` 拒绝空参数列表 | `check_permission_for_set_token_permission()` 改为 `(void)` |
| `foundation/communication/dsoftbus/adapter/common/include/softbus_adapter_cpu.h` | `DMB()` 展开为 ARM 的 `dmb` 指令，LoongArch 不识别 | 增加 `__loongarch__` 分支，使用 `dbar 0` |
| `third_party/rust/crates/libc/src/unix/linux_like/linux/musl/mod.rs` 与 `.../musl/b64/mod.rs` | Rust libc 没有把 `loongarch64` 选入 b64 模块，`c_long` 等类型缺失 | 在 b64 目标列表加入 `loongarch64`，并在 b64 内接入已有的 `loongarch64` 模块 |
| `build/rust/BUILD.gn` | 预编译 Rust std 只有 `libstd-f1636c2f209c4a8e.so`，但依赖方在 `DT_NEEDED` 中记录哈希文件名；原规则只安装 `libstd.dylib.so` | 新增 `libstd-hash` 预编译目标，LoongArch 下同时安装哈希文件名的 `libstd-f1636c2f209c4a8e.so` |

Rust 工具链方面，`prebuilts/rustc/linux-x86_64/current` 原为 2024-05-28 版本，不含 LoongArch std；改用同目录下已存在的 `current-20240813`，并为 LoongArch 的 `libstd`/`libtest` 建立 `.dylib.so` 别名以匹配构建规则。

## 4. QEMU 启动阶段阻塞与修复

### 4.1 虚拟盘顺序

`vendor/ohemu/qemu_loongarch64_linux_min/qemu_run.sh` 的 `-device` 顺序是 `userdata, system, vendor, updater`，QEMU 按设备添加顺序枚举为 `vda..vdd`，导致：

- `/data` 实际落在 `updater.img`（8.7MB），ext4 挂载失败；
- `/misc` 实际落在 `userdata.img`，创建目录失败。

正确顺序必须是 `updater, system, vendor, userdata`，对应 `vda..vdd` 与 bootargs 中 `system=vdb`、`vendor=vdc`、`/data=vdd`、`/misc=vda` 一致。项目冒烟脚本已按正确顺序固定，不再依赖 vendor 脚本。

### 4.2 静默失败：缺少哈希文件名 Rust std

首次五层服务启动后约 0.5 秒即以 `exit code 0` 退出，日志中没有 `Publish SA`。定位过程：

1. `sa_main` 和 `liblingtai_service.z.so` 的 `DT_NEEDED` 均包含 `libsystem_ability_fwk.z.so`；
2. 镜像中实际只有 `libsystem_ability_fwk.dylib.so`，其自身又依赖 `libstd-f1636c2f209c4a8e.so`；
3. 该哈希文件名来自 LoongArch 预编译 Rust std，构建只安装了稳定别名 `libstd.dylib.so`，运行时找不到依赖，服务在发布前退出，且 `main()` 返回 0。

补装 `libstd-f1636c2f209c4a8e.so` 后，五层立即全部发布成功。该问题已通过 `build/rust/BUILD.gn` 的 `libstd-hash` 目标固化，后续 clean build 会自动包含。

### 4.3 非阻断告警

- `/misc` 仍会报 `Mount /dev/block/vda to /misc failed, err = 30`，因为 `updater.img` 不是 ext4；不影响启动、五层发布与 `/data` 写入。
- `watchdog_service` 仍会周期性退出重启，与 x86 阶段一致，不触发 panic。
- `startup_guard` 对五层 `start-mode: condition` 和 `load_access_token_id` 有静态告警，但运行时条件满足，五层均正常拉起。

## 5. 复现命令

```bash
cd /root/oh
./build.sh --product-name qemu-loongarch64-linux-min --no-prebuilt-sdk \
  --load-test-config false --gn-args linux_kernel_version="linux-5.10"
```

冒烟：

```powershell
pwsh -File scripts/qemu-smoke-test-loongarch.ps1
```

或 WSL 内：

```bash
bash scripts/qemu-smoke-test-loongarch.sh
```

脚本会自动复制 `system.img`/`userdata.img`，注入一次性的 `shuyuan_verify` 服务、`shuyuan_verify.sh` 与验证脚本，按正确盘序启动 QEMU，并在结束后从 `userdata` 镜像读取 `shuyuan_status.log` 与 `shuyuan_demo.log` 做判定。

2026-11-29 正式冒烟已连续两次通过，证据目录 `/root/oh/out/loong-smoke.mD0aLn`、`/root/oh/out/loong-smoke.TvthZk`：五层 `Publish result:0`、`summary=5/5 ready`、demo `final=done`，QEMU 在 75s 超时退出。默认总时长约 2 分钟（Windows 入口 `-TimeoutSec 120`）。

2026-11-29 11:47 修复验收判定后又做了一次增量构建（4:08），严格冒烟连续两次通过（`nK1wjt`、`IfZjxf`）：除五层 `Publish` 外，还校验每层 `ret=0`、`status_rc=0`、`demo_rc=0`、授权 `verdict=0`、协作派发、任务收口与 `status=done final=done`。旧脚本只查 `final=done`，存在假通过，已废弃该判定。

三个已踩过的脚本坑：

- `debugfs` 的 `write` 参数不能包含空格；Windows 工作区路径 `ShuyuanAgent OS` 带空格，必须先复制到无空格临时路径再注入，否则 cfg 会静默写入失败。
- init 的 `once` 字段只接受数字；写 `true` 会报 `Service error ... is null or is not a number once` 并放弃加载整个 cfg。正确写法是 `"once": 1`。
- init 的单个 `path` 参数有长度上限；把整条 `sh -c "sleep; status; echo rc; demo; echo rc"` 塞进 cfg 会被截断并报 `Failed to get path`。验证命令必须落到 `/system/bin/shuyuan_verify.sh`，cfg 只传脚本路径。

## 6. 复现校验清单

`/root/oh` 虽然带 `.repo` 元数据（442 个工程），但本阶段改过的 8 个文件所属组件都不在 git 管辖内：`build/rust`、`third_party/musl`、`kernel/linux/linux-5.10`、`foundation/communication/dsoftbus`、`third_party/rust/crates/libc` 目录里都没有 `.git`。这意味着**无法用 `git diff` 生成对上游的补丁**，任何“补丁集”都只能是整文件覆盖，或者按第 3 节的文字描述重放。

下表是阶段一实测通过时的文件指纹，复现时用它判断结果是否与验收基线一致：

| 文件 | SHA-256 | 改动性质 |
| :--- | :--- | :--- |
| `build/rust/BUILD.gn` | `b69008a72f8f2dfc2a569213eb6af4752e0a69c198de55f886527a384303c7d4` | 新增 `libstd-hash` 预编译目标并在 LoongArch 下加入 `deps` |
| `third_party/musl/src/ldso/loongarch64/linux/dlvsym.s` | `afa37faafc49990dff08d06f0ae92c698cf76187927434e7064fa0cd4f55a141` | 改回 LoongArch 尾调用，替换误入的 x86 汇编 |
| `third_party/rust/crates/libc/src/unix/linux_like/linux/musl/mod.rs` | `f3bf9f74d134a5270add0732ab916b3c3630ad90b69caa555245b8fe4da24cd0` | b64 目标列表加入 `loongarch64` |
| `third_party/rust/crates/libc/src/unix/linux_like/linux/musl/b64/mod.rs` | `45cf63a0988d0cb293a79b2f740105b1f0dbc2b9e1526fcd81ab66e8d789b5bd` | b64 内接入 `loongarch64` 模块 |
| `foundation/communication/dsoftbus/adapter/common/include/softbus_adapter_cpu.h` | `87b9b735e6e65b79c0dad7f2092b25b46c47797a237c69e1da84eb9236400ff3` | `DMB()` 增加 `__loongarch__` 分支（`dbar 0`） |
| `kernel/linux/linux-5.10/mm/khugepaged.c` | `d664f44d3a5e2797d98feac5ff16d1915d3ad204c0053e61019f5ef7ddb1f985` | `anon_vma` 分支改为解锁后 `continue` |
| `kernel/linux/linux-5.10/drivers/staging/hisysevent/hiview_hisysevent.c` | `d8dcc2c6fc6ae0cceb110450c0464d76f15917cdb1f9849cfaea8f362460a398` | `CONFIG_LOONGARCH` 下改用 `iov_iter_kvec()`，绕开 `set_fs` |
| `kernel/linux/linux-5.10/drivers/accesstokenid/access_tokenid.c` | `4979831ee0f072aab2582c8af37d0139187ec5878d31d9a2355572038f2f5158` | 空参数列表改 `(void)`，过 `-Werror=strict-prototypes` |

除文件改动外，还有三处**非文件形态**的环境动作必须同步：Rust 工具链 `current` 指向 `current-20240813`、为 LoongArch `libstd`/`libtest` 建 `.dylib.so` 别名、QEMU 8.1.5 与 `QEMU_EFI.fd` 的安装位置（见第 2 节）。

内核三个文件是 GPL-2.0，不适合整份放进本仓库（Apache-2.0）；阶段二若在 3A6000 构建机上重做，建议按第 3 节的描述就地修改，再用上表哈希确认一致。

## 7. 下一步

阶段一的功能验证通过，但还不是可复现、可安全上真机的基线。进入阶段二前，至少要处理 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) 中的 P0/P1 项：SELinux 策略实际接线、调用方身份/任务归属校验、移植补丁与工具链的可复现封装。3A6000 真机镜像、`hdc` 连接、真机五层闭环与性能基线仍按原顺序推进，不提前跳到阶段三/四。
