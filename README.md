<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/logo/shuyuan-logo-primary-transparent-white-256.png">
    <img src="assets/brand/logo/shuyuan-logo-primary-transparent-dark-256.png" width="96" alt="枢元主标（A3 负空间方环，透明底）">
  </picture>
</p>

<h1 align="center">枢元智能体操作系统</h1>

<p align="center"><strong>Shuyuan AgentOS</strong> · 无闭环，不动作</p>

<p align="center">
  <a href="WHITEPAPER.md"><strong>工程白皮书 0.2-draft</strong></a> ·
  <a href="WHITEPAPER-OPENSOURCE.md"><strong>开源白皮书 0.1-draft</strong></a> ·
  <a href="DESIGN.md">设计规范</a> ·
  <a href="downloads/usb-maker/README.md"><strong>安装 U 盘制作工具（Windows · Linux · macOS · OpenHarmony · 最新 v2.3.1）</strong></a> ·
  <a href="https://github.com/cnbprd/Shuyuan-AgentOS">GitHub</a>
</p>

> 以智能体调度为第一性职责的专用系统底座。
> 基于 OpenHarmony 部件化架构，面向龙芯 3A6000（loongarch64）交叉编译，通过自定义 SystemAbility（SA）将意图路由、Agent 注册发现、Skill 调度与执行治理植入系统启动链路，而非寄居在应用沙箱内。

## 白皮书

> **Agent OS 的难点不在模型能力，而在动作闭环。**

枢元 OS 不试图再做一个“会聊天的应用”，而是把意图、执行、审批、验收和收口写进操作系统底座。白皮书完整说明五层 SA 的分工、五条闭环链路、当前实现证据，以及仍然不能宣称的部分。

- **工程验证稿**：[`WHITEPAPER.md`](WHITEPAPER.md)，`0.2-draft`（2026-12-10），以代码、QEMU/主机测试与未闭环边界为准。
- **开源叙事稿**：[`WHITEPAPER-OPENSOURCE.md`](WHITEPAPER-OPENSOURCE.md)，`0.1-draft`（2026-12-12），含 A–D 公开摘要与正文，说明项目定位、隐私宣言、古典叙事与工程映射、算力自治规划、系统哲学与治理方法论、开源承诺；不替代工程证据。
- 核心命题：无闭环，不动作
- 当前证据：五层 SA 在 QEMU 中 `5/5 ready`，闭环状态机主机测试 `182/182 PASS`
- P0 真机验收判据：串口/HDMI 文本控制台跑通 `EFI stub`、`Linux version 6.6.76`、NVMe 挂载与 `shuyuan_status` 的 `5/5 ready`；当前 3A6000 尚未点亮，以上是验收目标，不是已完成记录；不要求桌面、Logo、开机动画
- 明确边界：真机 3A6000 尚未点亮；任务账本已有追加式 WAL、资源账本已有可选 WAL，两者均有 4 MiB 快照压缩；任务 WAL 压缩前保留 `.archive.1/.archive.2` 两代，QEMU 预置 4,480,759 B 后实测主 WAL 4,806 B、`.archive.1` 4,480,885 B；QEMU 单探针跨重启与启动对账已验证（含终态残留/孤儿 fixture），4,480,000 B 资源 WAL 启动压缩为空账本、typed 写入 7 条后 701 B 已验证，45,365 条/4,480,029 B 任务 WAL 压缩到 36 条/5,326 B 已验证；主机侧已完成 WAL 部分写/fsync/rename/父目录 fsync 故障注入（17 模式 138 项检查，含归档只读校验、复制归档后重放与离线恢复 API），QEMU `system_Z` 把 4,616,124 B 任务 WAL 压缩到 5,329 B、36 条；周期对账代码已接但未单独注入验证，真实掉电/内核崩溃未做；资源 `ReleaseAll` 的 X 追加/fsync 失败已做主机注入；审批未闭环、死信不可重放

[**阅读工程白皮书全文 →**](WHITEPAPER.md) · [**阅读开源白皮书 →**](WHITEPAPER-OPENSOURCE.md)

## 项目速览

> 绝不拿用户数据去换所谓的高级智能。坚持端侧计算与分布式算力池，把数据的所有权和 AI 的调度权，彻底交还给用户。

枢元 Agent OS 是一款基于 OpenHarmony 部件化架构、面向 LoongArch（龙芯）平台自研的智能体操作系统。它不是一个大模型的外壳，而是“多角色、多任务、资源动态调配”的综合智能调度中枢：底座只负责注册、路由、编排、治理与收口；大模型（Agent）的推理循环外置于独立进程。

### 核心特性

- **古典叙事，现代工程**：命名取《诗经》与古代行政体系；太极/八卦只作叙事，不作为服务注册表、权限模型或 UI 符号，视觉仍按 `DESIGN.md` 去符号化。
- **系统级门禁**：用户态 `知止/敬止(9905)` 审批 + `屏藩`（SELinux/沙箱）强制；高风险或跨信任边界的动作才走审批，不是每个 I/O 都弹窗。
- **自愿算力池（规划中）**：`太仓`/`调鼎` 的目标是把局域网异构设备组织为可计量、可撤回的算力池；当前 `distributed: false`，dsoftbus 特性仍有代差，不能写成已具备。

