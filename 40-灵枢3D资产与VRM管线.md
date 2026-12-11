# 40 · 灵枢 3D 资产与 VRM 管线

> 日期：2026-12-12
>
> 性质：角色三视图/立绘提示词与 3D/VRM 落地边界。不是已建模、已绑定、已导入引擎的证明；当前 `lingzhu` 仍是概念稿。
>
> 关联：`39-灵枢人格与状态机.md`、`30-开机动画太极演道分镜.md`、`28-灵枢交互与唤醒词基线.md`、`DESIGN.md` 0.9 第 1/8 节。

## 1. 结论先行

三套 Midjourney 提示词的**气氛方向**可用，但不能直接当“3D 建模底稿”或“VRM 终稿”。原因不是画风，而是三件事：

1. **设定冲突**：`Yin-Yang jade hairpin`、`giant red seal character 止`、`双眼红光` 与 `DESIGN` 1.2/8.4、`28`/`34` 的冻结基线冲突。生产版应改为 A3 负空间玉簪、右眼暗红、知止结界；红印/止字印只作 A 轨概念或 UI 覆盖层。
2. **三视图不可靠**：Midjourney 一次出的“front/side/back”经常是三张不同的人、比例漂移、衣纹不一致。它是概念参考，不是正交 turnaround；建模前要人工校正或单视图 + `--cref` 逐张生成。
3. **AI 图生 3D 不是 VRM**：Tripo/CSM 之类能出 `.glb/.obj`，但通常没有干净拓扑、人形骨骼、blendshape、SpringBone、VRM 元数据；只能当 blockout，最终仍要 Blender 重拓扑、绑骨、刷权重、做表情、导出 VRM。

一句话：**提示词负责“像”，管线负责“能动”；不要把概念图直接当资产。**

## 2. 提示词修正表

| 原稿写法 | 问题 | 生产版写法 |
| :--- | :--- | :--- |
| `Chinese female tech-shaman` | “shaman/巫”会把方向带向奇幻萨满，不是“女官/技术官员” | `Chinese female tech-court-official / astronomer-scribe`，气质克制、职业 |
| `Yin-Yang jade hairpin` | `DESIGN` 1.2/1.3：不画显性太极/阴阳鱼；旧太极芯片已冻结 | `jade hairpin with a single continuous S-shaped negative space`（A3 负空间母题）；不出现阴阳鱼 |
| `1girl` + `beautiful` | 容易幼态化/性感化；`30` 要求 25–35、真人比例、克制妆容 | `adult Chinese woman, 25–32 years old, mature, composed, modest, fully clothed`；负面词加 `child, teen, loli, sexualized, cleavage, exposed midriff` |
| `Queling collar` | 拼写/术语不稳定，Midjourney 不一定识别 | `crossed-collar Hanfu (jiaoling)` 或 `layered crossed collar` |
| `holographic ancient scroll (Jianshu)` | `Jianshu` 对模型是生词；“简书”是系统术语，不是道具名 | `holographic bamboo-slip scroll`；中文设定里再叫“简书” |
| `eyes glowing with dangerous red light`（双眼） | `28`/`34`：默认只右眼暗红；双眼全红只留给系统级紧急 | `right eye glowing deep red, left eye warm amber`；双眼红需单独升级基线 |
| `making a hand seal` + `giant glowing red seal character 止` | `DESIGN` 8.4：禁止印章/大篆止字；`33` 用【准】/【止】 | `one hand raised palm-out in a blocking gesture`；`止` 字只做 **UI overlay/SpriteLayer**，不烘进模型、不做巨大红印 |
| `dynamic pose` 用于三视图 | 动态姿势会遮挡结构，绑骨/建模不可用 | `A-pose, arms 45° down, neutral expression, full body, orthographic, no perspective` |
| `8k, Unreal Engine 5 render` | 是风格词，不是实际分辨率/引擎证明 | 保留作风格词可以，但不要写成“已 8K/已 UE5 资产” |

## 3. 修正后的三套提示词

### 3.1 方案一：正交三视图 / 建模底稿

```text
Character turnaround sheet, orthographic front view, side view and back view of the same adult Chinese woman, 25-32 years old, mature and composed, modest fully clothed, A-pose with arms 45 degrees down, neutral expression, full body head to toe, identical proportions and costume details across all views, evenly spaced, no overlap, no perspective distortion, plain white background, flat even lighting, no cast shadows, clean crisp linework, high detail, 3D modeling reference sheet. Dark cyan and antique gold futuristic Hanfu with layered crossed collar, translucent lightweight armor, high ponytail, jade hairpin with one continuous S-shaped negative space, warm amber eyes with subtle emissive data filaments, small holographic bamboo-slip scroll at the waist. Restrained Chinese sci-fi court official, not fantasy shaman. --ar 3:2 --no text, watermark, logo, dark background, dramatic shadows, dynamic pose, child, teen, loli, sexualized, cleavage, exposed midriff, high heels, yin-yang symbol, bagua, red seal, extra limbs, bad anatomy
```

使用注意：

