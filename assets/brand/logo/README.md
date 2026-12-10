# 枢元主标：A3 负空间方环（定稿）

> 状态：**定稿**（2026-12-10，ArkUI 实测通过）。A3 为唯一主标母版；A 粗切版不再作为并列候选，只保留为 16 vp 的光学加粗字重。B/C 淘汰，不进入任何 UI。

## 定稿结论

- **主标**：A3，线宽 128，圆角方环 + 连续 S 负空间。
- **小尺寸字重**：A，线宽 140，同一几何、同一 S 路径，仅加粗缝隙；只用于 16 vp，不另立品牌。
- **使用规则**：24 vp 及以上用 A3；16 vp 用 A；20 vp 按实际渲染在两者间取更稳的一版。
- **磁贴规则**：作为背景印记时默认 `opacity 0.6`；只有需要强提示时才用 `1.0`；`0.4` 只用于极低优先级底纹。
- **禁止**：不再把 A3 叫“候选”，不再把 A/B/C 并列展示为主标方案；B/C 只留作概念档案。

## 正式资产

| 文件 | 用途 |
| :--- | :--- |
| `shuyuan-logo-primary.svg` | 主标矢量母版，1024 viewBox，`#F5F7F2` 填充，mask 切出 S 负空间 |
| `shuyuan-logo-primary-dark.png` | 深底白标 4096×4096 |
| `shuyuan-logo-primary-light.png` | 浅底黑标 4096×4096 |
| `shuyuan-logo-primary-mark.png` | 透明底 4096×4096 |
| `shuyuan-logo-primary-1024.png` | 1024×1024 预览 |
| `shuyuan-logo-primary-32.png` / `-24.png` / `-16.png` | 设计尺寸位图预览，仅作对照，不替代 SVG |
| `shuyuan-logo-primary-optical-16.svg` | A 光学加粗字重，仅 16 vp 使用 |
| `arkui-size-test-20261210.jpeg` | ArkUI 全屏深底 16/24/32 vp 实测截图 |
| `arkui-tile-test-20261210.jpeg` | ArkUI 24 vp 天象磁贴 `opacity 1.0/0.6/0.4` 实测截图 |

## ArkUI 实测记录

- 环境：DevEco Studio 26.0.1；HarmonyOS 7.0.1 x86 模拟器 `Mate 90 Pro`；1280×2832、560 dpi。
- 页面：`prototypes/logo-size-test/`，全屏深底 `#07090C`，A3/A 各按 16/24/32 vp 渲染；截图由 `snapshot_display` 原始输出，未做缩放或锐化。
- 单位说明：ArkUI 布局单位是 vp；本次的 16/24/32 vp 在 560 dpi 下分别光栅化为 56/84/112 物理像素。这是设计尺寸验收，不等同于“16 个物理像素”的极限测试。
- 结果：
  - **A3 16 vp**：方环与 S 缝仍可辨，但 S 的语义接近下限，读感更像“被切开的方块”；作为 16 vp 主标偏弱。
  - **A3 24 vp**：边缘干净，S 缝没有糊死，白色块面不显厚重；通过。
  - **A3 32 vp**：S 曲线与方环都稳定；通过。
  - **A 16 vp**：比 A3 更醒目，适合小尺寸；通过。
  - **24 vp 磁贴**：`opacity 1.0` 时印记仍清楚但不抢 `09:41`；`0.6` 时退为背景；`0.4` 几乎消失。默认取 `0.6`。
- 结论：**A3 在 24 vp 清晰度过关，主标定稿成立；16 vp 采用 A 的光学加粗字重。**

## 概念档案（不再作为主推）

- `concept-a3-refined128.*`：A3 概念稿原始文件，保留用于回溯；正式引用改用 `shuyuan-logo-primary*`。
- `concept-a-negative-space.*`：A 粗切版原始文件；正式小尺寸引用改用 `shuyuan-logo-primary-optical-16.svg`。
- `concept-b-light-knot.*`：B 三叶结，淘汰。300px 优雅，但 16px 像通用三环/凯尔特结，缺少枢元唯一性。
- `concept-c-one-stroke.*`：C 一笔回形，淘汰。16px 像“加载/刷新/返回”，语义撞车。
- `logo-concepts-v2.png`、`logo-size-test-v2.png`、`logo-size-test-v2-light.png`、`concept-a3-tianxiang-mock.png`：概念期对比与预览，保留为历史记录。
- `make_logo_concepts.py`：概念期生成脚本；正式资产的几何以 `shuyuan-logo-primary.svg` 为准。

## 几何与渲染约束

- viewBox `0 0 1024 1024`；外方环 `x=112 y=112 w=800 h=800 rx=200`；S 路径从 `(330,112)` 经中心 `(512,512)` 到 `(694,912)`，线宽 128。
- 只允许单色：深底 `#F5F7F2`，浅底 `#0A0A0A`；不加渐变、阴影、发光、描边或第二色。
- UI 中优先用 SVG 渲染；不要用 4096 PNG 缩到 24 vp。若必须用位图，用对应的 24/32 预渲染文件，并确认路径锚点落在整数像素。
- 磁贴背景印记：`opacity 0.6` 起步；如果仍抢文字，降到 `0.5`；不要靠加阴影解决厚重感。
- 动态线宽（未来可选）：算力空闲时用 A3 的 128；算力吃紧时切到 A 的 140；只作为系统状态表达，不改变主标几何。