### 架构一句话

`灵台(9901)` 调度，`监观(9902)` 感知，`和鸣(9903)` 协作，`令终(9904)` 收口，`知止/敬止(9905)` 治理；`维岳` 底座、`载阳` 启动、`造梁` 硬件与资源、`九皋` Skill 网关、`通政` IPC 总线、`屏藩` 安全边界；`仲谋` 推理、`百工` 执行、`灵枢` 人格、`纳言` 听说译。详细分层见 [`01-命名体系.md`](01-命名体系.md) 与 [`02-架构分层与职责.md`](02-架构分层与职责.md)。

### 运转机制

`灵枢`（人格）/ `纳言`（语音·意图）→ `监观` 捕获事件，生成 `简书` → `通政` 送达 `灵台` → `仲谋` 规划 → `知止` 审批 + `屏藩` 强制 → `百工` 经 `九皋` 执行 → `令终` 收口 → `维岳空间` 归档/审计。

### 当前状态

- ✅ QEMU x86_64 / LoongArch64：五层 SA 启动、注册，`shuyuan_status` 实测 `5/5 ready`，跨 SA demo `final=done`。**这是 SA 就绪与演示链路，不是审批—执行—审计业务闭环完成。**
- ✅ `linux-6.6` + `ls3a5000_min`：已产出 `system.img`、`vendor.img`、`userdata.img`、`vmlinux.efi`、`efi.img` 等主镜像；`sys_prod.img`/`chip_prod.img` 仍缺件，不能写“完整全量”。
- 🚀 **下一步 P0**：3A6000 真机刷入点亮；DRM/1080P 不是 P0 门槛，串口/NVMe/五层 SA 才是。执行清单见 [`38-真机路线与优先级.md`](38-真机路线与优先级.md)，整轮串口抓取见 [`46-真机试跑全流程抓取方案.md`](46-真机试跑全流程抓取方案.md)。
- **开源**：Apache-2.0；官方仓库不设闭源分支。“永久”是治理承诺，不是许可证附加条款；第三方仍可按 Apache-2.0 闭源分发。

## 1. 项目定位

| 项 | 内容 |
| :--- | :--- |
| 中文名 | 枢元智能体操作系统 |
| 英文名 | Shuyuan AgentOS |
| 项目代号 | 枢元（Shuyuan；工程命名空间 `shuyuan`） |
| 仓库标识 | `Shuyuan-AgentOS`（GitHub slug；英文名 Shuyuan AgentOS 的连字符写法） |
| 技术基线 | OpenHarmony（标准系统） + 自研系统服务（SA） |
| 目标硬件 | 龙芯 3A6000，CPU 架构 loongarch64 |
| 宿主构建环境 | Ubuntu 22.04 LTS（物理机或 Win11 + WSL2） |
| 核心工程对象 | 一个或多个自定义 SA，与 `samgr`、`installs` 同级，由 `init` 经 `sa_main` 拉起 |
| 第一版边界 | SA 只做路由、注册、编排与治理；推理循环（ReAct 等）由独立的 Agent 运行时进程承载，不在 SA 内实现 |
| 核心定义 | 目标是**可靠地组织智能**，不是让系统自身推理；智能成为底座能力，而非外挂应用（见 `08-设计基线-组织智能.md`） |
| 当前状态 | 五层 SA 已在 `qemu-x86_64-linux-min` 与 `qemu-loongarch64-linux-min` 全量镜像中实际启动；LoongArch64 的五层 `Publish`、`shuyuan_status`（5/5 ready）与跨 SA demo（`final=done`）已连续严格冒烟通过；SELinux 已在 LoongArch64 QEMU 产品接线，permissive 下五层各自进入独立域并跑通全链路，enforcing 下策略可加载、五个 SA 全部注册、原生客户端查询与跨 SA 调用均返回 0；真机产品 `ls3a5000` 首次接入枢元后编译暴露“产品配置比源码基线新一代”的系统性错位（13 个组件无对应仓库、dsoftbus 特性不被支持），已脚本化裁剪并记录；随后生成最小真机产品 `ls3a5000_min`：GN 配置通过、枢元用户态全部编出；5.10 内核路线因 BSP 缺件与版本漂移放弃，已切到 **linux-6.6** 路线——6.6 源码树自身的编译缺陷脚本化修复后，`ls3a5000_min` 于 2026-12-03 09:05 全量构建成功，已产出 `system.img`（1.5 GB）、`vendor.img`（256 MB）、`userdata.img`（1.4 GB）、`vmlinux.efi`（38 MB）、`efi.img`（64 MB）等完整镜像；镜像内已核对五层 SA 库、`shuyuan_status`/`shuyuan_demo_client`、SELinux `policy.31`（503,220 B）；真实 3A6000 硬件刷入、启动与 `hidumper` 三验待后续。P1 专用日志类型已在 QEMU enforcing 下落盘：`/data/shuyuan/status.log` 实测写入 `rc=0 present=5 ready=5`，新增类型 AVC 0（见 `14-QEMU五层SA验收记录.md`、`19-3A6000真机迁移准备.md`、`17-漏洞与Bug审计.md`）。**2026-12-10 闭环补充**：令终任务账本已落追加式 WAL、4 MiB 快照压缩、TTL 扫描、`UNKNOWN` 超时对账与死信终态；资源账本已接 IPC 9/10/11，任务终态、TTL 过期、对账超时均自动清退，主机测试 `182/182 PASS`，x86_64/LoongArch64 构建通过，QEMU `system_Q` 双启动与 `system_S` 资源/TTL 版本三条测试均 `exit 0`；资源账本已支持可选追加式 WAL（Acquire/Release/ReleaseAll 重放、Reset 截断、崩溃半行截断、损坏记录拒绝）与 4 MiB 快照压缩，服务启动尝试 `/data/shuyuan/resource.wal` 等路径，已在 QEMU 单探针跨重启路径实测，启动对账已用 fixture 验证终态残留/孤儿租约释放；周期对账代码已接，未单独注入验证；真实掉电/内核崩溃未做，资源 `ReleaseAll` 的 X 追加/fsync 失败已做主机注入；完整业务编排（知止审批/百工回执/和鸣校验）尚未接入。**2026-12-11 图形支线**：`gsgpu` 测试内核（#3，EFI 28,587,008 B）与六模块包已编出，`system-gsgpu-test.img` 已注入六模块，`efi-gsgpu-test.img` 与 `flash-test/` 硬链接刷机目录已备；仅完成编译/镜像/门禁，未上真机 `insmod`/probe，不得写成 P0 通过。提交以仓库 HEAD 为准 |

