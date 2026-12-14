# 2026-12-14 审计入口身份盖章 + 旧客户端 ABI 回归

本轮做两件事：

1. 给知止的审计入口加**服务端身份盖章**，并加一个 root-only 的链尾读取接口（`GET_AUDIT_TAIL=8`）。
2. 补上上一版明确标注“只按只追加规则推断、没做旧客户端回归”的空缺：用 `atomic14` 镜像里的**旧 `shuyuan_status`** 对新库跑一遍。

同时更正 17 号文档里 CR-014 的错误写法（原写“任何进程都能以别人名义申请”，源码里非特权在入口就被拒）。

## 一、为什么改审计入口

核 CR-014 时读 `JingzhiService::AuthorizeToolCall` 第 389–396 行：`!IsPrivilegedUid(callerUid)` 直接 `VERDICT_DENY`，`reason="untrusted caller uid=..."`；`Approve` 只接受 uid 0；`RequestApproval` / `PreAuthorizeWithApproval` 都先过 `GateLegacyCaller`。**非特权进程根本走不到 `subject` 使用点**，原文的“任意进程冒充”不成立。

真正没有门的是 `Audit(const std::string&)`：只做空串检查，任何 uid 都能往哈希链追加任意文本，且不留“是谁写的”。

改法：

- `Audit` 拒绝调用方自带 `uid:` 前缀（`-4`），再由服务端按 `IPCSkeleton::GetCallingUid/Pid` 盖章成 `uid:<uid> pid:<pid> <原文>`。
- 追加 `GetAuditTail(limit, lines)`（追加在 `IJingzhiService` 末尾，不改既有槽位）：只接受 root，`limit<=0` → `-3`，上限 64 条，返回 `<hash 前 16 位> <decision> <resource>`，最后一行最新。

## 二、镜像与产物

| 项 | 值 |
| :--- | :--- |
| 全量镜像 | `system_audit_stamp17.img`，104,857,600 B，SHA-256 `8ede377075b3f061b97dee239836d80abf43ce6e95557354542c8db685968d2f` |
| 基线 | `system_dispatch_verify15.img`（上一轮） |
| 注入产物 | 9 个（本轮把 `jingzhi` 两个库补进注入脚本，此前 7 个产物里**没有**知止库） |
| 镜像完整性 | `scripts/qemu-verify-image.sh` → `image verification OK (9/9 match)` |
| userdata（全量轮） | `userdata_audit17.img`，运行前 SHA-256 `1e13a0629d39cb75ccc9a13b7757432c195149ae556a67f2ce1d0da1d7d79511` |
| ABI 镜像 | `system_abi_regress16.img`，104,857,600 B，SHA-256 `f3d351b7cdb5e743861ef5ae55f242c8736f8aadc61072098c0a91662152e7bd` |
| ABI 镜像里的旧客户端 | `/system/bin/shuyuan_status` 97,216 B，SHA-256 `e7e847b1a56860bc42440bd8b9f002751e534205e0f5d11caee1ce6c0914268a`（取自 `system_dispatch_atomic14.img`，10 槽虚表） |
| userdata（ABI 轮） | `userdata_abi16.img`，运行前 SHA-256 `86d4532ee6340a9a89435ced0e7971af84b0c81bf043cae4f0fe8386c02d671c` |

本轮构建产物（`out/qemu-x86_64-linux/shuyuan/`）：

| 产物 | 大小 | SHA-256 |
| :--- | ---: | :--- |
| `libjingzhi_service.z.so` | 139,736 | `40d973c28aadf3f4446b1c106832a096a7d98821a8a8fa3ec629047a0b398424` |
| `libjingzhi_interfaces.z.so` | 26,184 | `1b351222e00ca9024aa6b2a817a07f0a14921639c8cc5ccb67c371597167d0b5` |
| `liblingtai_service.z.so` | 59,152 | `f92c9b959ff08ce1b60d3c24b6a6e81a19f6c0590e8c135599b0afa4e270e51a` |
| `liblingtai_interfaces.z.so` | 28,296 | `c24dcc365327f65c96e7fde1680841b8664f791bd4b7bad48443884ba37ba0de` |
| `libheming_service.z.so` | 58,520 | `01d85040c8f408be0e272bd4059973568b4c75c66bc5fe450461ed826bc784ad` |
| `libheming_interfaces.z.so` | 21,544 | `2be023600c7e8dc74569a7539ce73ea85d74fae211475ae31cbc8ff1212a1fc5` |
| `shuyuan_status` | 98,328 | `d0da2f74d69b6d600318a926cf46cfec4e19972b8ff57ca51b198bdb470c57d3` |
| `shuyuan_baigong` | 58,232 | `2678bcebd6dc4b69cd0c9f8fb1192a8a4b9500ebcfcdcae376b5931b0bd48e3a` |
| `shuyuan_closure_typed_client` | 30,224 | `249853def83f26af472da0006fa8c514725fa2cfa0ab93e71379d0f9ae9fa8cd` |