- Midjourney 不保证三视图严格对齐；先出一张正面定稿，再用 `--cref`/参考图分别出侧面、背面，最后在 Blender/Photoshop 里校正比例。
- 三视图要“同一个人、同一套衣纹、同一发簪”；衣纹可以简化，不能每张换设计。
- 背景纯白、平光、无投影，是为了看清结构；宣传图不要用这张。

### 3.2 方案二：官方立绘 / 宣传图

```text
Official character portrait, adult Chinese woman, 25-32 years old, Chinese sci-fi court official and astronomer-scribe, gentle restrained expression, modest layered dark cyan and antique gold Hanfu with crossed collar and translucent lightweight armor, high ponytail, jade hairpin with a continuous S-shaped negative space, warm amber eyes with subtle flowing data filaments, a holographic bamboo-slip scroll floating beside her hand, deep dark background with faint cyan and gold matrix, restrained cinematic lighting, volumetric light, semi-realistic, ultra detailed, elegant and calm, no text. --ar 9:16 --no text, watermark, logo, child, teen, loli, sexualized, cleavage, exposed midriff, high heels, yin-yang symbol, bagua, red seal, casual clothes
```

使用注意：

- 这张只做宣传/桌面高光，不做建模底稿；衣纹、光效可以夸张，但脸、发簪、领口要与三视图一致。
- “semi-realistic”比“photoreal”更适合 VRM：全写实脸部需要更多 blendshape 与更重的贴图，3A6000/7A2000 平台不一定扛得住。

### 3.3 方案三：知止警戒 / UI 拦截素材

```text
Alert state portrait, same adult Chinese woman, cold serious expression, right eye glowing deep red, left eye warm amber, one hand raised palm-out in a blocking gesture, dark cyan and antique gold futuristic Hanfu, high ponytail, thin red rim light at the screen edge, restrained red warning accents, dark background with faint red matrix, cinematic, tense but composed, no text, no glyph, no seal. --ar 3:4 --no text, watermark, smile, cute, child, teen, loli, sexualized, both eyes red, giant seal, red stamp, yin-yang symbol, bagua, extra limbs
```

使用注意：

- **不要让模型生成“止”字**：文字/篆刻会被烘进图，后续本地化、换字体、做动画都不方便。模型只出“冷峻姿态 + 右眼红 + 边缘红光”；`止` 字由 ArkUI/引擎的 `SpriteLayer`/overlay 叠加。
- 知止是结界，不是红印砸下；不要生成巨大红印章、红色方块按钮、红色闪光。
- Midjourney 很难稳定做到“只右眼红”；出图后必须修，不能把双眼红直接当资产。

## 4. 从三视图到 VRM 的管线

### 4.1 先定三件事

1. **VRM 版本**：先确认 WhaleGirl3DEngine/运行时支持 VRM 0.x 还是 1.0；不要建完才发现不兼容。
2. **风格**：半写实（推荐）还是二次元？半写实脸部要更多 blendshape，二次元更容易做表情，但和现有概念图气质要统一。
3. **姿势**：建模用 T-pose 最稳；A-pose 也可，但肩膀/腋下权重更难刷。三视图可以 A-pose，绑定前再转 T-pose 检查。

### 4.2 建模与拆分

建议拆成独立 mesh，方便换装、材质和弹簧骨：

```text
body（身体/头/手）
face（脸/眼/眉/口内）
hair_front / hair_side / hair_ponytail
outfit_inner（内袍）
outfit_outer（外袍/衣袖/裙摆）
armor（轻甲）
hairpin（玉簪）
scroll（全息简书，独立道具）
```

约束：

- 头发用 alpha test，不用大面积 alpha blend；3A6000/7A2000 的透明 overdraw 很贵。
- 衣袖、裙摆、发尾要留出弹簧骨链的段数，不要做成一块不可分割的布。
- 玉簪按 A3 负空间做，不画阴阳鱼；如果要太极纹，必须先改 `DESIGN` 1.2/1.3。
- 简书是道具，不是身体一部分；绑定到手/腰，允许单独显示/隐藏。

### 4.3 人形骨骼与表情

- VRM Humanoid：hips/spine/chest/neck/head、shoulders/upper arms/lower arms/hands、upper legs/lower legs/feet、toes（可选）、eyes、jaw。
- 手指：至少拇指/食指/中指/无名指/小指各 2–3 节；不做精细手势可简化，但握简书的手要能弯。
- Blendshape：至少 blink、look、happy/angry/sad/relaxed/surprised、aa/ih/ou/eh/oh；半写实建议 20–30 个，不追 52 个 ARKit 全套。
- 表情命名与 VRM 映射要在 Blender 里一次定好，不要导出后再猜。

### 4.4 弹簧骨

建议链：

```text
ponytail：2–4 链
side hair：左右各 1–2 链
sleeves：左右各 1–2 链
skirt：前/后/左/右 4–6 链
ribbon：1–2 链
scroll chain：1 链（如果简书挂在腰间）
```

约束：