**不做什么**：第一版不替代 OpenHarmony 原生 `AgentManagerService`（二者并行，原生服务面向通用应用接口，枢元 SA 作为底层专属调度中枢）；不追求完整发行版功能，按阶段三的裁剪清单收敛到最小必要组件集。

## 2. 七层命名体系

| 层级 | 命名 | 工程标识符 | 一句话职责 |
| :--- | :--- | :--- | :--- |
| 底座 / 内核 | 维岳 | `weiyue`（base） | 底座如山，稳固可依：内核、BSP、基础系统服务 |
| 启动阶段 | 载阳 | `zaiyang`（boot） | 系统启动、智能就绪：启动链路、时序绑定、就绪里程碑 |
| 调度中枢 | 灵台 | `lingtai`（nexus） | 观察、规划、编排的智能中枢：意图路由、Agent/Skill 调度 |
| 感知层 | 监观 | `jianguan`（perception） | 系统感知环境与任务状态，向上供给观测数据 |
| 协作机制 | 和鸣 | `heming`（collab） | 多 Agent、多 Skill 协同编排 |
| 任务闭环 | 令终 | `lingzhong`（closure） | 任务善始善终、可收敛，结果回写与状态终结 |
| 治理 / 审批层 | 敬止 | `jingzhi`（governance） | Agent 行为有边界、可审批、可审计，横切所有动作出口 |

> 命名释义与标识符转写规范见 [`01-命名体系.md`](01-命名体系.md)。产品 / UI 名（通政司、少府、九皋阁、灵枢、律历台等）的四层映射见 `01` 第 5.3 节；屏幕方位见 [`24-UIUX设计基线与冲突裁决.md`](24-UIUX设计基线与冲突裁决.md) 第 2.1 节。

## 3. 架构总览

```
┌─────────────────────────────────────────────────────────┐
│  敬止 jingzhi（治理/审批层 · 横切）                     │
│  权限边界 · 动作审批 · 审计日志 · 合规校验                  │
├─────────────────────────────────────────────────────────┤
│  灵台 lingtai（调度中枢）                                  │
│  意图路由 · Agent 注册发现 · 规划编排 · Skill 调度          │
│      ▲                ▲                ▲                  │
│      │ 状态供给        │ 协同请求        │ 闭环回写          │
│  监观 jianguan     和鸣 heming      令终 lingzhong          │
│  环境/任务感知      多 Agent/Skill 协同  任务收敛与终结      │
├─────────────────────────────────────────────────────────┤
│  载阳 zaiyang（启动阶段）：init 拉起 · bootevent 时序 · 就绪 │
├─────────────────────────────────────────────────────────┤
│  维岳 weiyue（底座/内核）：内核 · BSP · samgr · safwk ·    │
│  init · bundle_mgr · hilog · 最小系统服务集                │
└─────────────────────────────────────────────────────────┘
```

- **依赖方向单向**：维岳 → 载阳 → 灵台；监观供数、和鸣编排、令终收敛；敬止横切所有执行出口，不被业务层反向依赖。
- **详细分层职责、边界与数据流**见 [`02-架构分层与职责.md`](02-架构分层与职责.md)。

## 4. 文档索引

