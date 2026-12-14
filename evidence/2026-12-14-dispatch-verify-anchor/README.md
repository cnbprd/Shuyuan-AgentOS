# 证据：派发锚定（执行前校验派发归属）2026-12-14

## 这轮解决了什么

上一轮（`evidence/2026-12-14-lingtai-dispatch-reservation/`）关掉的是“派发资格怎么判”，
没管“派发是否必须存在”。核对 `shuyuan_baigong` 源码发现：

- `PrepareTask` 调用 `DispatchPlan` 拿到 `collabId` 之后**把返回值丢掉了**；
- `RunProbe` 里所有真实读取只调 `AuthorizeToolCall`，从不校验 `collabId`。

也就是说，五段闭环里的第三段（和鸣派发）对执行没有任何约束力：拿到有效凭证的调用方
可以“立案 → 授权 → 执行”，把派发整段跳过；PENDING 锁与派发预占都拦不住这种走法，
因为它们管的是“派发要不要审批”，不是“派发是不是发生过”。

本轮把派发关系变成执行前置条件：

- `ILingtaiService` **尾部**追加 `VerifyDispatch`（消息码 11），不插入既有槽位。
- 判定（fail-closed）：任务不存在 `-2`；`collabId` 为空 `-3`；非特权调用方 `-4`；
  `dispatchCollab` 与入参不一致、或任务已进终态 `-7`；一致且未收口 `0`。
- **不按 `status == "dispatched"` 判**：知止消费审批后会把状态改写成 `approved`
  （PENDING 锁），此时派发关系并没有消失。状态串表达生命周期/审批锁，派发关系由
  独立的 `dispatchCollab` 字段表达。第一版按状态判，会在“先派发、后消费审批”的
  百工路径上把合法执行拒掉；本轮在构建前就改掉了，没有靠设备撞出来。
- 百工执行收敛到一个出口 `ExecuteRead`：**先 `VerifyDispatch`，再知止授权，最后读文件**。
  顺序反了就等于“凭证有效即可跳过派发”。这个顺序还保证错 `collabId` 的尝试不会
  消耗掉刚批准的凭证。
- 探针同步改成 消费 → 预占事务 → 正式派发 → 校验派发 → 读文件 → 重放，与执行器顺序一致，
  避免“探针比产品宽松”。

## 本轮新增的设备侧断言（全部 ok）

| 断言 | 结果 | 含义 |
| --- | --- | --- |
| `baigong_undispatched_execute_denied` | `ok`（`-7`，stage=1） | 只立案 + 挂接、不派发，读公开文件也在第一道闸被拒 |
| `baigong_wrong_collab_denied` | `ok`（`-7`，stage=1） | 拿错 collabId 执行被拒，且停在派发校验（未进知止） |
| `baigong_execute_allow` | `ok`（34 B / `26a0da88...`） | 紧接错 collab 之后仍执行成功，证明凭证未被误耗 |
| `dispatch_verify_ok` | `ok`（`0`） | 正式派发的 collab 被灵台确认 |
| `dispatch_verify_wrong_denied` | `ok`（`-7`） | 换一个 collabId 校验被拒 |

三条放在一起才构成完整证明：**没派发不能执行 → 派错了不能执行 → 派对了才能执行**。

## 运行环境

- system 镜像：`system_dispatch_verify15.img`，104,857,600 B，SHA-256
  `1bf4d3907ff4be23dbc6888a29c07d2fecc25199c3dfa680a6ec7fe020340a82`
  - 从 `system_dispatch_atomic14.img` 复制后，用 `scripts/qemu-inject-shuyuan.sh` 注入 7 个产物；
    每个产物写完后 `dump` 回读并逐字节比对。
- userdata：`userdata_dispatch_verify21.img`，104,857,600 B
  - 运行前 SHA-256 `77d487dd20473090342d08d2986c8455335b8f4b97368b107c08830b9a4847a9`
  - 运行后 SHA-256 `4557b611856f1ee2a75e9b5f8dd5ff25ac11cff9549c66f4ad398ace457f721f`
  - 由 `scripts/qemu-clean-userdata.sh` 从 `userdata_CR15_clean0.img` 生成
- QEMU：`q35`、4 vCPU、2048 MiB、`timeout 285s`、`-no-reboot`；无 `Kernel panic`。

## 注入产物

