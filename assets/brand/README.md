# 品牌视觉资产：一主、一景、一权

本目录存放 `DESIGN.md` 所述三层视觉体系的选型稿：

- **主 Logo**：太极芯片，负责小尺寸识别；
- **背景主视觉**：全息光丝球，负责全屏气氛；
- **权力符号**：中式印章，负责关键节点。

## 太极芯片（主 Logo）

- 方向：方案一“微芯片 + 太极阴阳鱼”的几何融合。
- 矢量母版：`logo/shuyuan-logo-taiji-chip.svg`，UI 唯一来源。
- 深底主图：`logo/shuyuan-logo-taiji-chip-1024.png`。
- 透明底：`logo/shuyuan-logo-taiji-chip-mark.svg`。
- 白色线框：`logo/shuyuan-logo-taiji-chip-white.svg`，用于终端/知止最高权限场景。
- 24/32/64/128/512/1024 PNG：预览与导出；24/32 只是尺寸校验，不是最终 UI 资产。
- 尺寸测试：`logo/shuyuan-logo-size-test-final.png`；24px 磁贴预览：`logo/shuyuan-logo-tianxiang-mock.png`。
- 候选稿：`logo/concepts/`。最终选圆形四向引脚版；多引脚版在 24px 下糊成一团，方形芯片版在 24px 下像“禁止”符号，均未采用。
- 生成脚本：`logo/make_logo.py` 按同一组几何坐标生成 PNG；`logo/make_logo_previews.py` 生成尺寸测试与磁贴预览。SVG 是几何母版，不是 AI 栅格描摹。

### 使用约束

- 24px 下必须仍能读出“圆环 + S 曲线 + 四向引脚”；读不出就继续简化，不能靠提高分辨率掩盖问题。
- 24px 是主 Logo 的最小正式尺寸；16px 只做极限测试，Favicon 以 32px 为主，16px 需单独简化（可去掉引脚）。
- 主 Logo 不使用阴影、3D、渐变、发光或多色；只允许玄青底 + 鎏金线，或透明底 + 纯白线。
- 终端/知止使用白色线框版；赤红只用于知止拦截，不把 Logo 本体染红。
- 不把 1024 栅格直接缩到 24px；UI 必须用 SVG 按目标尺寸渲染。
- 24px 应用图标基准线宽 2px，32px 用 2.5–3px，48px 以上用 3px；转折圆角 2px 基准。

## 全息光丝球

### 选型

- 方向：方案三“全息光丝版”。
- 原则：不画生硬的太极图/八卦，用鎏金与玄青光纤编织太极意境。
- **最终选定母版**：`shuyuan-holo-sphere-16x9.png`。选它是因为光丝交织深度更好、内部幽蓝微光更明显，且左侧暗部足够纯净，能托住大任务磁贴和右上角天象磁贴。
- QEMU 桌面预览/缩放候选：`shuyuan-holo-sphere-1920x1080.png`。
- 开机基准帧（静态底图，不是序列）：`bootanimation/shuyuan-holo-sphere-1280x720.png`。
- UI 压暗版：`shuyuan-holo-sphere-16x9-ui.png`（约 35% 黑遮罩预合成）。
- 竖屏海报：`shuyuan-holo-sphere-9x16.png`。
- 方形分享图：`shuyuan-holo-sphere-1x1.png`。

### 使用约束

- 16:9 母版用于桌面/品牌海报；UI 层仍应叠加 32%–38% 黑遮罩，预压暗版只是底图，不替代运行时适配。
- 9:16 用于官方宣发，不要直接当桌面壁纸拉伸。
- 1:1 用于品牌分享图/备选徽记，不替代主 Logo，也不保证缩小到 16px 仍可辨识。
- 所有图片为 AI 生成选型稿；正式对外发布前需人工筛选、版权复核和细节修图。
- 不在图片上添加文字、字母、UI 控件或水印。

## 开机动画（未实现）

- 制作规范：`bootanimation/README.md`。
- 基准帧：`bootanimation/shuyuan-holo-sphere-1280x720.png`，只用于确认构图、色阶和日志区，不是 30–60 帧序列。
- 目标：1280×720、30–60 帧、15–20fps、1.5–3 秒无缝循环；不逐帧塞 1920 大图。
- 时序：光丝球死循环 + 底部 hilog；五层 SA 全部 Publish 后才发 ready 信号，动画淡出并拉起 ArkUI；未就绪就继续转，绝不黑屏。
- 当前没有 `desc.txt`、没有序列帧、没有 `bootanimation.zip`，也没有替换 QEMU 镜像。

## 中式印章

- 方向：方案二“中式印章版”，与主 Logo、光丝球组成“一主一景一权”体系。
- `shuyuan-seal-jade-1x1.png`：青玉简版印章，中央为金色太极，用于默认主徽记/开机定帧。
- `shuyuan-seal-jade-ornate-1x1.png`：青玉精工版，纹样更繁复，仅作大尺寸开机定帧备选。
- `shuyuan-seal-cinnabar-1x1.png`：朱砂印章，中央留白，用于“知止”拦截与红印【准】的底图。
- `shuyuan-seal-iron-1x1.png`：玄铁印章，用于律历台暗纹与灰印【止】的底图。
- 汉字禁止由 AI 生成；正式版用有授权的小篆/九叠篆字体后期排版。
- 印章不是桌面常驻图标，只在开机、拦截、审批、设置水印四个权力时刻出现。

## 生成记录

- 工具：Doubao 图像生成 / Seedream 5.5；主 Logo 的最终 SVG/PNG 为按几何坐标重绘的矢量稿。
- 生成日期：2026-12-10。
- 原始提示词由项目方提供，生成时去除了 Midjourney 专用 `--ar` / `--no` 参数，改为固定画幅与自然语言负面约束。
- 第一版 16:9 曾出现显性太极图与八卦符文，已弃用；当前母版为“抽象拓扑光丝、无显性符号”的第二版。

## 后续

- 16:9 母版已选定；下一步按 `bootanimation/README.md` 生成 30–60 帧序列、`desc.txt` 与 `bootanimation.zip`，再在 QEMU/真机替换；
- QEMU 镜像替换前先核对 `bootanimation` 路径、`desc.txt` 语法与帧规格，不能把“生成壁纸/基准帧”写成“已替换开机动画”；
- 主 Logo 的 24px 磁贴、32px 灵枢玉簪、开机终局动画尚未接入 ArkUI/QEMU。