| 文档 | 内容 |
| :--- | :--- |
| [`WHITEPAPER.md`](WHITEPAPER.md) | 工程白皮书：问题定义、第一性原理、五层架构、五条闭环、当前实现、验证证据与边界 |
| [`WHITEPAPER-OPENSOURCE.md`](WHITEPAPER-OPENSOURCE.md) | 开源白皮书：项目定位、隐私宣言、古典叙事与工程映射、算力自治规划、系统哲学与治理方法论（矛盾论调度/实践论闭环/广泛准入与单点否决/可撤回算力）、开源承诺与未实现边界 |
| [`DESIGN.md`](DESIGN.md) | 设计规范：抽象去符号化品牌视觉（旧太极芯片已冻结/A3 主标定稿/全息光丝球/知止结界）、壁纸资产、无状态栏磁贴适配、ArkUI 与开机视觉边界（含 `bootevent.boot.completed` 退出链路校正） |
| [`01-命名体系.md`](01-命名体系.md) | 七层命名释义、工程标识符转写、命名禁忌 |
| [`02-架构分层与职责.md`](02-架构分层与职责.md) | 分层依赖、数据流、各层职责边界、原生机制映射 |
| [`03-工程骨架规划.md`](03-工程骨架规划.md) | 部件目录、SA ID/进程/域分配、三件套清单、IPC 接口草案、裁剪清单 |
| [`04-启动时序-载阳.md`](04-启动时序-载阳.md) | 启动链路、就绪里程碑、观测参数、验证命令 |
| [`05-阶段路线与验证节点.md`](05-阶段路线与验证节点.md) | 阶段划分、时间预估、验证点、回退策略 |
| [`06-风险与不确定项.md`](06-风险与不确定项.md) | 风险登记、不确定度标注、信息来源说明 |
| [`07-阶段一自研手册.md`](07-阶段一自研手册.md) | 环境准备、部件放置、编译、上机验证、SELinux 排查、待核实项 |
| [`08-设计基线-组织智能.md`](08-设计基线-组织智能.md) | 第一性原理：组织智能而非自身推理；底座/运行时职责边界与设计红线 |
| [`09-跨SA调用链与测试客户端.md`](09-跨SA调用链与测试客户端.md) | 一次意图生命周期时序、串通测试客户端结构、上机验证判据与待核实项 |
| [`10-进树核对清单.md`](10-进树核对清单.md) | 阶段零上机逐项打勾清单：配置一致性、构建登记、IPC 序列化、属性、板级、观测判据 |
| [`12-QEMU验证线.md`](12-QEMU验证线.md) | QEMU 最小闭环验证计划：启动、9901 注册、hidumper 与 IPC 三验 |
| [`13-认证与合规清单.md`](13-认证与合规清单.md) | 已完成的开源合规项、外部兼容性认证、可选提交签名 |
| [`14-QEMU五层SA验收记录.md`](14-QEMU五层SA验收记录.md) | x86_64 与 LoongArch64 全量镜像实测：五层 SA 发布、跨 SA demo、严格冒烟脚本与边界 |
| [`16-LoongArch64移植记录.md`](16-LoongArch64移植记录.md) | LoongArch64 构建、QEMU/EFI 环境、移植补丁、盘序与 Rust std 哈希库问题、复现命令 |
| [`17-漏洞与Bug审计.md`](17-漏洞与Bug审计.md) | 阶段一收口后的 P0/P1 缺陷：SELinux 未构建、授权边界、冒烟假通过、构建可复现性与资源上限 |
| [`18-磁贴交互设计边界.md`](18-磁贴交互设计边界.md) | 状态磁贴的边界：借鉴“信息前置的状态面板”交互，不复刻视觉标识与商标化名称；新增信息磁贴三层结构与 `TileFeed` 契约；命名门禁见合规脚本 |
| [`19-3A6000真机迁移准备.md`](19-3A6000真机迁移准备.md) | 3A6000 真机迁移：源码树事实、5.10 阻断、6.6 构建成功、镜像清单与 flash_tool 边界 |
| [`20-OpenHarmony与3A6000适配学习笔记.md`](20-OpenHarmony与3A6000适配学习笔记.md) | OpenHarmony 技术知识地图、3A6000/7A2000 适配边界、lsdc/loonggpu 分工与真机路线 |
| [`21-3A6000板级BSP路线判断.md`](21-3A6000板级BSP路线判断.md) | 三条 BSP 路线（最小线/PC 线/商业参考）、`ohos-pc` 分支证据、真机事实采集与决策矩阵 |
| [`22-loongpc路线可行性审计.md`](22-loongpc路线可行性审计.md) | `loongpc`/`7a2000` 资产盘点、RK3568 HDF 模板证据、分阶段可行性与工作量 |
| [`23-7a2000-Stage1内核验证.md`](23-7a2000-Stage1内核验证.md) | 7a2000 Stage 1：6.6.76 内核实际编译、`vmlinux.efi` 产物与哈希、BTF 收尾缺陷、下一步边界；2026-12-16 增补 LA664 统一配置 Stage 1.3 |
| [`24-UIUX设计基线与冲突裁决.md`](24-UIUX设计基线与冲突裁决.md) | 无栏磁贴桌面的冲突裁决、唯一手势地图、2.1 屏幕导航地图、3.1 信息磁贴（窗口/分页/暂停/凭证）、六司设置、灵枢/知止边界与 3A6000 性能预算 |
| [`25-3A6000硬件配置与刷机基线.md`](25-3A6000硬件配置与刷机基线.md) | 3A6000/XC-LS3A6M/Ti600 配置单、串口与启动链、NVMe 内核门槛、分区映射、`flash.sh` 审计与首刷流程 |
| [`26-安全威胁模型与免疫架构.md`](26-安全威胁模型与免疫架构.md) | Agent OS 的威胁重定义、身份/启动/屏藩/知止/九皋/审计六层免疫、知止执行权模型、P0–P3 路线与验收用例 |
| [`SECURITY_MODEL.md`](SECURITY_MODEL.md) | 当前实现可验收的安全边界：INV-1…INV-7、system-local/未来 LAN 暴露面、`task.*` 审批目标、CR-001/CR-002 关闭证据与 CR-003/CR-004/审计/tmp 未决项 |
| [`27-全链路闭环工程约束.md`](27-全链路闭环工程约束.md) | “无闭环，不动作”第一定律、统一任务状态机、五条闭环链路、C++ 硬约束、现状对照与验收用例 |
| [`28-灵枢交互与唤醒词基线.md`](28-灵枢交互与唤醒词基线.md) | 灵枢/纳言/仲谋三层边界、唤醒词、首启第一句、对话树、意图路由、十条例行验收与安全红线 |
| [`29-LG110-gsgpu静态预研.md`](29-LG110-gsgpu静态预研.md) | LG110/7A2000 开源栈静态预研：`gsgpu` 是 DC-enabled 全栈 KMS 而非 GPU-only、B 路线代码级复核（DC 耦合、render-only 再端口而非裁剪）、HDF `drmOpen("loongson")`→`"gsgpu"` 接口点、三条路线与 S0–S4 门禁；测试内核 #3（EFI 28,587,008 B）与六模块（含 `ttm`）已实编，`system-gsgpu-test.img`/`efi-gsgpu-test.img`/`flash-test/` 已备，门禁 PASS（0 FAIL, 0 WARN），但未 `insmod`、未 probe、未真机启动 |
| [`30-开机动画太极演道分镜.md`](30-开机动画太极演道分镜.md) | 《太极演道》五阶段 48 秒概念片分镜、48 帧 bootpic 生产映射、桌面首启 overlay 三轨交付；显性太极/八卦/红印与 `DESIGN.md` 冻结基线的冲突裁决；bootpic 无文字/音频、末帧保持、`bootevent` 退出边界 |
| [`31-安装与工具部署路线.md`](31-安装与工具部署路线.md) | 安装部署三阶段工程路线：`.syos` 部署包与签名、`flash_shuyuan.sh` 安全预检、PXE 边界、Live ISO/ArkUI 安装器门槛、A/B OTA 与 Recovery；含阶段 0 主机侧回刷验证与各阶段信心评分 |
| [`install-logs/README.md`](install-logs/README.md) | 安装失败日志库：安装器写 `SY-LOGS/<report-id>/` 的规则、收集/上传命令、脱敏与保留要求 |
| [`32-纯磁贴意图流桌面.md`](32-纯磁贴意图流桌面.md) | 无任务栏桌面的实施细化：意图流有界优先队列、磁贴数量/排序/布局规则、四类磁贴状态、`24` 手势命中区、百工视窗/简书/少府/通政司命名裁决、灵枢 2.5D 状态机与闪烁红线 |
| [`33-太极归藏关机流程.md`](33-太极归藏关机流程.md) | 拟人化关机：灵枢奏对、岁除清单、知止审计、双印章与 `DESIGN` 冻结基线的冲突裁决、`QUIESCE/SURVEY/TRIAGE/REVIEW/APPROVE/EXECUTE/VERIFY/DRAIN/CLOSE/ANIMATE` 状态机、真实退场日志与无 GPU/动画失败兜底 |
| [`34-灵枢唤醒与奏报机制.md`](34-灵枢唤醒与奏报机制.md) | 灵枢三通道：用户唤起（语音/玉簪/画弧/右缘）、温和奏报（令终/算力）、强制知止；`枢元` 第二唤醒词、双指画弧、双眼红/止字印的冲突裁决；待机玉簪微光与隐私边界 |
| [`35-令终岁除关机清理机制.md`](35-令终岁除关机清理机制.md) | 关机前盘点：冻结、只读扫描、规则/AI 研判、两卷确认、维岳空间归档、撷芳阁隔离、知止令牌、可恢复清理与 SSD 擦除边界；`令终`/`岁除`/`撷芳阁` 职责拆解 |
| [`36-九皋阁全量调出与卷轴星图.md`](36-九皋阁全量调出与卷轴星图.md) | 九皋阁四入口：底边上滑、语音、左下仙鹤能力磁贴、`Super` 问天；悬停归百工、仙鹤只做线稿不做印章；卷轴/星图、单色线框、四类注册、意图搜索与虚拟化性能预算 |
| [`37-律历台太极罗盘设置.md`](37-律历台太极罗盘设置.md) | 律历台四象限：少府/耳目/太仓/知止 + 外环枢机/宗人；A3 罗盘 vs 显性太极的 `DESIGN` 冲突；普通开关三态 vs 红印盖下；灵枢代改设置边界、太仓模型约束模板、知止审计可视化与持久化缺口 |
| [`38-真机路线与优先级.md`](38-真机路线与优先级.md) | P0–P3 真机执行路线：P0 串口/NVMe/五层 SA（DRM 不是门槛）、P1 SELinux permissive→enforcing、P2 `hidumper` 边界与灵枢/纳言/仲谋设计、P3 分布式算力池前置与最小演示；含首刷门禁、证据归档与停止条件 |
| [`39-灵枢人格与状态机.md`](39-灵枢人格与状态机.md) | 灵枢“表演层”：六状态（DORMANT/LISTENING/WORKING/ALERT/NOTICE/CLOSING/FAULT）、台词分层、可复制 Persona Prompt 与修正 Few-Shot；裁决 `维岳=存储`、`九皋=网络`、止字印/斩、双眼红、Persona 注入仲谋等冲突；未改 ASR/TTS/模型 |
| [`40-灵枢3D资产与VRM管线.md`](40-灵枢3D资产与VRM管线.md) | 灵枢三视图/立绘/警戒提示词修正、正交 turnaround 限制、Blender→VRM 管线、Humanoid/Blendshape/SpringBone 拆分、3–5 万面预算与 AI 图生 3D 边界；未建模/未绑定/未上机 |
| [`42-百工首个受治理能力闭环.md`](42-百工首个受治理能力闭环.md) | 百工 `file.read`：知止结构化授权（`AUTHORIZE_TOOL_CALL=7`）、一次性审批/效果摘要绑定、和鸣派发、令终收口、四组负向、QEMU `result=PASS`；含 CR-011 虚表错位回归与边界 |
| [`43-LA664统一镜像与HDF-ACPI边界.md`](43-LA664统一镜像与HDF-ACPI边界.md) | LA664 统一镜像裁决：`loongarch64_la664_defconfig` 已与旧 boot 配置解析等价并在 QEMU 走到 init；HDF 是 HCS `deviceMatchAttr` 而非 ACPI HID 匹配；没有 3A6000 QEMU；当前是单板 `ls3a5000` 硬编码而非三分板；含 11 条硬编码审计与 G1–G5 门禁 |
| [`44-统一镜像硬编码收敛设计稿.md`](44-统一镜像硬编码收敛设计稿.md) | G3 前设计稿：11 行/13 token 口径校正、运行期 4 条 vs 未被加载的 HDF 模板 4 条 vs 构建期 5 条；`hardware=` 是 init 文件名选择器、`init.ls3a5000.cfg` 仍含 RK3568 行为；固定分区列为镜像 ABI；HDF 用户态框架在但 HCB 缺失、内核态未启用，A 方案只适用于用户态 HCB；含 G0–G5 与禁止事项；§8 追加 LoongHong 3A6000 公开工程对照（来源更正、`by-name` 分区、`hardware=3a6000`、内核 HDF 根 `loongson_tablet`、11 项门禁非普适）；§6.1 审计脚本 `--format json`（schema v1）与 24 项 fixture 测试接入 CI |
| [`45-真机试跑前系统预检报告.md`](45-真机试跑前系统预检报告.md) | 首刷前只读预检：5 条 P0 —— `userdata.img` F2FS 与 ext4 启动链冲突、发布包为 12-03 `ls3a5000_min` 旧镜像且实际 enforcing 与文档不符、干净 `/data` 下 `/data/shuyuan` 审计目录必失败且 `IsReady` 掩盖故障、设备侧无自动验收入口、LA664 新内核未装入可刷包；附证据、修复顺序与自评信度 |
| [`46-真机试跑全流程抓取方案.md`](46-真机试跑全流程抓取方案.md) | 真机试跑主机侧串口全流程抓取：`scripts/installer/hw-trial-capture.py` 从安装器到目标启动的分阶段里程碑、`summary=5/5 ready` 自证判定、6 份证据文件、`--forward-stdin` 人工输入转发、live 默认整份日志自动入库 `hardware-trial-logs/<run-id>/`（`--no-repo-upload` 关闭、`--upload-existing` 补传、规则见 `hardware-trial-logs/README.md`）、离线回放与判定表；边界仅硬件试跑，QEMU 回放不作硬件证据 |

