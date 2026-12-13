# Engine Adapter（引擎适配层声明）

本项目通过**私有适配仓** `cnbprd/shuyuan-engine-adapter` 接入 WhaleGirl3DEngine。

## 本公开仓承载什么

- 引擎**公共头文件**
- **编译产物**（`.so` / SDK）
- **桥接调用声明**（自研 NAPI / ArkTS 层的接口说明）
- **修改清单**（改了哪些能力，不含代码）

## 本公开仓不承载什么

- 引擎源码
- patch 集
- diff

源码级改动只发生在私有适配仓；该仓仅具名贡献者可访问，且不是分发渠道。

## 依据

`THIRD_PARTY_WHALEGIRL3DENGINE.md`（v3，2026-12-13，取代 v1/v2）。

## 现状

- 适配仓：已建；公共头（0.68.0）、ohos-x86_64 的 v0.68.0 HAP/libmain/libSDL3（2026-12-13 重打，未签名）、x86_64 headless 与 OHOS headless 构建配方已入库；
- 公开仓：`engine/` 已落 x86_64 / OHOS x86_64 两个 headless C ABI 产物与 `link_smoke`，只含公共头、产物和消费侧测试；
- 引擎基线：v0.68.0（API 0.68.0，C ABI 1）；
- 已验证：x86_64 headless 包 `dlopen` + 版本/ABI 校验 + `scene_desc` 增删查通过；OHOS x86_64 交叉编译产物在 QEMU 上同样通过（`system_CR15_wg3d.img` / `userdata_CR15_clean0.img`）；v0.68.0 HAP 在 DevEco/hvigor 下构建、打包成功；
- 未验证：OHOS 首帧渲染。当前无连接设备/模拟器，AgentOS QEMU 镜像也没有 RenderService/EGL/GLES 图形栈；rc.1 的 960 帧证据不能继承给 0.68.0。