- 总弹簧骨关节数先控制在 30–50 个以内；3A6000/7A2000 上要实测，不承诺 60fps。
- 每链加碰撞胶囊：头、肩、胸、腰、手；不做全场景碰撞。
- 刚度/阻尼先按“桌面待机轻微摆动”调，不要做剧烈布料模拟；拖拽时只做低幅回弹。
- 没有物理时用烘焙 idle 动画兜底，不能因为弹簧骨没调好就穿模。

### 4.5 材质与贴图

- 材质数先控制在 4–6 个：皮肤、头发、衣袍、轻甲、玉簪、简书；能合图就合图，减少 draw call。
- 贴图：身体/衣袍 2048，头发 1024–2048，脸 2048；先做一张 atlas，不要每个零件一张 4K。
- 头发、简书用 alpha test；衣袍不透明；轻甲可少量半透明，但不要全屏透明叠层。
- 描边/Toon 参数按引擎实际 shader 调；当前没有 3A6000 真机帧率数据，不能写“丝滑 60fps”。

## 5. AI 图生 3D 的边界

Tripo3D、CSM.ai 等可以做 blockout，但不等于 VRM：

- 拓扑通常是三角面/自动 remesh，不适合直接刷权重与做表情；
- 没有 VRM Humanoid 骨骼、没有 blendshape、没有 SpringBone；
- 服装/头发/道具常被合并成一个 mesh，无法换装或单独摆动；
- 生成模型的许可证、训练数据来源、商用条款要单独核对。

建议流程：

```text
Midjourney 三视图（概念）
  → Blender blockout（比例/体块）
  → 手动重拓扑（四边面为主）
  → 人形骨骼 + 权重
  → blendshape / 口型 / 眼动
  → SpringBone + 碰撞
  → 材质/贴图/描边
  → 导出 VRM
  → 用 UniVRM/three-vrm 或引擎自带校验器检查
  → 3A6000/7A2000 实机测帧率与内存
```

AI 3D 只放在“blockout”这一步，能省时间；不要把它当“一键成品”。

## 6. 性能预算（待实测）

| 项 | 建议预算 | 说明 |
| :--- | :--- | :--- |
| 三角面 | 3–5 万 | 桌面级吉祥物可接受；不是 3A6000 实测结论 |
| 材质 | 4–6 个 | 能合图就合图，减少 draw call |
| 贴图 | 身体/衣袍 2048，头发 1024–2048，脸 2048 | 先 atlas；按引擎支持的压缩格式 |
| 弹簧骨关节 | 30–50 个 | 先少后多；每链加碰撞胶囊 |
| 表情 | 20–30 个 blendshape | 半写实；不追 52 个 ARKit |
| 目标帧率 | 先定 30fps 可用，再谈 60fps | 3A6000/7A2000 图形栈未验证 |

注意：3A6000 是 CPU，显示/GPU 在 7A2000 平台侧；不要写“3A6000 核显丝滑”。P0 还没有 DRM/显示，3D 吉祥物不是 P0 门槛。

## 7. 资产与命名

```text
assets/brand/assistant/
  concept/                         # 概念图，不参与绑定
    lingzhu-turnaround-v1.png
    lingzhu-portrait-v1.png
    lingzhu-alert-v1.png
  vrm/
    lingzhu-body-v1.blend
    lingzhu-vrm-v1.vrm
    lingzhu-textures-v1/
    lingzhu-rig-notes.md
```

规则：

- 概念图必须带 `concept`；未验证的模型不得写成“已导入引擎”。
- 三视图、立绘、警戒图分开命名；不要用一张宣传图冒充 turnaround。
- VRM 文件与 `.blend` 分开存；贴图目录带版本号，避免覆盖。

## 8. 验收清单

- [ ] 三视图是同一个人、同一套服装、同一发簪；比例可对齐；
- [ ] 生产版没有阴阳鱼/八卦/红印/巨大“止”字；玉簪按 A3 负空间；
- [ ] 知止只用右眼暗红 + 结界；双眼红/止字印未默认启用；
- [ ] 角色是成年人、着装克制，不幼态化/性感化；
- [ ] VRM 版本与引擎支持一致；Humanoid 骨骼完整；
- [ ] blendshape、眼动、口型可用；表情命名与 VRM 映射一致；
- [ ] 发尾/衣袖/裙摆/简书有弹簧骨链与碰撞胶囊；
- [ ] 材质/贴图在预算内；头发 alpha test，不做大面积透明；
- [ ] 3A6000/7A2000 实机测过帧率、内存、穿模；未测就不写“丝滑”；
- [ ] AI 3D 只作 blockout，未把自动 mesh 当最终 VRM。

## 9. 信心与边界

- **三套提示词作为概念参考**：7/10。气氛对，但三视图一致性、右眼红、服装细节需要人工修。
- **按原稿字面直接生成并当建模底稿**：4/10，低于 7 分，专项标注。阴阳鱼玉簪、巨大止字印、双眼红、动态三视图、AI 3D 一键 VRM 五处会返工。
- **按本文修正后走 Blender/VRM 管线**：8/10。保留国风科技女官气质，边界可验收。
- 本文只做提示词与管线设计；没有生成新图、没有建模、没有绑定、没有导入引擎、没有在 3A6000 上测帧率。