## 4.1 源码骨架

```
src/foundation/shuyuan/
├── README.md          # 五层部件与 SA ID 分配、接口速览、同构复制步骤
├── lingtai/           # 灵台 9901 调度中枢
├── jianguan/          # 监观 9902 感知层
├── heming/            # 和鸣 9903 协作机制
├── lingzhong/         # 令终 9904 任务闭环
├── jingzhi/            # 敬止 9905 治理审批
├── init/              # 子系统级统一启动时序 cfg（载阳）
├── sepolicy/          # SELinux 策略（五域 sadomain、sa_<层> 服务标签、9901–9905 数字映射；已接线到 QEMU LoongArch 产品，permissive 验证通过）
└── tools/
    ├── shuyuan_demo_client/   # 跨 SA 串通验收客户端（失败返回非 0）
    └── shuyuan_status/        # 五层 SA 存在性 + IsReady 查询工具
```

五个部件骨架均已落地（接口 / Stub / Proxy / Service + profile / init 三件套 + GN 登记），结构同构；接口速览见 `src/foundation/shuyuan/README.md`。串通客户端与调用链判据见 [`09-跨SA调用链与测试客户端.md`](09-跨SA调用链与测试客户端.md)。

SELinux 策略骨架与「缺失即静默失败」的三层判据见 `src/foundation/shuyuan/sepolicy/README.md`；其中宏名与属性名标注为待源码树核实，不可当作可直接编入的策略。

