# 阶段零环境脚本说明

本目录脚本用于在 **Ubuntu 22.04 / WSL2** 宿主上准备编译环境、同步源码并触发编译。
当前项目骨架位于 Windows 目录 `F:\ShuyuanAgent OS`，脚本仅产出命令与流程，
真正的 OpenHarmony 源码树与编译必须在 Linux 环境完成。

## 执行顺序

| 步骤 | 脚本 | 作用 | 前置条件 |
| :--- | :--- | :--- | :--- |
| 1 | `00-prepare-env.sh` | 安装编译基础依赖、git-lfs | 有 sudo 权限 |
| 2 | `01-sync-source.sh [目录]` | repo 同步 `loongarch.xml` 源码、拉 LFS、校验 `bootpic.zip`、下载预编译；显式空/多余/`-` 开头目录 rc2，拒目录及 checker/`build`/bootpic 仓库符号链接，repo 引导用 `curl -fsSL` + 临时文件 `#!` 校验 + 原子安装，checker 缺失直接拒绝 | 已完成步骤 1 |
| 3 | `02-build.sh [产品] [目标]` | 编译整包或指定部件；结束后调用 `loongarch/post-build-sign-hook.sh`（P2 签名预留空实现，不读私钥、不改产物） | 已完成步骤 2 |
| 4 | `qemu-smoke-test.ps1` | QEMU x86_64 五层 SA 冒烟（普通/demo） | 已有全量镜像 |
| 5 | `qemu-smoke-test-loongarch.ps1` | QEMU LoongArch64 五层 SA + status + 跨 SA demo 冒烟 | 已有 LoongArch 全量镜像、QEMU 8.1+ 与 EFI 固件 |
| 6 | `loongarch/enable-image-file-contexts.sh [OHOS_ROOT]` | 给 system/vendor 镜像配置补精确 `--file_context`，让构建期写入 SELinux 标签；只认与 `check-image-selinux.sh` 相同的路径值，缺任一配置拒绝修改，末尾无换行先补行，保留已有备份 | 已同步源码（幂等，与门禁同口径） |
| 7 | `loongarch/relabel-images.sh <OUT> <DST> [--enforce] [--native-cfg CFG]` | 旧镜像回退手段：事后补标签、可选切 enforcing 并预置验证客户端 cfg | 已完成构建，且编过 `build_contexts` / `build_policy` |
| 8 | `loongarch/sync-sepolicy.sh [OHOS_ROOT]` | 把五层 `.te`、`service_contexts`、`file_contexts` 同步进策略扫描路径；先预检源文件存在且非空，再 staging 完整生成后替换目标（失败保留旧策略） | 已同步 OpenHarmony 源码 |
| 9 | `loongarch/sync-source.sh [OHOS_ROOT]` | 把 `src/foundation/shuyuan` 同步进源码树：先在目标同级 staging 全量镜像（移除源中已删文件、不靠 size+mtime 快检跳过内容变化）、去 CRLF 并 touch 强制重编，保留目标目录权限后整目录原子换入；拒符号链接/空源/多余或空参数 | 已完成 repo sync |
| 10 | `loongarch/port-product-shuyuan.sh [OHOS_ROOT] [PRODUCT_CONFIG]` | 把八个枢元组件幂等接进产品配置（默认 `vendor/loongson/ls3a5000/config.json`），改前备份 `.before-shuyuan`；结构校验（对象/子系统数组/唯一 shuyuan/components 数组）失败零修改，已齐全不重写不建备份，原子替换并保留 mode | 已同步源码 |
| 11 | `loongarch/prune-product-component.sh <CONFIG_JSON> <COMPONENT>` | 幂等裁掉产品配置中源码树不存在的组件（真机首启临时手段），改前备份 `.before-prune`；校验产品配置对象/子系统数组/子系统和组件项结构，未知或缺 `component` 项拒绝且零修改，未命中不重写不建备份，不向缺 `components` 键的子系统补空数组，原子替换并保留 mode | 已同步源码 |
| 12 | `loongarch/make-minimal-board-product.sh [OHOS_ROOT]` | 以 QEMU 最小产品为骨架生成 `ls3a5000_min`（含枢元 8 组件、板级 `loongson_products`、`hdf_core`）；写前校验源 JSON/子系统结构且恰好一个 `shuyuan`、其 `components` 非空对象数组，预检目标非目录/非符号链接，两个产物写临时文件后原子替换并保留已有 mode，校验失败零写入 | 已同步源码 |
| 13 | `loongarch/fix-ls3a5000-kernel-patch.sh [PATCH_FILE]` | 修正板级 HDF 补丁 `hid.h` 与 linux-5.10 源码的上下文错位，改前备份；仅认 `include/linux/hid.h` 段内恰好一处完整 old/new 上下文，新旧并存/重复/段外伪造均拒绝，原子替换写回并保留 mode | 已同步内核补丁仓 |
| 14 | `loongarch/make-placeholder-board-defconfig.sh [KERNEL_VERSION] [OHOS_ROOT]` | 板级 defconfig 缺失时用 QEMU defconfig 生成“仅编译占位”配置（默认 `linux-5.10`、`/root/oh`）；校验参数/版本安全名、根与配置目录非符号链接且配置目录不越出根、拒空源/源符号链接/目标符号链接与非普通文件，临时文件 + fsync + `ln` 原子无覆盖发布并保留旧 `cp` 权限语义；**不可用于真机启动** | 已同步内核 config 仓 |
| 15 | `loongarch/make-6.6-board-defconfig.sh [OHOS_ROOT] [BOARD]` | 用 linux-6.6 源码自带的 `loongson3_defconfig` 生成板级 defconfig（默认 `ls3a5000`；传 `7a2000` 生成机械候选）；校验参数与 BOARD 安全名、拒源/目标/备份符号链接与空源，已有 `.before-<BOARD>` 备份保留，原子替换并保留 mode，带关键项 WARN 自检（依赖 python3） | 已同步 linux-6.6 源码 |
| 16 | `loongarch/fix-6.6-source-build.sh [OHOS_ROOT]` | 幂等修 manifest 固定 6.6 源码树的四处自身不一致（XPM 页标志参数、mmflags 守卫、KVM feature 宏名、`make-efi-image.sh` 的 `mkfs.vfat` → `mformat` 回退）；校验 ROOT/多余参数、拒目标与备份符号链接/非普通文件、全部目标预检后统一备份并写临时文件原子替换，已有 `.before-fix` 保留不覆盖、保留 mode，失败零修改 | 已同步 linux-6.6 源码 |
| 17 | `loongarch/collect-3a6000-board-facts.sh [输出目录]` | 在目标板上采集固件/PCI/存储/显示/GPU/网络/音频/串口/ACPI 事实，输出 `board-facts-*.tar.gz`；`SUMMARY.txt` 保留全部 1–10 节；`acpidump` 失败/空输出/未安装会显式记录且不伪装成 `acpidump.dat`；gzip/fallback tar 均失败时 exit 1；用于写 fstab/defconfig/HCS | 目标板能启动 Linux，root 更佳 |
| 18 | `loongarch/audit-loongson-hdf-template.sh [VENDOR_ROOT] [--strict]` | 扫描龙芯产品 HDF 配置里残留的 RK3568/HiSilicon/AP6275 模板标记；按标识符边界匹配（`normalized`/`maling` 不误报，`hisi` 覆盖 `hisilicon`、`ap6275` 覆盖 `ap6275s`），`--strict` 可前置，未知参数/多余参数 rc2，`grep` 失败 rc2 不伪装成全 0；`-r` 不跟随根内符号链接 | 已同步 `vendor/loongson` |
| 19 | `loongarch/check-3a6000-efi-release.sh [RELEASE_DIR]` | 只读检查 3A6000 首启发布包：`vmlinux.efi` 格式/大小、EFI 镜像内 GRUB/内核/initrd 与包根一致性（含 `ramdisk.img` 逐字节比对）、GRUB 有效 `linux`/`initrd` 行与 `ohos.required_mount.{system,vendor,userdata}` 精确设备名、必查文件非空、GPT/NVMe/ext4/显示内核配置、缺 `sys_prod/chip_prod` 与 GRUB timeout 警告；不修改磁盘或镜像 | 已生成 release 目录，WSL 内有 `file`/`strings`/`mtools` |
| 20 | `loongarch/check-bootpic.sh [OHOS_ROOT]` | 只读检查 `data/bootpic.zip` 不是 Git LFS 指针，且是可解压真实 ZIP；`config.json` 用 `python3` 结构化解析，要求顶层 JSON 对象且 `FrameRate` 为整数 30/60；缺少 `unzip`/`python3` 直接 FAIL 不再 WARN 放行 | 已同步源码，安装 `unzip`/`python3` |
| 21 | `loongarch/check-image-selinux.sh [OHOS_ROOT] [OUT_DIR]` | 只读检查 system/vendor 的 `--file_context`、`mkextimage.py` 的有效 `e2fsdroid_opts += " -S " + args.file_context` 拼接（注释/无关 `-S` 不算，缺文件直接 FAIL），以及已构建镜像里 `init_exec`/`samain_exec`/`vendor_etc_file` 的精确 `u:object_r:<type>:s0` xattr 标签；有镜像但缺 `debugfs` 直接 FAIL；vendor 的 fstab 先查 `fstab.qemu...`/`fstab.ls3a5000`，找不到再扫 `/etc/fstab*` | 已同步源码；镜像检查需 `debugfs` |
| 22 | `loongarch/patch-3a6000-flash-tool.py [OHOS_ROOT] [--dry-run]` | 幂等修补 3A6000 `flash_tool/flash.sh`：写 GPT type 码、`-p` 跳过分区时仍推进 `part_num`、依赖检查补 `partprobe`/`blockdev`；改前备份；仅当五处补丁最终形态全部核验通过才 SKIP，含标记但补丁不完整时 rc1 拒绝盲改 | 已同步 `vendor/loongson`；只改脚本，不碰磁盘 |
| 23 | `loongarch/check-3a6000-flash-tool.sh [OHOS_ROOT]` | 只读检查刷机脚本：非注释 `REQUIRED_TOOLS` 含 `partprobe`/`blockdev`、有效 GPT type 命令、`write_images_to_device()` 非注释 `part_num` 自增顺序且无残留 `((part_num++))`、`partition_config.json` 为对象且 `partitions` 非空数组、每项 `type` 为 4 位十六进制（优先 jq，无 jq 回退 python3）；PASS 后才允许上真机 | 已同步 `vendor/loongson` |
| 24 | `loongarch/check-3a6000-p0-image.sh [IMAGES_DIR]` | 只读检查 3A6000 镜像载荷：`init`/`sa_main`/`shuyuan_status`、五层 service cfg + `/system/profile/*_service.json` + 五只 service 库、`shuyuan_boot.cfg` 五层与自证启动行、`shuyuan_token_init.cfg` 建目录、`shuyuan_verify.cfg` 精确 `shuyuan_client` 域、vendor fstab，并校验 `shuyuan_status` 为 ELF64 且全部 `NEEDED` 库可解析（含符号链接目标与 `chipset-pub-sdk`）；不检查内核/UEFI/磁盘 | 已构建 `ls3a5000` 镜像；需 `debugfs`/`readelf` |
| 25 | `loongarch/check-gsgpu-module.sh <gsgpu.ko> <kernel.config>` | 只读检查 gsgpu 模块：ELF 64-bit LoongArch、vermagic 6.6.76/LOONGARCH、`depends` 各依赖在 `.config` 末次状态为 `=y`/`=m`、未知依赖直接 FAIL 拒绝放行、`CONFIG_DRM_LOONGSON` 末次状态未开启、`CONFIG_FB_EFI=y` 文本控制台回退（非 y 仍 WARN）；重复 `.config` 行按末次状态判定 | 已编译 `gsgpu.ko` 与目标 `kernel.config`（如 `release/gsgpu-prep-20261211`） |
| 26 | `loongarch/patch-compile-whitelist.py [OHOS_ROOT] [--dry-run]` | 幂等补齐 `build` 与 `out/preloader/*` 下 `compile_standard_whitelist.json` 的 4 个枢元 target；写前校验全部目标为普通文件（拒符号链接）、合法 JSON 对象、`deps_added_external_part_module` 为字符串数组，任一异常零修改；写回用同目录临时文件 + fsync + `os.replace` 并保留 mode；dry-run 不写盘 | 已同步 OpenHarmony 树 |
| 27 | `loongarch/audit-unified-image.sh [--root ROOT] [--repo REPO] [--baseline FILE] [--format text\|json] [--strict] [--update-baseline]` | 只读审计统一镜像里仍写死的板卡/分区/HDF/产品配置硬编码；`--strict` 仅对基线外新增签名返回 1；`--update-baseline` 写前拒绝符号链接/非普通文件/缺父目录，经同级临时文件 + 管道状态检查 + 保留 mode 后原子替换，失败保留原基线；`json_escape` 将 `<0x20` 控制字符转义为 `\uXXXX`；HDF 审计忽略 `//` 注释且不把行尾注释并入 token | 已同步源码与 fixture，`tests/test-audit-unified-image.sh` |
| 28 | `install/syos-pack.sh --board BOARD --images DIR --out PKG.syos --allow-unsigned [--product-config NAME] [--selinux MODE] [--build-id ID] [--git-head SHA] [--created-at TIME]` | 把 release 分区镜像目录打成 `syos/1` 部署包（tar+zstd，未签名开发包须 `--allow-unsigned`）；拒绝输出/输入/工具链符号链接、空必需镜像、不可执行 `flash.sh`、非普通输出目标、`--out` 位于镜像目录内或与输入/仓库脚本同文件；校验 `partition_config.json` 结构、分区名安全字符集与唯一性；同级临时文件 + `sync` + `mv -T` 原子替换 `.syos` 与 `.sha256`，失败保留旧包并清理临时文件，保留已有 mode（新建包 0600、sidecar 0666&~umask） | 已生成 release 分区镜像目录；需 `zstd`/`python3`/`sha256sum`/`tar` |
| 29 | `qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]` | 把 14 项构建产物注入 QEMU system 镜像；写前完整预检输入/产物（拒符号链接/非普通/空文件），输出拒符号链接/目录/FIFO/同路径或硬链接；同目录临时镜像写入并逐项 `debugfs stat` 回读权限、dump 逐字节校验，`e2fsck -fy` 仅接受 0/1/2，`sync` + `mv -T` 原子替换，失败保留旧镜像并清理临时文件 | 已有基础 system 镜像与构建产物目录；需 `debugfs`/`e2fsck` |
| 30 | `qemu-clean-userdata.sh <base.img> <out.img>` | 清理 QEMU userdata 副本中的 30 条测试残留路径；写前拒绝符号链接/空/损坏/非 ext2-4（F2FS）基础镜像与符号链接/目录/FIFO/同路径输出；临时镜像先 `debugfs stat /` 确认可读，逐条 `rm` 后回读确认路径消失（不吞 `rm` 失败），`e2fsck -fy` 仅接受 0/1/2，`sync` + `mv -T` 原子替换，失败保留旧输出并清理临时文件 | 已有 ext2/3/4 基础 userdata 镜像；需 `debugfs`/`e2fsck` |
| 31 | `01-sync-source.sh [目录]`（D704 加固 + D705 尾斜杠补漏） | 同步入口安全加固：canonical 绝对路径输出、显式空/多余/`-` 开头参数 rc2、`scripts/loongarch` 与 `check-bootpic.sh` 拒符号链接且缺失 fail-closed；`RAW_WORKDIR` 先经 `realpath -m -s` 词法规范化再拒符号链接（覆盖 `/`、`/.`、`//` 尾巴）；repo 引导拒绝空文件/HTTP 错误页/半截下载/`$HOME/bin` 符号链接，`curl -fsSL` + 临时校验 `#!` + `sync` + `mv -T` 原子安装；`path_within` 校验 bootpic 仓库/`.git`/`build`/`prebuilts_download.sh` 不越出源码目录（兼容 repo 的 `.git -> .repo/projects/...` 符号链接与内部 `gitdir:` 文件），缺失 prebuilts 仍 warn rc0 | 已完成步骤 1；需 GNU `realpath`/`curl` |
| 32 | `installer/linux/build-linux-package.sh [输出目录]`（D705 加固） | 构建 Linux USB 制作工具下载包（`tar.gz` + `.sha256`）并镜像到 `release/installer/linux`；最多 1 参数，空/`-`/换行 rc2；`realpath -m -s` 规范化后拒输出目录符号链接（含尾斜杠）与非目录；7 个输入写前拒符号链接/非普通/空/缺失；输出与镜像目标拒符号链接（含悬空）/非普通/与输入同 inode；同目录临时包 + SHA-256 64 位小写十六进制校验 + `sync` + `mv -T` 原子替换并保留 mode；tar 失败/空产物与 hash 失败保留旧输出并清临时；兼容 `sha256sum` 或 `shasum`，移除镜像复制 `|| true` 静默吞错 | 已有 7 个输入源文件；需 GNU `tar`/`realpath`/`sha256sum` 或 `shasum` |
| 33 | `installer/build-yingshi-initramfs.sh`（D706 加固） | 构建营室安装器 initramfs：仅 0 参数（多余参数/`--help` rc2）；`realpath -m -s` 规范化并拒显式空/换行环境路径与符号链接/非普通输入；`-ef` 拒输出与输入硬链接；逐级校验 rootfs 目标目录与写入槽位，拒 base ramdisk 内目标路径符号链接写穿，保留真实 toybox/musl 合法链接；校验 10 依赖库、5 内核模块、交叉编译器与分区配置结构/字符集/唯一性/size/type；同目录临时 OUT+sidecar、归档关键条目校验、SHA-256 独立复核、`sync`+`mv -T` 原子替换并保留 mode；失败保留旧输出并清临时，stdout 阶段/输出/哈希格式不变 | 已有真实 release ramdisk/partition_config、OH staging 与 5 个 6.6.76 模块；需 GNU `realpath`/`gzip`/`cpio`/`python3`/`sha256sum`/`awk` 与交叉编译器 |
| 34 | `installer/mkusb_gpt.py`（D707 加固） | 生成安装 U 盘 raw GPT 镜像（p1 ESP + p2 payload）：`--esp-mib` 限制 `1..65536`、ESP/payload 须 512 对齐且非空、总扇区不超过 protective MBR 上限；分区名 UTF-16LE 非空/无控制符/≤36 code unit（支持代理对）；输入经 `lstat`+`O_NOFOLLOW|O_NONBLOCK` 打开并 `fstat` 复核普通非空文件（FIFO/设备/目录/符号链接拒绝）；输出拒符号链接（含悬空）/非普通/父目录与祖先符号链接/与输入同文件或硬链接，预检通过后才建父目录；同目录临时文件精确复制（探测截断/增长）+ `fsync` + `os.replace` 原子替换并保留 mode，失败保留旧输出并清临时 | 交叉生成安装 U 盘镜像（`build-install-usb-image.sh` 后处理）；需 Python 3（POSIX `lstat`/`fsync`/`fchmod`/`os.replace`） |
| 35 | `installer/qemu_install_smoke.py` + `installer/qemu-install-smoke.sh`（D708 加固） | QEMU LoongArch 安装器冒烟驱动与入口：仅 0 参数（多余/`--help` rc2）；环境变量显式空值/换行拒绝，bool 仅 0/1、timeout 正整数、`TARGET_GIB` `(0,1024]`；驱动校验 QEMU/EFI（EFI 须普通非空非链接）、USB（非空/512 对齐/拒符号链接与逗号）、work-dir（拒符号链接组件/非目录/逗号）、目标/诱饵/日志路径拒符号链接/非普通/同文件；磁盘镜像同目录 `mkstemp`+`ftruncate`+`fsync`+`os.replace` 原子创建并保留 mode；日志 `O_NOFOLLOW|O_NONBLOCK` 打开并 `fstat` 普通文件；GPT 解析加 `_read_at` 边界/entries 几何上限/分区范围校验，异常返回 false/`[]`，mtools 15s 超时；shell `copy_atomic_file` 同目录临时文件+`sync`+`mv -T` 原子复制 USB/日志并拒源/目的符号链接与同文件 | QEMU 安装冒烟回归；需 python3、GNU `realpath`/`stat`/`sync`/`mv`、`awk`/`mktemp`；fake QEMU/mock python 可离线测试 |
| 36 | `installer/macos/build-macos-package.py`（D709 加固） | 打包 macOS 版 ShuyuanUsbMaker.app：仅 0 参数（多余/`--help` rc2）；统一 `ERROR:` rc1 无 traceback；写前预检 logo/公共 verifier（拒链接/非普通/空）、app 目录树（拒符号链接/特殊/空文件）、输出目录祖先与 icns/verifier/四个输出目标（拒符号链接含悬空/非普通/与输入或彼此同文件）；图标/verifier 写同目录临时文件并保留 mode + fsync + 原子替换；zip/sha/release 副本均临时文件生成、保留已有 mode（新建按 umask，release 新建沿用 zip mode），发布前复核再 `os.replace`；zip 条目顺序/mode/固定时间/README/LF 规则保持 | macOS 安装 U 盘制作工具打包（需 Pillow；WSL 可用 fake PIL 离线回归）；未签名/未公证，不触碰真实 `downloads`/`release` 除非在伪 repo 运行 |
| 37 | `installer/linux/install-linux.sh`（D710 加固） | 安装 Linux 版 U 盘制作工具：仅 0 参数（多余/`--help` rc2）；`HOME`/`XDG_DATA_HOME`/`XDG_BIN_HOME` 规范化后须绝对、非空、无控制字符且非 `/`；目录逐级拒符号链接/非目录，全部预检后才 `mkdir -p` 并复核；源文件拒符号链接/缺失/非普通/空，仓库布局可回退 `../common/shuyuan-verify-image.py`；5 个目标拒符号链接（含悬空）/非普通/与源或彼此 `samefile`；desktop 模板预检恰好一个 `Exec=`/`Icon=`；同目录临时文件暂存 + `sync` + `mv -f -T` 原子替换并保留已有 mode（新建 755/644），失败清理临时 | Linux 用户级安装（无需 root）；需 GNU `realpath`/`mktemp`/`stat`/`sync`/`mv`；源码包与 `build-linux-package.sh` 未改 |
| 38 | `installer/common/shuyuan-verify-image.py` + `.pl`（D711 加固；同步 macOS app 内嵌 `.pl`） | 校验安装 U 盘 raw GPT 镜像：镜像与 sidecar 须为非符号链接普通文件，`O_NOFOLLOW\|O_NONBLOCK` 单次打开、同一 fd 做 SHA-256 与 GPT 读取并复核 fstat 身份/路径 inode（变化或替换 rc1）；sidecar 格式/首行 ≤4096 字节，存在但为目录/符号链接/FIFO 等直接拒绝不再静默跳过；MBR 55AA + 任一 0xEE 表项；GPT revision 1.0、主/备份保留字段零、备份磁盘 GUID 一致；所有非空分区项唯一 GUID 非零不重复、LBA 未倒置且在可用区、互不重叠，p1 必须 EFI System；仅接受单路径（Python 可选 `--json`，支持 `--`），其余 usage rc2；普通/JSON 输出格式保持 | 校验安装 U 盘镜像（`mkusb_gpt.py` 产物或真实 release 镜像）；需 Python 3 或 Perl 5 核心模块；macOS app 内嵌副本须与 common 同步 |
| 39 | `installer/windows/build-exe.ps1` + `make-icon.py`（D712 加固） | Windows 版 U 盘制作工具构建/图标生成：`build-exe.ps1` 仅接受 `-OutDir`/`-Help`（多余/未知参数 rc2），逐级拒符号链接/junction、输入须普通非空、目标拒目录/链接且不与输入冲突；同目录 `.sy-build-*` staging + .NET SHA-256（不依赖 `Get-FileHash`，兼容 PS5.1）+ `File.Replace`/`File.Move` 逐目标发布，失败逆序回滚旧产物并清理 staging/空 OutDir；`make-icon.py` 仅 0 参数或 `-h/--help`（其他 rc2），源/输出路径逐级拒链接、源单 fd 身份前后复核、输出不得与源 `samefile`；同目录 `mkstemp` 写临时 ICO + `fsync` + 重开验 `format=="ICO"` 及 7 帧 + `os.replace` 原子替换并保留 mode，异常统一 `ERROR:` rc1 | Windows 打包 `shuyuan-usb-maker.exe` 与生成 16/24/32/48/64/128/256 px 图标；需 Windows PowerShell 5.1+、.NET Framework 4.x `csc.exe`、Python 3 + Pillow（仅 `make-icon.py`）；未接入签名链 |
| 40 | `installer/build-install-usb-image.sh`（D713 加固） | 组装 P1 安装 U 盘 raw GPT 镜像（ESP + ext4 payload + `.sha256`）：仅 0 参数（多余/`--help` rc2）；环境显式空拒绝、`OUT_DIR`/`RELEASE_DIR` 拒 `/`、路径拒控制字符/`-` 开头/输出尾斜杠，逐级拒符号链接与非目录祖先；10 个输入须存在/普通/非空/可读且无链接组件；`OUT`/sidecar 拒目录/链接/非普通且不与保护输入或彼此同 inode；`VOLUME_LABEL` 限 `[A-Z0-9_]{1,11}` 并同步 `mlabel`/autorun，`PAYLOAD_MIB`/`ESP_MIB` 限 `1..65536` 无前导零；工具预检齐全并支持 `mke2fs`→`mkfs.ext4` 回退；`OUT_PARENT/.sy-usb-out.*` staging 内跑真实 `mkusb_gpt.py`、校验产物非空与 64 位小写 SHA-256，保留已有 mode（`OUT` 去特殊位对齐旧 mksub），旧 `OUT`/sidecar 先 `mv -f -T` 备份再逐个发布，失败逆序回滚并清理 staging/WORK，恢复失败保留备份告警；默认 `SHUYUAN_OS`/`[1/5]`..`[5/5]`/`SHA256=`/Note 输出与旧版一致 | 已有 release 镜像/分区配置与 `mcopy/mdel/mdir/mlabel/python3/mke2fs` 或 `mkfs.ext4`、GNU coreutils；未签名 P1 安装镜像 |
| 41 | `installer/collect-install-log.sh`（D714 加固） | 从安装 U 盘或已挂载目录收集营室失败报告到 `install-logs/`：仅接受单个 `--from-path` 或 `--device`，拒空值/重复/未知/混合参数（`ERROR:` rc2）；`--help` 纯 builtin 输出、空 PATH 可用；来源路径须存在目录、无控制字符/符号链接组件，`SY-LOGS` 缺失/普通文件/悬空链接均 rc2 零写入；`install-logs` 须非链接目录，延迟到首个通过校验报告才创建；staging 放 repo 根 `.sy-log-collect.*`，拷贝前后扫描拒符号链接/硬链接/特殊文件、复核 199 成员/20 MiB 上限，`collected.json` 写入/拷贝/发布失败清理 staging，`mv -T -n --` 不覆盖并复查移动；工具预检缺工具 rc1 零副作用；`--device` 限 `/dev` 直接子路径与 `sd*/vd*/hd*/xvd*/nvme*/mmcblk*/loop*` 模式，拒链接/已存在非块设备/控制字符，`mount` 加 `--` 并复验挂载点 `SY-LOGS` | 安装器失败日志收集（Linux/WSL）；需 GNU coreutils、`find -printf`、`realpath -m -s`；仅支持未签名开发流程，不触碰签名链 |

