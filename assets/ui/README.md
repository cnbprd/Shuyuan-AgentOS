# 枢元 OS 屏幕导航地图

- `shuyuan-navigation-map.svg`：源文件，1920×1080，GitHub 与浏览器可直接打开。
- `shuyuan-navigation-map.png`：同尺寸 PNG 预览，用于聊天、文档嵌入和快速评审。

## 图上冻结的内容

1. 四个边缘只做四个全局动作：上=少府，左=通政司，右=灵枢，下=九皋阁。
2. 桌面中心是磁贴矩阵；大明宫只是品牌别名，不是工程名。
3. 律历台不是常驻角标：入口在少府底部与 `Super+,`。
4. 问天不占边缘：`Super` 或九皋阁顶部搜索框。
5. 简书输入、百工视窗是浮层，不是常驻栏。
6. 知止只在风险动作时居中打断，不放进角落 Toast。

## 视觉约束

- 图只表达方位与层级，不表达最终皮肤。
- 少府里的 Wi-Fi、蓝牙、亮度、音量必须用现代通用图标；禁止香炉、拨浪鼓、铜钱、圣旨等具象古物替代功能图标。
- 中文字体优先 `SimSun / Noto Serif CJK SC` 作标题，`Microsoft YaHei / Noto Sans CJK SC` 作正文；工程实现按 ArkUI 字体栈替换。
- 配色以玄青底、鎏金线、青玉焦点、朱砂风险为主；不要做成满屏金色或红木宫殿。

## 重新生成 PNG

SVG 是唯一源文件。任意 SVG 渲染器均可导出 1920×1080 PNG；Windows 可用无头 Edge：

```powershell
& "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" `
  --headless --disable-gpu --hide-scrollbars `
  --force-device-scale-factor=1 --window-size=1920,1080 `
  --screenshot="F:\ShuyuanAgent OS\assets\ui\shuyuan-navigation-map.png" `
  "file:///F:/ShuyuanAgent%20OS/assets/ui/shuyuan-navigation-map.svg"
```

改图时先改 SVG，再重导 PNG；不要只改 PNG。
