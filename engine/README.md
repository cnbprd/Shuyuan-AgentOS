# Engine SDK drop（x86_64 Linux + OpenHarmony x86_64，headless C ABI）

本目录是 WhaleGirl3DEngine 公共 SDK 在 Shuyuan-AgentOS 公开仓的落点，按
`THIRD_PARTY_WHALEGIRL3DENGINE.md` v3 §3/§4.6 的边界承载：

- `include/wg3d/`：引擎公共头（当前只放 `c_api.h` 与 `version.h`）
- `lib/x86_64/libwg3d.so`：Linux x86_64 的 headless C ABI 产物
- `lib/ohos-x86_64/libwg3d_ohos.so`：OpenHarmony x86_64 的同一 C ABI 产物
- `tests/link_smoke.cpp`：消费侧链接契约冒烟测试
- 本源代码、build recipe、patch 集与 diff **不在本仓**，只在私有适配仓

## 这个 `.so` 是什么

它是引擎 **C ABI v1 的 headless 数据层**：版本身份、`wg3d_scene_desc` 的创建/销毁/增删查、`scene.json` 读写。它**不包含** `App` / `Model` / `RenderDevice` / GL 上下文，也不导出渲染入口。因此：

- 可以证明“公开仓的头 + 编译产物能被消费侧 `#include`、`dlopen`、`dlsym` 并真实调用”；
- 不能证明“首帧渲染已跑通”。首帧属于下一阶段的 C++/GL 路径，不在本产物内。

## 产物身份

| 项 | 值 |
| :--- | :--- |
| 引擎源码提交 | `38bd3e09db4ca8ea7dccd4456d781a16c0d07107`（`main`） |
| API 版本 | `0.68.0`（整数 `6800`） |
| C ABI | `1` |
| 构建日期 | 2026-12-13 |
| 构建环境 | Ubuntu 22.04 / g++ 11.4.0 / x86_64 |
| 源文件 | `src/c_api.cpp`、`src/scene_json.cpp` |
| 链接方式 | `-shared -fPIC -static-libstdc++ -static-libgcc`，SONAME `libwg3d.so` |
| 依赖 | 仅 `libc.so.6`、`ld-linux-x86-64.so.2` |
| GLIBC 符号下限 | `GLIBC_2.34`（在 2.35 环境构建） |
| SHA-256 | `65299b702ced71cd6b5a32c1fec96f06f5ece4b22f5a6c69d0e7652274444e2e` |

构建 recipe 与源码改动记录在私有仓 `cnbprd/shuyuan-engine-adapter`，不在公开仓重复。

## OpenHarmony x86_64 产物

| 项 | 值 |
| :--- | :--- |
| 引擎源码提交 | `38bd3e09db4ca8ea7dccd4456d781a16c0d07107`（`main`） |
| 目标 | `x86_64-linux-ohos`（OHOS clang，musl sysroot） |
| C++ 运行时 | `libc++_shared.so`（OHOS NDK） |
| 构建日期 | 2026-12-13 |
| 产物 | `lib/ohos-x86_64/libwg3d_ohos.so`，213 KB（已 strip） |
| 依赖 | `libc++_shared.so`、`libc++.so`、`libc.so` |
| SHA-256 | `a9dbcd98c9e7a8f75e92e13d1af3dfa8d519bfc9602d21e1e2d143eeeb2118a3` |

QEMU 证据（2026-12-13）：

- 镜像：`system_CR15_wg3d.img` + `userdata_CR15_clean0.img`
- 服务：`shuyuan_wg3d_smoke`，uid 1000，boot 后 25 秒执行
- 运行时日志：`/data/shuyuan_wg3d_smoke.log`
- 结果：`SUCCESS`，`wg3d C API: 0.68.0 (6800), C ABI: 1`，`exit=0`
- 控制台：`/root/oh/qemu_CR15_wg3d.log`
- 原始摘录：[`evidence/2026-12-13-ohos-x86_64-link-smoke.txt`](evidence/2026-12-13-ohos-x86_64-link-smoke.txt)

这证明“OHOS 目标上能 `dlopen` 同一份 C ABI、版本/ABI 一致、`scene_desc` 增删查可用”。它仍**不证明**首帧渲染：本产物没有 GL 上下文和 `App`/`RenderDevice`。

HAP 侧：v0.68.0（`entry-default-unsigned.hap`，17,241,461 B，未签名）已于 2026-12-13 在 DevEco `WhalePhone` 模拟器（HarmonyOS 7.0.1，API 26，x86_64）安装并跑出首帧：

- 设备侧 RenderService 创建 `wg3d_surface`，日志记录 `GL_VERSION=OpenGL ES 3.2`、`GL_RENDERER=Mali-G77`；
- 场景加载 22 个对象 / 22 个节点 / 3 个资产，`whale_girl-v5.wgm` 为 55,126 三角面、65 关节；
- frame 120：`draw_calls=47`、`triangles=224392`、`instances=17`、`gl_error=0`，持续输出 `H6 blink` 与 `H5 model frame swapped`；
- 截图与原始日志：[`evidence/2026-12-13-hap-first-frame.txt`](evidence/2026-12-13-hap-first-frame.txt)、[`evidence/hap-v0.68.0-first-frame-2026-12-13.jpeg`](evidence/hap-v0.68.0-first-frame-2026-12-13.jpeg)。

边界：这是 HarmonyOS 模拟器上的 HAP 首帧，不是 AgentOS `qemu-x86_64-linux` 产品镜像；未验证真机安装、HAP 签名或 AgentOS 镜像内的 RenderService 集成。模拟器初次启动时屏幕锁定，需注入电源键唤醒后 `aa start`，这是测试夹具步骤，不是应用权限。

## 跑链接冒烟

```bash
cd engine
g++ -std=c++17 -O2 -Wall -Wextra -Iinclude tests/link_smoke.cpp -ldl -o /tmp/link_smoke
cd lib/x86_64 && /tmp/link_smoke ./libwg3d.so
```

预期输出：

```text
SUCCESS
  library: ./libwg3d.so
  wg3d C API: 0.68.0 (6800), C ABI: 1
```

测试同时校验：头文件版本常量与库内版本一致、C ABI 一致、`scene_desc` 创建/追加/回读可用。任一项不符返回非零。

## 分发边界

- 本目录的 `.so` 只能作为 Shuyuan-AgentOS 的集成组件分发，不得单独作为通用 3D SDK 分发。
- 再分发须保留根目录的 `THIRD_PARTY_WHALEGIRL3DENGINE-LICENSE.txt`、`THIRD_PARTY_WHALEGIRL3DENGINE.md`、`THIRD_PARTY_WHALEGIRL3DENGINE-THIRD_PARTY_NOTICES.txt`。
- 本项目 Apache-2.0 不覆盖本目录的引擎头与产物。
