# 行首公式与选区

KUMA Windows 0.6.39（300c159f），876 × 727 面板，提问「核对阅读」，偏移 0。使用[前八段](paragraphs.json)，随后是「阅读段落 009」至「阅读段落 200」。段间两个换行。[实际高亮框](kuma.json)来自 AdornerLayer 中 CaretElement 的 RectangleGeometry，四列为相对阅读口的左、上、宽、高。

逐段选中整段，不含换行。第 2 至 5 段在整段之后分别只选「后文」、只选公式。共 16 次，核对高亮边界与私有粘贴板文字。AppKit 的[阅读探针](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py)使用 `--mode math-selection`，在测试副本中读取 Core Graphics 填充前的实际矢量路径边界。测试窗口必须有键盘焦点。复制不写入系统粘贴板。

[309](baseline.json) 和 [310](candidate.json) 记录首对计量中的矩形、复制内容和性能读数。第 4 段的下标分式向下伸出 30.9243 点。旧版把附件底边用作基线，导致高亮随之下移。修正后 16 组的四项误差均小于 0.002 点。

[原生计量](metrics.json)以 0b6622a3 为基线，传入 `--baseline-executable <旧探针> --measure 7`。预热后交错七对。各列为选中与重绘的同步总毫秒、包含私有复制与每次等待 30 毫秒的总毫秒、净在用堆字节、可见视图和控件数。

[原型回归](../../../prototypes/ai-chat-v02/reading-math-selection-browser.test.cjs)核对 KaTeX 上下标和相邻文字共用的高亮边界、选区撤销及草稿。单行公式段落使用同一层半透明颜色，跨行沿用浏览器原生选区。KaTeX 与原生 LaTeX 的公式高度不同，测试核对与 Windows 高度差小于 2.5 px，文字、公式和整段的顶部相同。[Chromium 计量](browser.json)使用同一顺序，等待两帧再读取每次选区。各列为总毫秒、主线程毫秒、JS 堆净变化与回收后净变化字节、可见可聚焦元素数、浏览器 Nodes 计数。