| 42 | `qemu-smoke-test.sh` + `qemu-smoke-test-loongarch.sh`（D715 加固） | 双平台 QEMU 冒烟 bash 脚本：仅接受合法单参数/帮助，帮助纯 builtin 无 PATH 依赖，配置错误 rc2 零副作用；路径组件拒符号链接，镜像/EFI/verify/Rust std 拒符号链接/空/非普通/硬链接；x86 相对 `LOG_DIR` 规范为绝对路径并延迟创建，`set -C` + 打开 fd + `/proc/self/fd` inode 复核防日志名符号链接截断与替换，QEMU 仅接受 rc 0/124，demo 日志拒符号链接且 `umount`/`rmdir` 失败不再忽略；loongarch 显式空环境变量/非法超时与 `SKIP_INJECT` 拒绝，`debugfs` stderr 解析失败关闭（stat 缺失/错误、write 目标先 rm、stderr 干净且 `Allocated inode:`、失败不启动 QEMU），注入/清理/提取均复核，数字 marker 用数字边界防 `result:01` 等假通过 | 运行 `scripts/qemu-smoke-test.ps1` / `qemu-smoke-test-loongarch.ps1` 或 WSL 直接冒烟；需对应 QEMU/镜像/EFI 与 `debugfs`；仅未签名开发流程 |