`liblingtai_*` 与上一轮同哈希（本轮未改灵台）；`libheming_service` 变化是因为它包含知止接口头，槽位从 7 扩到 8 后重新编译。

## 三、全量轮断言（`system_audit_stamp17.img` + `userdata_audit17.img`）

百工（root，`/shuyuan/baigong/result.log`，见 `baigong-result.log`）：

```
[shuyuan-baigong] baigong_audit=ok ret=0
[shuyuan-baigong] baigong_audit_stamped=ok ret=0 lines=8
[shuyuan-baigong] audit_tail=137ea262d0b3c59c deny rm -rf /data/shuyuan
a4bcd96bcb2935ae needs_approval /data/shuyuan/baigong/private.txt
...
598b91b5412d2a9b recorded uid:0 pid:135 baigong probe task=T-1797243114383767-181-3 result=PASS
[shuyuan-baigong] result=PASS
```

- 百工 17 项回归全 `ok`、`failed=0`、`result=PASS`；任务 `T-1797243114383767-181-3` / `C-3003`。
- `structured-consume` / `cross-owner-probe` / `v2-probe` 全 `ok`。
- 进程退出码：`baigong`、`owner-root`、`owner-system`、`approver`、`typed`、`guard`、`demo`、`closure_test`、`wg3d-smoke` 均 `exit 0`。
- 无 `segfault`、无 `Kernel panic`。

guard（uid 2000）三项新负向走退出码：57 = `audit_forged_uid_denied`、58 = `audit_write_allowed`、59 = `audit_tail_non_root_denied`；`shuyuan_guard_test exit 0` 即三项全过（guard 的 stdout 不进内核日志，这是它与设备日志约定的既有行为）。

## 四、ABI 回归轮（旧客户端 + 新库）

`system_abi_regress16.img` = `system_audit_stamp17.img` 仅替换 `/system/bin/shuyuan_status` 为 `atomic14` 里的旧二进制（写后 `dump` + `cmp` 校验一致）。

- `abi-shuyuan_structured_consume.log` → `result=PASS`
- `abi-shuyuan_cross_owner_probe.log` → `result=PASS`
- `abi-shuyuan_v2_probe.log` → `result=PASS`
- `shuyuan_baigong` / `shuyuan_closure_typed_test` / `shuyuan_guard_test` 等七个进程 `exit 0`
- 无 `segfault`、无 `Kernel panic`

这一步证明：灵台第 11 号槽（`VERIFY_DISPATCH`）与知止第 8 号槽（`GET_AUDIT_TAIL`）的尾部追加，不会让 10 槽 / 7 槽的旧客户端错位调用。

## 五、本轮没有覆盖什么

- **没有做 WORM**：审计链仍在内存，重启即丢；本地 root 可改。盖章只解决“归属”，不解决“内容真实”——调用方仍可写任意文本，只是盖了自己的章。
- **`subject` 仍未与 UID 绑定**：CR-014 只收窄，没有关闭；要连组件身份注册表与审批 UI 一起做。
- **TTL 过期未在本轮重跑**：QEMU 以 `timeout 250s` 截断，停在 `ttl-expiry-probe` 的 320 秒 `sleep` 上，沿用 `c05d9ca` 的 clean10 证据。
- **没有 SELinux enforcing**：SELinux 关闭状态下，审计入口对任何 uid 可达是“预期可达”，不是漏洞利用链证明。
- **仍是 QEMU x86_64**，不是 3A6000 真机。