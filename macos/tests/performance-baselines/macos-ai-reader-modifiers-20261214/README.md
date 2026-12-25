# 阅读区方向键扩选

KUMA 上的 Windows 0.6.39（300c159f）使用[相同的 200 段短文](../macos-ai-reader-caret-20261214/)，从纵向偏移 1000 送入实际按键。阅读区焦点在 MarkdownView，每步保持原偏移及焦点。第 28 段索引 5 在空格右侧，Windows 用 x=125 单击确认后作为逆向拖选起点。

[kuma.json](kuma.json) 将实测段号和段内 UTF-16 索引转换到夹具正文位置，段 n 的开头为 40 + 10n。WPF 段间 CRLF 与 Mac 夹具的两个 LF 均占两个位置。原型按段内索引换算，不依赖浏览器复制时生成的换行。

- caret 和 forward 分别单击 27:1 和从 27:1 拖到 28:5。每次重新定位，依次验证 Shift+右、Shift+下、Ctrl+右、Ctrl+下、Ctrl+Shift+右、左、右、Home、End。
- reverse 从 28:5 拖到 27:1。按左、右、上、下的顺序，每个方向独立试 Shift、Ctrl、Ctrl+Shift。
- first 从 27:1 连续七次 Ctrl+Shift+右。last 从 28:5 连续六次 Ctrl+Shift+左。两组只在首键前单击。

[原生探针](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py) 使用 --mode modifiers。逐步核对选区原文、范围、方向、焦点和偏移。[301](301.json) 和 [302](302.json) 为首个计量样本，依次记录操作、选区起点、长度、方向、偏移和原文。方向 0 为逆向，1 为正向。零长度时忽略方向。

[原生计量](metrics.json) 用 --measure 7，基线为 8697b06a。预热一对，交替执行七对。各列为 43 次按键同步总毫秒、含逐键等待的总毫秒、堆净变化字节、可见视图数和控件数。计时不含重建拖选，保留按键后的延迟任务。堆净变化不代表累计分配。

[浏览器回归](../../../prototypes/ai-chat-v02/reading-modifiers-browser.test.cjs)在 876 × 727 的 Chromium 中复测相同按键，每步等待两帧。[计量](browser.json)从载入字体后的首次定位至验证草稿，预热一对后交替七对。数组依次为总毫秒、主线程毫秒、堆净变化字节、回收后净变化字节、可见可聚焦元素数和各步活动端。每组开始和结束时回收。此夹具未覆盖折行、双向文字及跨行内公式的扩选。