| 43 | `installer/ui/sy-yingshi-ui.c` + `installer/sy-efi-grub.c` + `installer/qemu_gui_smoke.py`（2026-12-25，图形营室） | 营室中文图形前端（freestanding LoongArch，2D framebuffer `/dev/fb0` + evdev）：四幕“营室启卷→疆界勘定→铸基→大政归位”，默认焦点【止】、必须物理点【准】才写盘、进度只进不退、日志浮层、失败白话页、读回校验通过才显示“已就绪”、不自重启；`sy-efi-grub` 在 `init.sh::write_part` 读回 SHA-256 后对 p1 `efi.img` 内 `grub.cfg` 做等长盘名改写（`nvme0n1`→目标盘名，要求改前/改后 p2/p3/p7 各 ≥1 且旧名残留 0，失败 fail-closed）；`qemu_gui_smoke.py` 用 QMP 抓帧与键鼠事件驱动 fast USB 验四幕、日志浮层与重启（截图 `release/installer/qemu-gui/`）；2026-12-25 续：日志浮层按像素宽度折行 `draw_log_segment_wrap`、安装页阶段副标提亮、日志浮层打开时暂停太极动画，`snapshot()` 改为连抓 5 帧以 `frame_bright_score()` 取亮像素最多一帧 | 构建 `install-yingshi.img` 后配合 QEMU 8.1+/EDK2 LoongArch 固件；fast USB 只验 UI/引擎流程，不验真实 payload 二阶段，非 3A6000 真机；2026-12-25 深夜：`init.sh::write_part` 分区大小比较改为扇区口径 `W_NEED_SECTORS=$(( (W_SIZE + 511) / 512 ))`（修 toybox sh 32 位 `W_PART_SECTORS*512` 溢出把 5 GiB p2 截成 1 GiB 误判“镜像大于分区”），重建 `install-yingshi.img` 9,747,721 B（sha `d4c1ee1a…`）后在真实 payload USB 上跑 `qemu_install_smoke.py`：p1/p2/p3/p6 写后读回 SHA-256 ok、p7 现场 ext4 + fsck clean、`SY_INSTALL_OK … partitions=7`、host 15 项 + stage2 6 项检查全 PASS（`Start init second stage.`、/usr /vendor /data 挂载成功）、`QEMU_INSTALL_SMOKE_OK`/`SMOKE_RC=0`（仍为 QEMU，非 3A6000 真机） |
| 44 | `installer/windows/ShuyuanUsbMaker.cs` + `zhuojian-live-smoke.ps1`（v2.1.1「铸简台」，2026-12-25） | Windows U 盘制作工具四幕小白向导，**v2.1.1 起默认入口**（`--classic` 回原表单，`--zhuojian` 兼容）：选择 U 盘→选择安装镜像→开始制作→制作完成；系统盘/非 USB 盘经 `DiskEnumerator.GetLockedDisks` 灰置锁定、绝不入可写列表；镜像校验只给白话“镜像正常/损坏”；朱砂确认默认焦点【止·取消】、必须物理点【准】才写；制作中太极微动（120 ms 定时器仅制作幕推进）；进度条写入 0–100 / 读回校验 100–200；失败页白话 + 诊断码 E01–E09 +【保存诊断】（写本地 `%LOCALAPPDATA%\ShuyuanUsbMaker\diag\`，不上传）；`--zhuojian-preview <dir>` 离屏 8 张 PNG（`release/installer/zhuojian-preview/`）；`--no-elevate` 仅界面冒烟（`StartWrite()` 仍检查管理员 E01）；`zhuojian-live-smoke.ps1` 真实窗体抓图/点击/Esc 关窗冒烟（`release/installer/zhuojian-live/`）；exe 100,864 B（SHA-256 `8bdcee9a…`）已更新 `downloads/usb-maker/` 与 `release/installer/windows/` | `--version --silent` → 2.1.1；合法 GPT fixture `--check-image` rc=0、坏备份头 rc=1；真实窗体冒烟：真机 aigo U312（62.9 GB）自动选中、系统盘锁定、点【下一步】进镜像幕显示 `usb-fixture.img 镜像正常`、两次 Esc `exit=0`（未点确认/写入，未触碰真实 U 盘）；UAC 自提权路径未自动点击；非 3A6000 真机 |
| 45 | `installer/linux/shuyuan-usb-maker.sh` + `test-zhuojian-flow.sh`（v2.2.0「铸简台」，2026-12-25） | Linux 版 `--gui`（zenity）改造成「铸简台」四幕小白向导（选玉→验卷→铭刻→封验）：选盘只列 `enum_usb_disks` 的 USB 整盘（hidden 列不回显 `/dev/sdX`，单盘默认预选、多盘必须点选，无盘提示【刷新】/【安全退出】）；镜像校验只给白话“镜像检查通过 / 不完整或已损坏”并可改选；确认页朱砂警示默认焦点【止 · 取消】（`--default-cancel`）、点【准 · 开始制作】才写；写入走既有 `pkexec`/`--expect-*` 快照 + `dd` + 读回校验；失败取子进程日志最后一条 `FAIL` 翻成白话 + 诊断码 E01–E09，三选一【重试】【换一个 U 盘】【安全退出】；`die` 增加 `ZJ_DIE_FILE` 子 shell 接管（不在界面弹工程术语）；脚本结尾加 `BASH_SOURCE` guard 便于 source 测试；CLI 与安全函数不变；`test-zhuojian-flow.sh` 用 mock zenity 队列 + 设备函数桩跑 8 组（T1–T8）并扫弹窗禁词；Linux 包 v2.2.0 43,807 B（sha `fd8017c7…`）已替换 `downloads/usb-maker/` 旧 v2.1.2 | `bash -n`；`--version` → 2.2.0；`--check-image` 好 fixture rc=0 / 坏备份头 rc=1；`test-zhuojian-flow.sh` **62 PASS / 0 FAIL**（无头 mock，不是真实桌面 zenity 实测）；真实 Linux 桌面 + 真 U 盘 GUI/写入、`pkexec` 弹窗、zenity 按钮外观未实测；非 3A6000 真机 |
| 46 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（v2.2.0「铸简台」，2026-12-25） | macOS 版图形入口改造成「铸简台」四幕白话向导（选玉→验卷→铭刻→封验）：`choose from list` 只列 `diskutil list external physical` 外接整盘（列表项只显示“编号. 型号 — 容量”，`/dev/diskN` 不进弹窗；单盘预选、多盘必须点选；无盘【刷新】/【安全退出】）；镜像校验走内置 Perl 校验器，通过显示“镜像检查通过”（默认【选择其他镜像…】）、坏了白话提示可改选；朱砂确认默认按钮【止 · 取消】，点【准 · 开始制作】后经 `do shell script … with administrator privileges` 调既有 `--elevated-write --device --image --log --sha --size --device-id` 提权子进程（卸载/dd/读回 SHA-256/p1 `EFI EFI` 逻辑不变）；失败白话 + 诊断码 E01–E09 +【重试】【换一个 U 盘】【安全退出】；新增 `human_size`、`OSASCRIPT`/`DISKUTIL` 可注入、`BASH_SOURCE` guard；弹窗文案全经 argv 传 AppleScript；CLI 不变；`test-zhuojian-flow.sh` 用 mock osascript 队列 + 设备函数桩跑 T1–T9（含双盘不预选、点【止】回幕二、E04/E05/E03 兜底、坏镜像改选、禁词扫描、CLI 回归）；zip 123,015 B（sha `87d9cbb6…`）替换 `downloads/usb-maker/` 旧 v2.1.2 | `bash -n`；`--version` → `shuyuan-usb-maker (macOS) 2.2.0`；`--check-image` 好 fixture rc=0 / 坏备份头 rc=1（真实 Perl 校验器）；`test-zhuojian-flow.sh` **74 PASS / 0 FAIL**（mock osascript 无头，不是真实 macOS 实测）；`display alert`/`choose from list` 外观、`do shell script` 管理员授权、`diskutil`/`dd` 写 `/dev/rdiskN` 未在 Mac 上实测；macOS 无实时进度条；非 3A6000 真机 |

| 47 | `installer/linux/shuyuan-usb-maker.sh` + `test-zhuojian-flow.sh`（v2.3.0【保存诊断】，2026-12-25 深夜续） | 在 v2.2.0 铸简台四幕上加失败页【保存诊断】：`zj_fail_choice` 四选一（重试 / 换一个 U 盘 / 保存诊断 / 安全退出），四个失败入口把工程原因存入 `ZJ_DIAG_DETAIL`；`zj_diag_dir`/`zj_write_diag`/`zj_diag_action` 写 `$XDG_STATE_HOME/shuyuan-usb-maker/diag/zhuojian-<时间>.txt`（默认 `~/.local/state/...`，`umask 077`+`chmod 600`，同名自动加后缀，含版本/诊断码/白话原因/原始原因/所选 U 盘身份串/镜像路径·大小·SHA-256/日志末 60 行，写完复验非空普通文件，失败 `rm -f` 不留半成品）；目录不可写或为符号链接时 fail-closed（不跟随链接），弹窗“没能保存诊断文件（目录不可写）…诊断码：Exx”；保存成功弹窗显示路径并声明不会自动上传，随后回到失败页；T9/T10/T11 覆盖保存/不可写/符号链接拒写，T3 加【保存诊断】断言，T8 版本期望 2.3.0；Linux 包 v2.3.0 45,771 B（sha `74d49f7a…`）已替换 `downloads/usb-maker/` 旧 v2.2.0 | `bash -n`；`--version` → `shuyuan-usb-maker (Linux) 2.3.0`；`--check-image` 好 fixture rc=0 / 坏备份头 rc=1；`test-zhuojian-flow.sh` **95 PASS / 0 FAIL**（无头 mock zenity，不是真实桌面实测）；真实 Linux 桌面 + 真 U 盘未实测；macOS 仍三选一；非 3A6000 真机 |

| 48 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（v2.3.0【保存诊断】，2026-12-25 深夜五续） | 因 `display alert` 最多 3 个按钮，新增 `zj_fail_pick`（`choose from list` 预选【安全退出】），失败页四选一【重试】【换一个 U 盘】【保存诊断】【安全退出】；`zj_fail_from_raw` 记 `ZJ_DIAG_DETAIL`；`zj_diag_dir`（`SHUYUAN_ZJ_DIAG_DIR` 可覆盖，默认 `~/Library/Application Support/ShuyuanUsbMaker/diag`）/`zj_write_diag`/`zj_diag_action` 写 `zhuojian-<时间>.txt`（`umask 077`+`chmod 600`，同名加后缀不覆盖，含版本/诊断码/白话原因/原始原因/所选 U 盘身份串/镜像路径·大小·SHA-256/日志末 60 行，写完复验，失败 `rm -f`，只写本地不上传）；目录不可写/符号链接时 fail-closed 并白话提示；T3/T4/T7 改 `list` 应答、新增 T10/T11/T12、`file_mode` 兼容 GNU/BSD stat；`Info.plist` 与 `build-macos-package.py` → 2.3.0，zip 124,888 B（sha `0ca9020a…`）替换 `downloads/usb-maker/` 旧 v2.2.0 | `bash -n`；`--version` → `shuyuan-usb-maker (macOS) 2.3.0`；解包复核 9 条目/可执行位 755/`Info.plist` 2.3.0×2/`使用说明.txt` v2.3.0/包内脚本与工作树同字节（35,950 B）；`test-zhuojian-flow.sh` **106 PASS / 0 FAIL**（无头 mock osascript，不是真实 macOS 实测）；`bash 3.2` 未实跑；真实 macOS + 真 U 盘未实测；OpenHarmony 仍 v2.1.1；非 3A6000 真机 |

| 49 | `installer/init.sh` + `installer/qemu_gui_smoke.py`（营室 UI 存活看门狗，2026-12-25 深夜六续，D1045） | 图形前端 `sy-yingshi-ui` 意外退出不再让 4 处等待点永久空转：`ui_alive`（`/proc/$UI_PID/stat` 状态 `Z`/`X` 或消失判死，僵尸不算活）+ `ui_revive_ui`（`wait` 回收僵尸、上限 `UI_RESTART_MAX=2` 次重启、3×100ms 复验、`SY_UI_RESTART`/`SY_UI_RESTARTED`，新 UI 读 `/run/sy-ui.state` 重绘当前幕）+ `ui_dead_fatal`（`done` 幕记 `SY_INSTALL_OK_UI_DEAD` 安全关机不自动重启，其它幕 `save_report fail` 后安全关机）；`ui_wait_event` 改全局 `UI_EV`（5 处 `$(ui_wait_event 0)` 会丢子 shell 里的新 `UI_PID`）；`sy.ui-kill-test=disks,done` 仅测试钩子；`qemu_gui_smoke.py` 加 `--ui-kill-test` 与 6 项断言；重建 install-yingshi.img 9,749,369 B SHA-256 `68e6c05a…`；QEMU fast USB 冒烟 30 PASS（`--skip-stage2`）；非 3A6000 真机 |
| 50 | `installer/qemu_watchdog_fatal_smoke.py` + `installer/init.sh`（看门狗 dead_fatal 兜底验证，2026-12-25 深夜七续，D1047） | `sy.ui-kill-test=` 支持 `scene:N`（同幕连杀 N 次；裸 `scene` ≡ `scene:1`；`scene:0`/两位数字/未知幕名忽略）+ `UI_KILL_HOLD`（杀后挂起，等 `SY_UI_RESTARTED` 再放下一次）；新 QEMU 冒烟：`sy.ui-kill-test=disks:3` 测试 U 盘 + 4 GiB 空白 NVMe 靶盘，12 项断言（三次 kill / 两次重启 / 无第三次尝试 / `SY_UI_DEAD_FATAL scene=disks restarts=2` / `SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/… where=esp:` / QEMU `Power down` 退出 / 无 install 幕与事件 / 靶盘未动）→ 12 PASS；宿主复核 ESP 上失败报告 `meta.txt` `result=fail` `reason=graphical UI exited repeatedly (scene=disks restarts=2)`；重建 install-yingshi.img 9,749,792 B SHA-256 `95092136…`；`disks,done` 回归 30 PASS；非 3A6000 真机 |
| 51 | `installer/qemu_gui_smoke.py`（看门狗 done 幕 dead_fatal 分支验证，2026-12-25 深夜八续，D1048） | 新增默认关闭的 `--ui-kill-done-fatal`：fast USB 走完四幕到 done 幕后连杀 3 次图形前端，断言 `SY_UI_SELFTEST_KILL scene=done`×3、`SY_UI_RESTARTED scene=done`×2、`SY_UI_DEAD_FATAL scene=done restarts=2`、`SY_INSTALL_OK_UI_DEAD scene=done`、无 `SY_REBOOT_REQUESTED`/`SY_LOG_SAVED`/`SY_INSTALL_FAIL`/`stay`、QEMU 自行退出；同 run 目标盘 GPT 检查与既有 6 项照跑（29 PASS，`UI_DONE_FATAL_SMOKE_OK`）；`disks,done` 回归 30 PASS；未改 `init.sh`，非 3A6000 真机 |
| 52 | `installer/qemu_watchdog_fatal_smoke.py`（看门狗 fail 幕 dead_fatal 分支验证，2026-12-25 深夜九续，D1050） | `--scene {disks,fail}`（默认 disks 不变）：fail 模式用「整盘副本 + ESP 换新 initramfs + `sy.ui-kill-test=fail:3` + 载荷分区 p2 起始 64 KiB 写零」的测试 U 盘，走「`cannot find/ext4-mount payload partition` → `E-MEDIA` 失败页 → 连杀 3 次 → `SY_UI_DEAD_FATAL scene=fail restarts=2` → 失败报告落 ESP（两份：启卷原因 + graphical UI exited repeatedly (scene=fail restarts=2)）→ `Power down` 退出」，追加 4 项断言（`boot_fail_logged/boot_fail_ui_code/fail_scene_shown/never_reached_disks_scene`），16 PASS；`--scene disks` 回归 12 PASS；未改 `init.sh`，非 3A6000 真机 |
| 53 | `installer/qemu_gui_smoke.py`（看门狗 confirm 幕重启恢复验证，2026-12-25 深夜十续，D1051） | `--ui-kill-test` 列表支持 `confirm`：confirm 幕到达后先等 `SY_UI_RESTARTED scene=confirm `（30 s）再截 `03-confirm.png` 并注入 Enter；测试副本 `/tmp/sy-watchdog-confirm-usb.img`（fast USB 拷贝 + ESP 换新 initramfs + `sy.ui-kill-test=confirm`）走「确认页被杀（pid=152）→ attempt=1/2 → `SY_UI_RESTARTED scene=confirm attempt=1 pid=312` → 重绘确认页（截帧分 31103）→ Enter 仍回选盘幕 → 鼠标点 (859,581) 才进铸基 → 四幕完成 → Tab+Enter 重启 rc=0」，28 PASS；`disks,done` 回归 30 PASS；实证 `UI_RESTART_MAX=2` 为整轮全局预算（三幕同跑第 3 杀 → `SY_UI_DEAD_FATAL scene=done` → `SY_INSTALL_OK_UI_DEAD` → Power down）；未改 `init.sh`，非 3A6000 真机 |
| 54 | `installer/init.sh` + `installer/qemu_gui_smoke.py`（看门狗重启预算按幕独立，2026-12-25 深夜十一续，D1053） | `init.sh` 新增 `UI_SCENE_RESTARTS` 按幕计数（`ui_scene_restarts_get/set`），每幕各自 `UI_RESTART_MAX=2`（`ui_revive_ui` 读本幕计数、`ui_dead_fatal` 记本幕 `restarts=`；单幕连死 3 次仍 `restarts=2`），`UI_RESTARTS` 仅作整轮诊断；`qemu_gui_smoke.py` 的 `--ui-kill-test` 支持 `scene[:N]`（N=1..9）、`wait_restarts()` 等本幕 N 次 `SY_UI_RESTARTED`，新增 `ui_watchdog_attempt1_<sc>`/`attempt2_<sc>`/`restart_total_matches`/`beyond_old_global_budget2` 断言；重建 install-yingshi.img 9,750,254 B SHA-256 `15c6a105…`；三幕各杀 1 次（跨幕 3 次 > 旧全局 2 次）37 PASS、`disks:2,done:1` 35 PASS，回归 confirm 30 / disks,done 33 / disks:3 12 / fail:3 16 / done:3 29 PASS（7 轮 192 项全 PASS）；未涉及真机，非 3A6000 真机 |
| 55 | `installer/log-receiver.py` + `installer/upload-install-log.sh`（深挖漏洞：log-receiver 远程 DoS 收口 + token 不再进 curl argv，2026-12-25，D1055，CR-027/CR-028） | log-receiver 新增 `BoundedThreadingHTTPServer`：监听 socket 保持明文、TLS 握手进 `process_request_thread` 带 `--handshake-timeout`（默认 10 s），`--max-connections` 64 / `--max-per-ip` 16 超限明文 503（TLS 直关），`--idle-timeout` 30 s + `threading.Timer(--request-deadline 300 s)` 到点 `shutdown(SHUT_RDWR)`，`_send_json` 吞 `OSError`、请求体 `OSError` 静默关连接、短读 400 强制关连接、`urlsplit` 非法路径 400；upload-install-log.sh 把 `Authorization` 头写进私有 TMP 下 0600 `curl.cfg` 由 `curl -K` 读取（token 含控制字符 rc=2 拒，`\`/`"` 转义）；验证旧版复现 8/8 + 修复版 24/24 + 真实上传端到端 7/7 + token-argv 6/6 = 45 项 PASS；仅 WSL 本机，非公网/systemd/3A6000 真机 |
| 56 | `installer/linux/shuyuan-usb-maker.sh` + `installer/macos/.../shuyuan-usb-maker` + `installer/windows/ShuyuanUsbMaker.cs`（深挖漏洞：三端【保存诊断】写入跟随符号链接/junction 收口，2026-12-25，D1056，CR-029） | `zj_write_diag`（Linux/macOS）改用 `set -C`（`O_CREAT|O_EXCL`）+ `umask 077` 直接 `>` 候选文件（同名链接/已存在一律 EEXIST，换 `-2…-200`），不再先 `-e/-L` 检查再打开；Windows `SaveDiag` 新增 `HasReparsePointInChain` 逐级拒绝重解析点并改 `FileMode.CreateNew`；验证：旧版竞态 PoC Linux attempt=4 / macOS attempt=3 截断 victim，修复后 8/8 + 既有流程测试 95/95、106/106，Windows 编译通过 + C# harness 6/6；重打包（六）linux 45,996 B `c7257a84…`、macOS 125,099 B `aff77567…`、exe 101,376 B `0678ce83…`；边界：Windows 沙箱路径解析模拟 + 逻辑级 harness，Linux/macOS 为 WSL 复现 |

