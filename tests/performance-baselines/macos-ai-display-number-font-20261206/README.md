# 行间公式编号字号

Windows 0.6.20 `2235abb` 的行间公式及公式引用浮窗共用 Times New Roman 13 DIP。在 970 DIP 窗口，用 `E=mc^2\label{energy}\tag{6}` 读到 WPF 编号矩形为 16.09 × 13.81 DIP。 [Windows 原版编号与右键读数](../macos-ai-context-20261205/windows-2235abb-formula.json)

Mac 用同一短式及 `(6)` 编号，分别在宽 970、620、970 点的真实 TextKit 阅读区检查位置。三次均同行，编号右缘距视口右缘 24 点。正文和实际普通引用浮窗的 CoreText 字形墨迹从构建 82 的 19.51 × 16.35 点变为 14.09 × 11.81 点。字形前进宽度为 15.16 点，字体行高度为 14.95 点。WPF 记录的是编号矩形，CoreText 另记录墨迹及字体指标。

用实际编号字形的窗口坐标命中正文，调用原生上下文菜单并确认完整原式、焦点和主草稿。菜单跟踪由原有同坐标路径的专项覆盖。历史用保存的跨轮公式夹具打开原答和最新稿，确认实际浮窗的字号和保留的公式内容，另在删除当前目标后重开。正文行内引用保持 18 点。 [共用短式](../../performance-fixtures/ai-display-formula-layout.json) · [历史夹具](../../performance-fixtures/ai-history-equation/equations.json) · [AppKit 功能读数](appkit-functional.json)

原型正文、普通预览及历史预览使用既有的 13 px 样式。Chromium 159.0.8154.6 验证实际计算样式和行内引用的字号继承。 [普通引用浏览器验证](../../../prototypes/ai-chat-v02/equation-reference-browser.test.cjs) · [历史浏览器验证](../../../prototypes/ai-chat-v02/revision-history-equation-browser.test.cjs)

同一台 Apple M6 用构建 82 的相同签名桥接运行两组原生配对。预热后每组交错七对，分别记录缩放、普通浮窗打开及历史公式图片返回后的布局、进程净在用堆和可见控件。 [逐对样本](appkit-paired.json)

复测 [正文与普通浮窗](../../TeXeed.Mac.Tests/ai_display_formula_native/run.py) 或 [历史](../../TeXeed.Mac.Tests/ai_history_equation_native/run.py)。两者均可加 `--before 2a6647f --compare-number-size --pairs 7` 选择同功能的 18 点基线并配对采样。