| 产物 | 大小 | SHA-256 |
| --- | --- | --- |
| `liblingtai_service.z.so` | 59,152 B | `f92c9b959ff08ce1b60d3c24b6a6e81a19f6c0590e8c135599b0afa4e270e51a` |
| `liblingtai_interfaces.z.so` | 28,296 B | `c24dcc365327f65c96e7fde1680841b8664f791bd4b7bad48443884ba37ba0de` |
| `libheming_service.z.so` | 58,520 B | `5294329c1f002e461be9f073b8d92050c0d569ab499161b7b539eb9508d7ff77` |
| `libheming_interfaces.z.so` | 21,544 B | `2be023600c7e8dc74569a7539ce73ea85d74fae211475ae31cbc8ff1212a1fc5` |
| `shuyuan_status` | 97,656 B | `8181869d0084913e4e5397570763cad52359bfe5b520dacc24fc8c5f133d3e25` |
| `shuyuan_baigong` | 56,224 B | `bb63ad3f8ed4ca7a5ca68028f44964486c6c3038d913e39f9109c43e8d6cc877` |
| `shuyuan_closure_typed_client` | 30,224 B | `249853def83f26af472da0006fa8c514725fa2cfa0ab93e71379d0f9ae9fa8cd` |

镜像完整性：用 `scripts/qemu-verify-image.sh <system.img>` 把镜像内 7 个产物 `dump` 到临时目录，
与构建目录逐字节比对，**7/7 `match`**。注入脚本自己的回读校验是写时校验，这一步是
“最终镜像里到底是什么”，两者不互相替代。

## 关键日志

```text
[shuyuan-baigong] baigong_undispatched_execute_denied=ok task=T-1797241646102687-183-8 ret=-7 stage=1
[shuyuan-baigong] baigong_wrong_collab_denied=ok ret=-7 stage=1
[shuyuan-baigong] baigong_execute_allow=ok bytes=34 sha256:26a0da88f2bb75e50279f194d7b8609170c7988bf90be9d8afb2b2f927d741c7
[shuyuan-baigong] task=T-1797241645657298-183-6 collab=C-3002 uid=0 failed=0
[shuyuan-baigong] result=PASS

[shuyuan-dispatch] verify dispatch task=T-1797241642249107-183-1 collab=C-3004 ret=0
[shuyuan-dispatch] verify wrong collab task=T-1797241642249107-183-1 ret=-7
[shuyuan-structured] result=PASS
```

## 同轮回归

- 百工 17 项断言全 `ok`，`failed=0`，`result=PASS`。
- `structured-consume`（含 5.2 / 5.3 / 5.4 的原断言）、`cross-owner-probe`、`v2-probe` 全 `ok`。
- `shuyuan_baigong`、`owner-root`、`owner-system`、`approver`、`typed`、`guard`、`demo`、`closure_test` 均 `exit 0`。
- 无 `Kernel panic`。

## 本轮没有覆盖什么

- **TTL 过期没有重跑**：测试序列末尾的 `ttl-expiry-probe` 要 `sleep 320s`，本轮 `timeout 285s`
  在它睡着时就截断了。TTL 的设备证据仍是 `c05d9ca` 那次 clean10 的结果（`-4`），不是本轮。
- **审批消费与派发预占仍是两次跨 SA 调用**，没有两阶段提交；预占失败只作废凭证、不派发。
- **`VerifyDispatch` 只覆盖百工这一个执行入口**；将来加写/删/网络/进程执行器必须同样接入，
  否则又是新旁路。
- **`collabId` 不是秘密**（`C-30xx` 顺序可猜），动作门槛仍靠知止按 action + resource + digest 的绑定。
- **派发关系在内存**，重启清空；没有持久化状态机。
- **`subject` 仍是调用方自报**（CR-014，未关闭），审计主体只能当声明值，不能当身份。
- 仍是 QEMU x86_64，不是 3A6000 真机。

## 复现

```bash
# 1) 编译（gn 不在 PATH）
cd /root/oh
./prebuilts/build-tools/linux-x86/bin/gn gen out/qemu-x86_64-linux
./prebuilts/build-tools/linux-x86/bin/ninja -w dupbuild=warn -C out/qemu-x86_64-linux \
  foundation/shuyuan/lingtai:lingtai_service \
  foundation/shuyuan/heming:heming_service \
  foundation/shuyuan/tools/shuyuan_status:shuyuan_status \
  foundation/shuyuan/tools/shuyuan_demo_client:shuyuan_closure_typed_client

# 2) 注入 + 干净 userdata
bash scripts/qemu-inject-shuyuan.sh <base-system.img> <out-system.img>
bash scripts/qemu-clean-userdata.sh userdata_CR15_clean0.img <out-userdata.img>

# 3) 启动（详见本目录上级 wsl/validation/run-dispatch-verify.sh）
```