阶段零环境脚本位于 `scripts/`（依赖安装、源码同步、编译入口），在 Ubuntu/WSL2 内执行，说明见 `scripts/README.md`。

安装器交互原型位于 [`prototypes/installer/index.html`](prototypes/installer/index.html)：5 屏流程、演示进度、不写盘，仅用于定稿界面与交互；真实写盘仍走 Linux Live USB，见 [`prototypes/installer/README.md`](prototypes/installer/README.md)。

## 5. 当前基线结论（来自前期可行性评估）

- 架构原理成立：自定义 SA 是 OpenHarmony 体系内实现早启动、高权限全局服务的标准路径，无原理性障碍。
- 头号工程风险是 **SELinux 策略**：自定义域与 SA ID 授权缺失会导致 `init` 拉起阶段静默失败。LoongArch64 QEMU 产品已接线（`build_selinux=true` + `selinux_adapter`，策略经 `scripts/loongarch/sync-sepolicy.sh` 落到 `ohos_product/shuyuan/`），permissive 下五层分别进入 `u:r:<层>_service:s0` 并跑通 5/5 与 demo。enforcing 已闭环并由构建路径产出：补 `--file_context` 配置后镜像自带 SELinux 标签，`--gn-args selinux_adapter_enforce=true` 直接得到 enforcing 镜像，五层注册且原生客户端（`u:r:shuyuan_client:s0`）查询与跨 SA 调用均 `exit code : 0`；文本明细的日志文件（专用 `data_file` 标签）尚未做。详见 `17-漏洞与Bug审计.md` 第 6.7–6.10 节。
- 第二风险是 **3A6000 BSP 完整度**：`ohos-main` 基线核实到 `ls3a5000@loongson`（`product_name=ls3a5000`，3A5000/3A6000 7A 主板）PC 镜像与 `qemu-loongarch64-linux-min` 最小虚拟机镜像；该基线没有 `loongpc`、没有 3A6000 独立板级。**2026-12-07 补证**：`public/ohos-pc` 分支确有 `loongpc` 产品与 `7a2000` 板级（Display HDI/Mesa/ArkUI），但不在当前 manifest，且 `fstab.7a2000` 仍是空模板；`7a2000_standard_defconfig` 已生成，但只是 `ls3a5000` 的字节拷贝。**2026-12-07 Stage 1**：已用 6.6.76 编出 `vmlinux.efi`（PE32+，38 MB），但完整 `make` 因模块 BTF 收尾非零退出，详见 `23-7a2000-Stage1内核验证.md`。三条路线与取舍见 `21-3A6000板级BSP路线判断.md`。**2026-12-09 刷机基线**：已确认板载 COM×1；现有 `efi.img` 的 GRUB 菜单写死 `sda2/3/7`，与 Ti600 NVMe 的 `nvme0n1p2/3/7` 不匹配，已生成 `efi-7a2000-nvme.img`；lean 内核的 NVMe 仍是 `=m`，已切 `7a2000_boot_defconfig` 把 NVMe/R8169/HDA 内置，`vmlinux.efi` 28,707,328 B、`make` 退出码 0；真机首启待验证。详见 `25-3A6000硬件配置与刷机基线.md`。
- **安全免疫**：`26` 把“病毒”重定义为越权行为，按身份、启动、屏藩、知止、九皋、审计六层治理。当前 P0 只做“知止 + 屏藩 + 审计”的可验证闭环；安全启动/HVB/TEE 是 P2 目标态，不能写成已具备。P0 安全核心已落地为 `jingzhi_security_core`，主机侧 44/44 用例通过；9905 旧 `PreAuthorize` 的放行路径已接 `PolicyEngine`，`Audit` 已接 SHA-256 审计链。但身份仍是 UID 占位、审批/审计仍在内存、没有 broker/LSM 强制出口，不能据此宣称“不可绕过”。
- **闭环工程**：`27` 把“无闭环，不动作”定义为可验收约束：唯一任务账本、明确状态机、超时终态、资源回执、审计先于确认。任务状态机核心已落 `lingzhong/closure`，主机侧 182/182 用例通过；`lingzhong_service` 已接 core 代码（旧 `AttachTask/FinishTask` 兼容，新 `TransitionTask/GetTaskVersion/SetTaskDeadline` 走 IPC 6/7/8），并已加追加式 WAL、4 MiB 快照压缩（压缩前保留 `.archive.1/.archive.2` 两代，归档不参与启动重放）、TTL 扫描、`UNKNOWN` 超时对账和死信列表。资源侧已加 `ResourceLedger`，IPC 9/10/11 暴露借入、释放、余额查询，任务终态、TTL 过期与 `UNKNOWN` 对账超时都会自动清退；类库已支持可选 WAL 与 4 MiB 快照压缩，服务启动尝试 `/data/shuyuan/resource.wal` 等路径；QEMU 单探针已完成跨重启重放与显式释放；启动对账已用 fixture 验证终态残留/孤儿租约释放；周期对账代码已接，未单独注入验证；真实掉电/内核崩溃未做，资源 `ReleaseAll` 的 X 追加/fsync 失败已做主机注入。QEMU x86_64 `system_Q.img` 用同一 userdata 启动两次，旧全链路 demo、raw IPC 客户端、typed 客户端三条测试两轮均 exit 0；typed 客户端验证 1 秒 TTL 自动 `expired`、`UNKNOWN` 对账自动 `failed`，固定探针任务从 WAL 读回 `version=4 / executing`。资源版本 `system_S.img` 三条测试再次 exit 0，验证终态释放、显式释放回执，以及 TTL 到期时持有资源的强制清退。新方法下沉到 `LingzhongServiceStub` 且类型化入口单独封装，`ILingzhongService` vtable 不变；接口库与客户端必须同批部署。仍未做真实掉电/内核崩溃、可重放死信队列、审计 WAL/WORM 和完整业务编排；资源 `ReleaseAll` 的 X 追加/fsync 失败已做主机注入，该定律是“可测核心 + 跨重启运行证据”，不是已验收的系统事实。
- 时间预估为工程经验估算（非官方数据），整体落地约 11–16 周，详见路线图文档。

