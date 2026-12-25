# 行内代码折行与底色

KUMA Windows 0.6.39（300c159f）在 876 × 727 面板显示「核对阅读」，从偏移 0 测量。沿用[代码选区的 14 组操作](../macos-ai-reader-code-selection-20261214/)，替换[第五和第七段](paragraphs.json)。第五段开头的 U+2002 单独成行，接下来两行各有 93 和 27 个代码字符。第七段只有「后文」折到第二行。

- [背景](papers.json)来自 MarkdownView 的 _inlineCodeBounds 与实际绘制的 RectangleGeometry。左、上、宽、高相对阅读口，单位为 DIP。背景在每行代码文字两侧各延伸 4.365234，装饰空格独占的行没有底色。
- [选区](kuma.json)取自 WPF 的实际路径。单选第五段仍有三个矩形，跨八段共有十一个。核对[复制文本](copies.json)，其中不含装饰空格或视觉换行。
- [AppKit 探针](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py)使用 --mode code-wrap，在测试副本中记录绘制前的背景和选区，重复绘制时逐组比较。312 与 313 的首对记录为 [baseline](baseline.json) 和 [candidate](candidate.json)。93 个字符累计宽度差约 0.0194 点，长代码矩形误差上限取 0.025 点。
- [原型回归](../../../prototypes/ai-chat-v02/reading-code-selection-browser.test.cjs)比较背景、双向选择、代码内部起止的部分选择及复制。用 DOM 文本行与装饰空格的外框测量选区，背景延伸到行外的部分不计入选区。
- [围栏实测](fences.json)记录同版 KUMA 的 ParagraphVisual 底色及第三块的折行起点，使用[围栏夹具](../../TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md)。原生与原型在 876、450 点面板的深浅主题中均核对了折行。Mac 末块实际底色分别为 763 × 120、337 × 258 点。

## 性能

[原生配对记录](metrics.json)使用 df717ece 同一探针，--measure 7 与 --baseline-executable。每组十四次选择，记录同步绘制总毫秒、含复制和每次 30 毫秒等待的总毫秒、净在用堆字节、可见视图数和控件数。计量包含探针保存矩形的成本。测试期间有编译负载，绘制时间波动大，不据此判断提速。

[原型配对记录](browser.json)使用首段有粗体的八段夹具，正反各选一次，等待两帧再读取路径并复制。依次为总毫秒、主线程毫秒、JS 堆净变化及回收后净变化字节、可见可聚焦元素和 Nodes。两端均预热一对后交替测七对，堆净差不代表累计分配量。