| 57 | `installer/linux/shuyuan-usb-maker.sh`（深挖漏洞：Linux 铸简台可预测 /tmp 回退路径符号链接跟随 + pkexec 子进程 `--log` 属主校验，2026-12-25，D1057，CR-030） | 回退日志名 `/tmp/shuyuan-usb-maker-zj-$$.log` → `mktemp "${TMPDIR:-/tmp}/shuyuan-usb-zj.XXXXXX.log"`（`O_EXCL`、0600；失败 → `/dev/null`，跳过对 `/dev/null` 的 `chmod 600`）；`ZJ_ERR_FILE` 在 `mktemp` 失败时回退改 `/dev/null`（旧 `/tmp/shuyuan-zj-err.$$`）；`log_file_setup` 在 `EUID==0` 且 `PKEXEC_UID` 为正整数时要求 `--log` 是调用者所有的普通文件、非符号链接、已存在，否则丢弃文件日志；验证：旧版 PoC A1 截断/A2 root 属主追加/B root 属主写 + `/etc` 新建，修复后 `d1057_verify_fixed.sh` 12/12 + 既有 `test-zhuojian-flow.sh` 95/95；重打包（七）linux 46,492 B `04973715…`；边界：WSL 复现，设备/写入为桩，非真实桌面/polkit，D870/D1010 旧账未清 |
| 58 | `installer/windows/ShuyuanUsbMaker.cs`（深挖漏洞：Windows 管理员态日志路径重解析点/硬链接收口，旧账 D977/D978，CR-031，2026-12-25，D1058） | `MainForm.Log()` 不再裸 `File.AppendAllText`：新增 `LogFile.AppendLineSafe`——`HasReparsePointInChain` 逐级拒绝 + `CreateFileW(FILE_FLAG_OPEN_REPARSE_POINT + FILE_FLAG_BACKUP_SEMANTICS)` 句柄级 `GetFileInformationByHandleEx`（重解析点/目录）与 `NumberOfLinks == 1` 复核 + 同句柄 `Seek(End)+Write`；修复后对重打包 exe（102,912 B / `7c93d1d8…`）23 PASS / 0 FAIL / 2 SKIP（2 SKIP=符号链接无权限）；旧/新 exe 对比：旧硬链接写穿 `protected.ini`、新不写穿且正常日志仍通过。 |
| 59 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（深挖漏洞：macOS 提权子进程 `--log` 属主/类型校验 + 日志换行清洗，旧账 D929-1，CR-032，2026-12-25，D1059） | `log_line()` 把 CR/LF 压成空格，`MODE=elevated` 且 `LOG_ELEVATED_OK` 为空时不写任何文件（含参数解析 `die`）；新增 `file_owner_uid`（GNU `stat -c` / BSD `stat -f`）、`path_has_symlink`（从 `/` 逐级 `-L`）、`log_file_setup_elevated`（`--caller-uid` 须为数字，`--log` 须为调用者所有的已存在普通文件且路径链无符号链接，否则 `LOG_FILE=""` 只写 stderr、不 mkdir/touch/chmod/新建）；`elevated_write()` root 检查后先调它；`dd` stderr 改 `${LOG_FILE:-/dev/null}`；`diskutil list` 重定向加 `[ -n "${LOG_FILE}" ]` 守卫；父进程提权命令追加 `--caller-uid '$(id -u)'`；验证：旧版 5 项泄漏 + 1 正向对照复现，修复后 `d1059_verify.sh` **31/31**、`test-zhuojian-flow.sh` **107/107**；重打包（九）macOS zip 126,237 B `4715dfe6…`；边界：WSL 复现，非真实 macOS / osascript 授权弹窗，D929-2/D1010/D870/D952 未清 |
| 60 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（深挖漏洞：macOS 提权命令以 root 直接执行 `.app` 内用户可写脚本 + Perl 校验器，旧账 D929-2，CR-033，2026-12-25，D1060） | 父进程确认瞬间算 `SELF`/`VERIFY_PL` SHA-256（非 64 位 hex 或字段含 CR/LF 拒绝提权）；提权命令改单行 `/bin/bash -c '<固定启动器>' sy-elev '<SELF>' '<SELF_SHA>' '<VERIFY_PL>' '<PL_SHA>' '<uid>' --elevated-write …`；启动器（root）`pathok`（绝对路径、逐级非符号链接、属主 ∈ {root, 调用者}、非 world-writable、目录 group-writable 仅当属主 root、文件非 group/other-writable，否则 exit 99）+ `mktemp -d` 0700 + `pwd -P` 规范化 + 快照两文件 + 副本摘要比对（不等 exit 98）+ `exec` 副本并注入 `--verify-pl/--verify-pl-sha`；子进程 `trap` 清快照目录、`verify_pl_setup_elevated`（摘要/属主 root/非符号链接，否则 die）、`perl_bin` 优先 `/usr/bin/perl`、`zj_classify` 新增 E10（`elevated-refused`）；验证：`d1060_verify.sh` **37/37**（旧版恶意校验器/恶意主脚本 root 执行复现；新版 A/B/C1/C2/J/K/L 全拦、D/M 正向通过、直调 E/F/F2/G/H/I 全拒），`test-zhuojian-flow.sh` **113/113**（T1 新增 6 条提权启动器断言）；重打包（十）macOS zip 128,789 B `5d6fe42a…`（脚本 47,733 B `c26a0ce4…`）；边界：WSL 复现非真实 macOS，同 uid 在点【准】前换文件未防（需签名/root helper，P2 预留），D1010/D870/D952/D1059 遗留未清 |
| 61 | `installer/linux/shuyuan-usb-maker.sh` + `test-zhuojian-flow.sh`（深挖漏洞：Linux 提权命令以 root 直接执行用户可写脚本 + Python 校验器，旧账 D1010，CR-034，2026-12-25，D1061） | 父进程确认后算 `SELF`/校验器 SHA-256（非 64 位 hex 或字段含 CR/LF 拒绝提权，返回 2）；非 root 分支改 `pkexec /bin/bash -c "$(zj_elev_launcher)" sy-elev "<SELF>" "<SELF_SHA>" "<VERIFY_PY>" "<PY_SHA>" "<uid>" --device …`；启动器（root）`pathok`（绝对路径、拒 `//`/`/../`/`/./`/CR/LF、逐级非符号链接、属主 ∈ {root, 调用者}、拒 world-writable、目录 group-writable 仅当属主 root、文件拒 `m&022`；`caller=${PKEXEC_UID:-$5}`）→ `mktemp -d /run/sy-elev.XXXXXX`（回落 `/tmp`）`pwd -P` + `trap rm -rf` + `chmod 700` → 快照两份 → `sha256sum` 复核（不符 exit 98；路径/身份不过 exit 99，stderr `elevated-refused`）→ `exec /bin/bash 副本 --verify-py 副本.py --verify-py-sha "$P4" "$@"`；子进程 `main` 识别 `sy-elev.*` 目录 `trap` 清理、`parse_args` 新增 `--verify-py`/`--verify-py-sha`、`verify_image` root 侧 `verify_py_setup_elevated || die "${VERIFY_ERR}"`、`find_verify_py` 优先 `VERIFY_PY`、`py_bin` 优先 `/usr/bin/python3`；`zj_classify` 新增 `E10`，`zj_act_write_and_finish` 对 spawn 返回 2 / 子进程 98/99 走 E10 失败页；`test-zhuojian-flow.sh` 新增 T12 19 条（静态断言 + 启动器 `bash -n` + 启动器文本断言） → **114 PASS / 0 FAIL**；`d1061_verify.sh`（WSL root + uid1000/501，mock pkexec 记录 argv + `PKEXEC_UID`）**54 PASS / 0 FAIL**（旧版 `old_A=1`/`old_B=1` 复现；新版 NEW-A/B/C1/C2/J/K/L/N 拒、NEW-D/M 放行、直调 E/F/F2/G/H/H2 拒、NEW-O/Q 98、NEW-I 99、NEW-P rc=2 未调 pkexec）；重打包（十一）Linux tar.gz 46,492 B → **49,533 B** sha256 `3cd1f69b…`，包内脚本 62,089 B（1324 行）与工作树同 `803b3a95…` |
| 62 | `installer/linux/shuyuan-usb-maker.sh` + `test-zhuojian-flow.sh`（深挖漏洞：Linux 提权子进程 --log 一次性路径校验，校验后换符号链接让 root 追加/改权限任意文件，旧账 D870 第 2 项，CR-035，2026-12-25，D1062） | 新增全局 `LOG_FD=""`；`log_file_setup` pkexec 分支（`EUID==0 && PKEXEC_UID`）预检后 `{ exec 9>>"${LOG_FILE}"; } 2>/dev/null` 钉住 fd 9 → `stat -L -c '%u'` / `stat -L -c '%F'` 复核 `/proc/self/fd/9`（属主 == PKEXEC_UID、类型 ∈ {regular file, regular empty file}；不符 → `exec 9>&-`、`LOG_FILE=""`、丢弃文件日志并 warn）→ `chmod 600 /proc/self/fd/9`、`LOG_FD="9"`、return（不再走 mkdir/touch/chmod by path）；`log()` 改 `if [[ -n "${LOG_FD}" ]]; then printf … >&"${LOG_FD}" …; elif [[ -n "${LOG_FILE}" ]]; then … >> "${LOG_FILE}"`；`test-zhuojian-flow.sh` 新增 T13 12 条（7 静态 + 5 行为级）→ **126 PASS / 0 FAIL**；`d1062_verify.sh`（WSL root + `setpriv` uid 1000，`PKEXEC_UID=1000` 模拟 pkexec 子进程）**25 PASS / 0 FAIL**（连跑 3 次一致：旧版 30 ms 换链接 5/5 追加命中、高频翻转下 chmod 600 命中；新版 0 命中、fd 9 → `… (deleted)`、victim 1 行、正常路径落盘 600/1000）；重打包（十二）Linux tar.gz 49,533 B → **51,443 B** sha256 `12fff853…`，包内脚本 63,649 B（1354 行）与工作树同 `72713b59…` |
| 63 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（深挖漏洞：macOS 提权子进程 --log 一次性路径校验，校验后换符号链接让 root 追加日志到任意文件，CR-032/D1059 遗留收口，CR-036，2026-12-25，D1063） | 新增全局 `LOG_FD=""`；`log_file_setup_elevated` 预检通过后 `{ exec 9>>"${f}"; } 2>/dev/null` 钉住 fd 9 → perl `open(my $h, "<&=", 9)` + `stat($h)` 复核（`fd_meta` 须等于 `"${uid} 1"`：属主 == 调用者 uid 且 S_IFREG；不符 → `exec 9>&-`、`LOG_FILE=""`、stderr `忽略不安全的日志路径（打开对象不是调用者所有的普通文件）`）→ `LOG_FD=9`、`LOG_ELEVATED_OK=1`；`log_line()` 写 `>&9`（非 fd 路径保留原 `>> "${LOG_FILE}"`）；`dd … 2>&9 || dd_rc=$?`（`dd_rc` 判错）；`"${DISKUTIL}" list "${DEVICE}" >&9 2>&1 || true`；无 perl 时 fail-closed 丢文件日志；`test-zhuojian-flow.sh` 新增 T13 13 条（8 静态 + 5 行为级［root 下 source 后直调］）→ **126 PASS / 0 FAIL**；`d1063_verify.sh`（WSL root，`--elevated-write … --caller-uid 1000`，`/srv/d1063` 下 app 副本、uid1000 经 `setpriv` 换符号链接）**34 PASS / 0 FAIL**（连跑 3 次一致：旧版 30 ms 换链接 3–4/5 命中、victim 1 行 → 4 行；新版 0 命中、`/proc/<pid>/fd/9` 换链接后 → `… (deleted)`、victim 1 行、正常路径三行日志经 fd 9 落盘）；重打包（十三）macOS zip 128,789 B → **129,514 B** sha256 `98e16290…`，包内脚本 50,271 B（1105 行）与工作树同 `641038b1…` |
| 64 | `installer/windows/ShuyuanUsbMaker.cs`（深挖漏洞：Windows 自提权按 `Application.ExecutablePath` 重开 exe，UAC 期间 exe 被改名替换，D952 收口，CR-037，2026-12-25，D1064） | 新增 `selfImageLock`/`HashSelfImageLocked`（`FileShare.Read` 不共享 Delete/Write 打开自身 exe、句柄持有到退出 + SHA-256）、`BuildElevateScript`/`BuildElevateStartInfo`（`FileName` 固定 `%SystemDirectory%\WindowsPowerShell\v1.0\powershell.exe`，`Verb=runas`，`Arguments = -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand <Base64(UTF-16LE)>`；脚本 `$src`/`$want`/`$argB64` 三变量 → `%ProgramFiles%\ShuyuanUsbMaker\elev\run-<guid32>` 显式 DACL（`SetAccessRuleProtection($true,$false)`，`S-1-5-18`/`S-1-5-32-544` FullControl）→ `[IO.File]::Copy($src,$dst,$false)` → 副本 SHA-256 `-ne $want` 即删目录 + `throw '快照摘要与源文件不一致，已拒绝启动'` → `ProcessStartInfo` 从 `$dst` 启动、`WorkingDirectory`=原 exe 目录）、`RunElevatePlan`（测试钩子 `--elevate-plan <文件> [--elevate-plan-wait <毫秒>]`）；`d1064_verify.ps1` **39 PASS / 0 FAIL / 0 SKIP**（旧模型按路径重开执行替换体；新 exe 计划指向系统 PowerShell + 解码脚本在 PS 5.1 实跑：快照 ACL 恰 3 SID / tamper→拒绝 / 真 exe 快照运行；运行中改名·写·删被拒、退出后可改名）；重打包（十四）exe 102,912 B → **109,568 B** sha256 `930a5ff4…` |
| 65 | `installer/windows/collect-install-log.ps1`（深挖漏洞：计划后 `File.Copy` 按路径解引用，换 NTFS junction 把目录外文件复制进 `install-logs/` 并可 `-Upload`，旧账 D870 第 6 项收口，CR-039，2026-12-25，D1066） | 复制改为句柄绑定：新增 C# `SySafeCopy.CopyRegularFile(src, dst, expected, maxBytes)`（`CreateFileW` + `FILE_FLAG_OPEN_REPARSE_POINT`，句柄上复核 `ATTR_REPARSE` / `ATTR_DIRECTORY` / `NumberOfLinks != 1`，`GetFinalPathNameByHandleW` 最终路径与计划路径（`GetLongPathNameW` 归一）不等抛 `source path resolved elsewhere`，句柄大小与读循环受剩余 20 MiB 预算限制，`FileMode.CreateNew` + `Flush(true)`）；复制循环改 `$copiedBytes` / `$maxReportBytes` / `$remain` + `[SySafeCopy]::CopyRegularFile($f.FullName, $outFile, $f.FullName, $remain)`，被换报告整份 `skipped during copy`；旧 `[System.IO.File]::Copy($f.FullName, $outFile, $true)` 删除。`d1066_verify.ps1` 12 PASS / 0 FAIL（连跑 3 次；旧版竞态 `leaked=OUTSIDE_SECRET_D1066`，新版 `rc=1 leaked=[]`；PS 5.1 + pwsh 7 正常路径均通过） | Windows 安装失败日志收集（脚本仍需 Windows PowerShell 5.1 / pwsh 7）；`-Upload` 之后的上传链路未在本轮实测 |
| 66 | `loongarch/patch-3a6000-flash-tool.py`（深挖漏洞：按路径跟随符号链接 + 备份名 `flash.sh.bak.shuyuan.<秒级时间戳>` 可预测被 `copy2` 覆盖目录外文件，旧账 D870 第 7 项收口，CR-040，2026-12-25，D1067） | 读取改 dirfd 逐级 `O_DIRECTORY\|O_NOFOLLOW`（`open_target_dir`）+ `O_RDONLY\|O_NOFOLLOW\|O_CLOEXEC\|O_NONBLOCK` 打开 `flash.sh`、`fstat` 只认普通文件（`read_regular_file`）；备份改 `O_CREAT\|O_EXCL\|O_NOFOLLOW` + `secrets.token_hex(6)` 独占随机名 `flash.sh.bak.shuyuan.<stamp>.<12hex>`（`create_exclusive`，写原字节+`fchmod`+`fsync`，不覆盖已有备份、不跟随链接）；写回同目录独占临时文件 `.flash.sh.shuyuan-<12hex>.tmp` + `fchmod` + `fsync`，替换前 `os.stat(..., follow_symlinks=False)` 复核 `(st_dev, st_ino)`，`os.replace(..., src_dir_fd=dir_fd, dst_dir_fd=dir_fd)` + fsync 目录；符号链接 `ELOOP` rc1、FIFO 非普通文件 rc1；移除 `shutil`/`read_text`/`write_text`/`is_file`。`d1067_verify.py` 15 PASS / 0 FAIL（连跑 3 次；旧版：预置备份链接覆盖 victim、`flash.sh`/目录链接写穿；新版全部拒或原样） | 修补 `vendor/loongson/ls3a5000/tools/flash_tool/flash.sh` 时使用；WSL Linux 动态验证，未上 3A6000 真机；`root` 参数为信任锚点 |
| 67 | `installer/linux/shuyuan-usb-maker.sh` + `test-zhuojian-flow.sh`（深挖漏洞：pkexec 子进程 root 侧日志 CR-035 残留——预检 `stat` → bash `exec 9>>` 间被同 uid 换成悬空符号链接，root 以 `O_CREAT` 在任意路径新建 root 属主空文件；fd 9 无 `O_CLOEXEC` 被所有子进程继承，CR-041，2026-12-25，D1068） | root 侧日志改由 python3 接收器子进程（`LOG_SINK_PY`）`os.open(path, O_WRONLY\|O_APPEND\|O_NOFOLLOW)`（不 `O_CREAT`，悬空链接 → `ELOOP` 不新建文件）+ `os.fstat` 复核普通文件/属主 == `PKEXEC_UID` + `os.fchmod(fd, 0o600)` + `fcntl(fd, F_SETFD, FD_CLOEXEC)`，读管道落盘（拒绝/异常也读到 EOF 再退，防 SIGPIPE 杀脚本）；bash 只持动态管道写端 `LOG_FD`（`exec {LOG_FD}> >(…)`，不再固定 9），`main` EXIT trap 先 `log_sink_close`（关管道 + `wait` 接收器）再清快照目录；`test-zhuojian-flow.sh` T13 改写 7 静态 + 5 行为级。`d1068_verify.sh` 55 PASS / 0 FAIL（连跑 3 次；旧版自然竞争 5–11/20、放大窗口 1/1 落地 `regular empty file\|0:0\|644\|0`、子进程 `9 -> 日志文件`；新版 0 落地、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC\|O_APPEND\|O_WRONLY`、子进程只继承 `10 -> pipe:[…]`）；重打包（十五）tar.gz 54,732 B / `827f4f1c…15a9` | 仅 Linux 端；WSL root + `setpriv` uid1000 动态验证；无 python3 时丢弃文件日志（fail-closed）；管道写端仍被 root 子进程继承（非日志文件 fd、同信任域） |
| 68 | `installer/macos/ShuyuanUsbMaker.app/Contents/MacOS/shuyuan-usb-maker` + `test-zhuojian-flow.sh`（深挖漏洞：macOS 提权子进程 root 侧日志 CR-036 残留——预检 stat/lstat → bash `exec 9>>` 间被同 uid 换成悬空符号链接，root 以 `O_CREAT` 在任意路径新建 root 属主空文件；fd 9 无 `O_CLOEXEC` 被所有子进程继承，CR-042，2026-12-25，D1069） | root 侧日志改由 perl 接收器子进程（`LOG_SINK_PL`，只用 `use strict; use Fcntl ();`）`sysopen($h, $path, O_WRONLY\|O_APPEND\|O_NOFOLLOW)`（不 `O_CREAT`，悬空链接 → `ELOOP` 不新建文件）+ `stat($h)` 复核普通文件/属主 == `--caller-uid` + `chmod(0600, $h)` + `fcntl($h, F_SETFD, FD_CLOEXEC)`，读 stdin 管道写全落盘（拒绝/异常也读到 EOF 再退，防 SIGPIPE 杀脚本）；bash 只持进程替换管道写端 fd 9（bash 3.2 无 `{var}>` 动态 fd，不是日志文件句柄），`log_sink_close` 挂 EXIT trap（`sy-elev.*` 先关管道 `wait` 接收器再清快照目录）；`test-zhuojian-flow.sh` T13 改写 9 静态 + 11 行为级。`d1069_verify.sh` 88 PASS / 0 FAIL（连跑 3 次；旧版自然竞争 60 次命中 3–4 次落地 `regular empty file\|0:0\|644\|0`、`lstat` 闸门 1/1 落地、子进程 `9 -> 日志文件`；新版 0 落地、接收器日志 fd `fdinfo flags=02502001` 含 `O_CLOEXEC\|O_APPEND\|O_WRONLY`、子进程只继承 `9 -> pipe:[…]`）；重打包（十六）zip 130,989 B / `828234b6…07c9` | 仅 macOS 端；WSL root + `setpriv` uid1000 动态验证（perl 5.34 代 macOS 5.30）；缺 perl 时丢弃文件日志（fail-closed）；管道写端 fd 9 仍被 root 子进程继承（非日志文件 fd、同信任域）；bash 3.2 无动态 fd |


> 安全启动与分发架构预留（P2，当前不启用签名）：见 `docs/SECURE_BOOT_AND_DISTRIBUTION.md`。

示例（WSL2 内）：

```bash
chmod +x scripts/*.sh
./scripts/00-prepare-env.sh
./scripts/01-sync-source.sh ~/openharmony_loongarch
cd ~/openharmony_loongarch
./scripts/02-build.sh qemu-x86_64-linux-min
```

3A6000 刷机前（只改脚本 + 只读检查，不刷盘）：

```bash
python3 scripts/loongarch/patch-3a6000-flash-tool.py /root/oh
bash scripts/loongarch/check-3a6000-flash-tool.sh /root/oh
bash scripts/loongarch/check-3a6000-p0-image.sh /root/oh/out/ls3a5000/packages/phone/images
```

## 产品选择（2026-11-29 已实证）

- `qemu-x86_64-linux-min`：**已实证**的最小虚拟机镜像（`vendor/ohemu`），五层 SA 全量镜像与跨 SA demo 已跑通；`02-build.sh` 默认产品。
- `qemu-loongarch64-linux-min`：**2026-11-29 已实证**的 LoongArch64 最小虚拟机镜像；五层发布、`shuyuan_status` 与跨 SA demo 全部通过，作为 3A6000 真机移植的架构基线。
- `ls3a5000@loongson`：3A5000/3A6000 7A 系列主板 PC 镜像（`vendor/loongson`，`product_name=ls3a5000`），硬件调试阶段使用。该产品原配置**不含枢元组件且 `build_selinux=false`**，编译前先跑 `loongarch/port-product-shuyuan.sh`；真机步骤见 [`19-3A6000真机迁移准备.md`](19-3A6000真机迁移准备.md)。
- `ohos-main` 基线（manifest `cb20890`，2025-02-28）**没有 `loongpc` 产品**，`device/board/loongson` 下只有 `ls3a5000`；但 `device_board_loongson` / `vendor_loongson` 的 `public/ohos-pc` 分支新增了 **`7a2000` 板级与 `loongpc` PC 产品**（含 Display HDI、Mesa、ArkUI、音频、Wi-Fi/蓝牙），该分支不在当前 manifest，需单独 worktree 评估。详见 [`21-3A6000板级BSP路线判断.md`](21-3A6000板级BSP路线判断.md)。

## QEMU 五层 SA 冒烟

全量镜像构建完成后，在 Windows 侧执行：

```powershell
pwsh -File scripts/qemu-smoke-test.ps1          # 只查五层发布、param_watcher、无 panic
pwsh -File scripts/qemu-smoke-test.ps1 -Demo    # 额外查跨 SA demo 完整链路
```

WSL 无 `/dev/kvm` 时 QEMU 走 TCG，启动可能到 70s 以上；脚本默认超时 120s，demo 模式建议 `-TimeoutSec 150`。详细记录见 [`14-QEMU五层SA验收记录.md`](14-QEMU五层SA验收记录.md)。

LoongArch64 冒烟走独立入口：

```powershell
pwsh -File scripts/qemu-smoke-test-loongarch.ps1
```

脚本会复制镜像、注入一次性的 `shuyuan_verify` 服务与 `shuyuan_verify.sh`，按正确盘序 `updater → system → vendor → userdata` 启动，并从 `userdata` 镜像读回 `shuyuan_status.log`、`shuyuan_demo.log` 与 `shuyuan_selinux.log`。判定不只查 `final=done`，还要求每层 `ret=0`、`status_rc=0`、`demo_rc=0`、授权 `verdict=0`、协作派发与任务收口状态一致；启用 SELinux 后 `Publish` 行可能不进内核日志，此时以 SAMgr 查询 `present=1` 为准。默认超时 150s（启用策略后服务启动点从 11.8s 推迟到 24.6s，验证脚本自身还要 `sleep 25`）。若镜像里已预置验证脚本（如 enforcing 对照实验，改镜像会破坏标签），用 `SKIP_INJECT=1` 跳过注入；镜像目录可用 `OUT_DIR` 指向替代目录。要求 QEMU 8.1+（`qemu-system-loongarch64`）与 `/usr/share/edk2/loongarch64/QEMU_EFI.fd`。详细移植记录见 [`16-LoongArch64移植记录.md`](16-LoongArch64移植记录.md)，缺陷清单见 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md)。

**2026-12-25 深挖漏洞（D1074，CR-047）**：`scripts/loongarch/shuyuan_verify.sh`（`shuyuan_verify.cfg` L9 `uid: root`）旧 L13–32 用 `>`（4 处）/ `>>`（6 处）把 `/data/shuyuan_selinux.log` / `shuyuan_status.log` / `shuyuan_demo.log` 写在 system(1000) 可写的 `/data` 根 → 预置符号链接让 root 截断 / 追加覆写任意文件、悬空链接新建、预置 FIFO 阻塞。现在 `set -C` + 代码行零 `>>` + 每份日志先 `rm -f` 再 `{ … } > 日志` 一次写出（日志名与 `summary=5/5 ready` / `status_rc=0` / `demo_rc=0` 口径不变，上方冒烟脚本与 `qemu-clean-userdata.sh` 不用改）；PoC 与三次一致结果见 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) CR-047。

**2026-12-25 深挖漏洞（D1075，CR-048）**：验收镜像以 root 拉起的 `shuyuan_demo_client`（`scripts/loongarch/shuyuan_native.cfg` L15 / L19 `uid: root`、`scripts/loongarch/shuyuan_verify.sh` L56）第 9 步跨属主收口探针读 2000 可写的 `/data/local/tmp/shuyuan_guard_task.txt` 再以 root 调 `UpdateTaskStatus(id, "done")` → 灵台 root 白名单放行任意属主任务写终态（2000 自调是 -4）、guard 期望 -4 实得 0 必红。现在 `RunCrossOwnerCloseProbe` 只在调用期间 `setegid(1000)` + `seteuid(1000)`、调用后恢复，降不了就拒发调用返回 -5（fail-closed）；PoC 与三次一致结果见 [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) CR-048。

## 构建环境位置

WSL 发行版、安装包与虚拟磁盘统一放在项目内 `wsl/`（`F:\ShuyuanAgent OS\wsl`），已加入 `.gitignore`，不入库：

```
wsl/
├── dl/                     # wsl_update_x64.msi、ubuntu-base-22.04-amd64.tar.gz
├── Ubuntu-22.04/           # 导入后的发行版，ext4.vhdx 在此
├── bootstrap.sh            # 发行版内依赖安装（阿里云源）
├── setup-wsl.ps1           # 启用 WSL/虚拟机平台并装内核的提权脚本
└── after-reboot.ps1        # 重启后一键：导入发行版 + 装依赖 + repo init
```

重启后执行（普通权限）：

```powershell
powershell -ExecutionPolicy Bypass -File "F:\ShuyuanAgent OS\wsl\after-reboot.ps1"
```

导入命令（管理员启用功能并重启后执行）：

```powershell
wsl --import Ubuntu-22.04 "F:\ShuyuanAgent OS\wsl\Ubuntu-22.04" "F:\ShuyuanAgent OS\wsl\dl\ubuntu-base-22.04-amd64.tar.gz" --version 2
```

> `repo init` 务必带 `--repo-url=https://gitee.com/oschina/repo.git --repo-rev=main`：默认会去 `gerrit.googlesource.com` 拉 repo 自身源码，国内网络实测 504。脚本已内置该参数。

## 待核实项（与 07 手册第 7 节一致）

以下内容脚本未写死，进入真实源码树后逐项核对：

1. 宿主编译依赖的完整清单与版本（含 OpenJDK 版本、Python 版本）。
2. `hb` 构建工具的独立安装方式与命令名。
3. 预编译二进制下载脚本是否存在、参数是否变化。
4. 产品配置中 `subsystems` / 部件登记的实际字段写法。
5. 板级目录与产品名是否随移植分支更新。

## 红线提醒

- 本阶段只做环境与编译链路，**不在脚本内加入任何模型调用、Prompt 拼接或推理逻辑**。
- QEMU 最小镜像默认没有策略；五层策略的落位与启用见 `scripts/loongarch/sync-sepolicy.sh` 与 `17-漏洞与Bug审计.md` 第 6 节。permissive 阶段先收 `avc`，不要直接切 enforcing。

## SELinux 策略落位

`scripts/loongarch/sync-sepolicy.sh [OHOS_ROOT]` 把仓库内 `src/foundation/shuyuan/sepolicy` 的五层 `.te` 与 `service_contexts` 复制到源码树的策略扫描路径：

```
base/security/selinux_adapter/sepolicy/ohos_product/shuyuan/
├── system/*.te              # 五个域与服务标签 + shuyuan_client 验证客户端域
└── public/
    ├── service_contexts     # 9901–9905 标签映射
    └── file_contexts        # 客户端二进制 -> shuyuan_client_exec
```

策略只有在 `sepolicy/base`、`sepolicy/ohos_policy`、`ohos_product` 这三类目录下才会被 `scripts/build_policy_api.py` 收集；`ohos_product` 始终参与扫描，因此 QEMU 产品不需要额外配置策略路径，只需要 `build_selinux: true` 与 `security` 子系统里的 `selinux_adapter` 组件。

## enforcing 两步

先做只读门禁：

```bash
bash scripts/loongarch/check-image-selinux.sh /root/oh
```

它检查 `system/vendor_image_conf.txt` 是否带有效 `--file_context`、`mkextimage.py` 是否还有 `-S` 拼接路径；如果镜像已存在，还会用 `debugfs` 读 `init_exec` / `samain_exec` / `vendor_etc_file`。**0 FAIL 才继续。**

镜像配置默认没传 `--file_context`，导致构建期不写 `security.selinux` 标签（`mkextimage.py` 只在收到该参数时才给 `e2fsdroid` 加 `-S`）。补一次配置即可：

```bash
# 1) 给 system/vendor 镜像配置补 --file_context（幂等，带 .before-filctx 备份）
bash scripts/loongarch/enable-image-file-contexts.sh /root/oh

# 2) 只重建镜像并直接切 enforcing（约 1090 步，不必全量构建）
./build.sh --product-name qemu-loongarch64-linux-min --no-prebuilt-sdk --load-test-config false \
  --build-target build/ohos/images:system_image \
  --build-target build/ohos/images:vendor_image \
  --gn-args linux_kernel_version="linux-5.10" --gn-args selinux_adapter_enforce=true

# 3) 起机（镜像里需预置验证客户端 cfg，否则脚本会注入无标签文件）
SKIP_INJECT=1 OUT_DIR=/root/oh/out/qemu-loongarch64-linux BOOT_TIMEOUT=200 \
  bash scripts/qemu-smoke-test-loongarch.sh
```

判定不再依赖 `/data` 日志：`SKIP_INJECT=1` 会进入 enforcing 判定分支，只认 `load_policy success` 加三个客户端（`shuyuan_status_native`、`shuyuan_demo_native`、`shuyuan_guard_native`）的 `exit code : 0`，通过时打印 `SMOKE OK (enforcing)`。其中 guard 以 uid 2000 跑 `shuyuan_status --guard`，只有“越权全部被拒”才返回 0。`insert SA` 降为 `INFO`：SAMGR 的串口打点通道会整轮静默（同一镜像换轮次就没了），拿它当判据会出假失败；客户端 `exit 0` 本身已证明五层可查、跨 SA 可调。

验证客户端 cfg 属测试件、不进包：打包后注入并补标签即可——`debugfs -w -R "write <cfg> /system/etc/init/shuyuan_native.cfg"`，再 `debugfs -w -R "ea_set /system/etc/init/shuyuan_native.cfg security.selinux u:object_r:system_etc_file:s0"`。注意 `debugfs` 不做符号链接解析，必须写 `/system/etc/init/...` 而不是 `/etc/init/...`；`write` 的参数按空格切分，源路径不能带空格，先把 cfg 拷到 `/root/` 再写入。

时序上不再赌固定 `sleep`：`shuyuan_native.cfg` 只 `sleep 5`，真正的等待交给客户端自己轮询——`shuyuan_status` 内置重试（每 2s 一轮，默认 90s 超时，`SHUYUAN_STATUS_TIMEOUT` 可覆盖），成功才返回 0。实测从 `samgr.ready` 到五层就绪的间隔在 2.7s–11s 之间浮动，且客户端可能比五层起得还早（`loong-smoke.p1CvUV`），单次查询必踩空。

同步源码请走 `scripts/loongarch/sync-source.sh`，不要裸用 `rsync -a`：保留源时间戳会让 ninja 认为目标文件无需重编，产出“新库 + 旧对象”的混合镜像，表现为同一份代码时过时不过（一轮 demo 莫名 `exit 1`、重编后又正常，就是这类问题）。脚本会在同步后统一 `touch`。 脚本现在先在目标同级 staging 全量镜像再整目录原子换入，源中删除的文件不会遗留；目标或源根目录为符号链接、源目录为空会直接拒绝。

三个验证客户端都不依赖固定延时：`shuyuan_status` 轮询五层 `IsReady`，`shuyuan_demo_client` 先等五个 SA 全部可见再开跑，`shuyuan_status --guard` 等 demo 的任务真正进入 `done` 才做越权探测。TCG 下 `samgr.ready` 到五层就绪实测从 2.7s 到 7.2s 不等，固定 sleep 只能靠运气。

策略文件位置有个坑：`obj/base/security/selinux_adapter/policy.31`（约 478 KB）不是装机产物，真正进 `system.img` 的是 `obj/base/security/selinux_adapter/developer/policy.31`（约 503 KB，落到 `/system/etc/selinux/targeted/policy/policy.31`）。比对策略版本要看后者；另外二进制策略的 allow 位图是定长的，**加规则不改变文件大小**，别拿体积当判据。

旧镜像（构建时未带标签）可用 `scripts/loongarch/relabel-images.sh <OUT_DIR> <DST_DIR> --enforce --native-cfg scripts/loongarch/shuyuan_native.cfg` 事后补标签，属回退手段。