## 6. 信心与来源说明

- 本仓库含规划文档与灵台样板源码骨架；骨架中的 GN 目标名、Parcel API、属性接口等已在 `07-阶段一自研手册.md` 第 7 节列为待源码树核实项，**不可未经核对直接提交编译**。
- 本轮已联网核实 SA/IPC C++ 范式与龙架构移植组织信息；原始方案文本中 `loongphone`、`2k3000` 等名称未检索到佐证，已在手册中标注为待核实。
- 整体方案可行性信心评分：**8/10**（架构可行；扣分项为 SELinux、BSP 完整度、部件耦合三类工程不确定性）；样板骨架可编译性信心：**6.5/10**（结构依据官方 sample 编写，依赖目标名与版本相关 API 待真实源码树核对）。

## 7. 开源许可与自研声明

**许可证**：本项目以 **Apache License 2.0** 开源，全文见 [`LICENSE`](LICENSE)；各部件 `bundle.json` 的 `license` 字段均为 `Apache-2.0`。

**版权**：Copyright (c) 2026 枢元智能体操作系统项目（cnbprd）。完整声明见 [`NOTICE`](NOTICE)。

**自研边界**：

- **自研**：七层命名与架构、五层 SA 的接口定义与实现、调度与治理逻辑、`init` 启动编排、测试客户端、全部项目文档与脚本。
- **借鉴（只借鉴结构、接口与公开事实，未整段复制源文件）**：OpenHarmony `safwk`/`samgr` 的 SA 接口与目录组织；`security_selinux` 的属性、数字 SAID 映射与授权范式；`build` 的 `sa_profile` 安装规则与 `build_selinux` 默认值；LoongArch 移植仓库的产品名与配置字段。
- **底座**：OpenHarmony 本体按上游许可证使用，不属于本项目自研范围。
- **工具**：QEMU（GPL-2.0，本地验证）与 Ubuntu Base 22.04（本地开发环境）不随本仓库分发。

