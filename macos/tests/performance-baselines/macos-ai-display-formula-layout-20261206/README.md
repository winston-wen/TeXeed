# 行间公式编号随阅读区宽度变化

使用一份含短公式 `E=mc^2\label{energy}\tag{6}`、公式引用及 44 项长公式的会话，将真实窗口从 970 缩到 620 点再恢复。记录 TextKit 公式和编号字形位置、视口中文句的像素位置、公式和编号拥有者的身份、选择和焦点，以及从实际编号坐标获得的右键菜单与完整复制源码。 [共用夹具](../../performance-fixtures/ai-display-formula-layout.json)

基线 `77e1ba0` 的短式在 970 点时编号距右 24 点，缩至 620 点时变成 471.01 点，晚了两个 28.125 点的行框。候选只更新已存在的编号段落的右制表位，并用变宽前的可见文字位置补偿本次变化。正文、公式附件和编号对象使用原有实例。候选三次布局的编号距右 24 点，跟随视口的后文墨迹上边均在 80.25 点，焦点和原选区保留。 [基线真实布局](appkit-baseline.json) · [候选真实布局](appkit-candidate.json)

Windows 2235abb 的 `MarkdownView.Math.cs:20–35,191–203` 按当前可用宽度提前调整公式行，`ChatFormulaRow.cs:24–39` 将编号放在行的右边缘，`ChatFormulaHost.cs:14–33` 在公式区域溢出时启用独立横向滚动。其 `ChatEquationNumber.Format` 用 Times New Roman 13 DIP，公式引用浮窗也使用同一格式（`MarkdownView.EquationPreview.cs:165`）。已经归档的同短式原版 970 点测试读到编号矩形 16.09 × 13.81 DIP。本节样本中的 Mac 正文编号和实际公式引用浮窗均为 Times New Roman 18 点，CoreText 字形墨迹为 19.51 × 16.35 点。 [Windows 的同夹具编号事件](../macos-ai-context-20261205/windows-2235abb-formula.json) · [后续字号实测](../macos-ai-display-number-font-20261206/)

Chromium 中短式编号字号 13 px。在 970→620→970 内均与公式共用中线，右缘与行右缘相差 0 px，公式的引用目标保留。此时原型的整行横移 120 px 会将长式编号一同移动，Mac 的 2,000 点长式没有独立横滚。长式的固定编号与公式横滚后来沿用同夹具单独复测。 [Chromium 几何](chromium-geometry.json) · [浏览器短式复测](../../../prototypes/ai-chat-v02/display-formula-resize-browser.test.cjs) · [长式复测](../macos-ai-wide-display-formula-20261206/)

功能使用 [隐藏原生复测](../../TeXeed.Mac.Tests/ai_display_formula_native/run.py) 的 `--bridge <TeXeed.Mac.Bridge>`。构建基线加 `--before 77e1ba0`，同场景配对加 `--pairs 7`。原版遥测目前只有历史 970 点数据和 WPF 代码。本轮新宽度夹具运行于 Mac 和 Chromium。 [七对原生样本](appkit-paired.json) · [读数与测量边界](../../../docs/ui-layout-and-performance.md#macos-短行间公式的编号随宽度调整)