逐项出处、许可证状态与未核实项见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。WhaleGirl3DEngine 为专有项目级授权（v3），公开仓只放公共头、编译产物、桥接声明与修改清单，源码级改动只进私有适配仓，边界见 [`ADAPTER.md`](ADAPTER.md)。

**分发义务**：再分发须保留 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md`；修改过的文件需显著标注改动；不得删除上游版权声明。

**担保与贡献**：按 Apache-2.0 第 7、8 条「现状」提供，不附带明示或默示担保；提交贡献即视为同意以同一许可证授权（第 5 条）。

> 许可范围仅覆盖本仓库自有代码与文档；OpenHarmony 上游部件、龙芯移植仓库等第三方内容仍遵循其各自许可证。上游 `vendor_loongson`、`device_board_loongson`、`device_soc_loongson` 仓库未附独立 `LICENSE` 文件，本项目仅引用其产品名与路径，未复制其代码或配置。

## 8. 参与贡献与合规

- 贡献流程、DCO 签署与代码要求见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。
- 社区行为准则见 [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md)；安全问题按 [`SECURITY.md`](SECURITY.md) 私下报告，不要开公开 Issue。
- 提交前本地检查：Windows 运行 `pwsh scripts/check-compliance.ps1`；Linux 运行 `bash scripts/check-compliance.sh`。GitHub Actions 中 `compliance` 在 `src/**`、`scripts/**`、`.github/**` 等路径变更时运行；`host-tests` 在令终闭包/接口头变更时运行 `bash src/foundation/shuyuan/lingzhong/closure/tests/run_host_tests.sh`。
- 外部认证清单见 [`13-认证与合规清单.md`](13-认证与合规清单.md)：OpenHarmony/龙芯兼容性、OpenSSF Badge 等具备条件后再评估。
