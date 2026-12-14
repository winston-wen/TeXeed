# 行内代码和文件链接的选区

KUMA 上的 Windows 0.6.39 使用 876 × 727 面板，提问「核对阅读」，从顶部显示[前八段](paragraphs.json)和「阅读段落 009」至「阅读段落 200」。[WPF 选区路径](kuma.json)按左、上、宽、高记录，单位为 DIP。依次选择八个整段，再选择第二段代码及后文、第三段文件链接及后文、第四段代码，最后从第一段第三字选到第八段第三字（含）。[复制结果](copies.json)不包含代码两侧的排版空格。另将首段去掉粗体标记，KUMA 的八条基线和跨段选区不变。

[原生探针](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py)分别使用 --mode code-selection 和 --mode code-plain。测试副本截取填充前的矢量路径，比对所有矩形和独立粘贴板中的结果。用 --measure 7 和 --baseline-executable 指向 74b40193 同探针，预热一对后交替测量七对。文件名前缀 baseline 和 candidate 分别为 311 与 312 的首对实测。两份 metrics 文件依次记录十四次选择和重绘的同步毫秒、包含复制及每次等待 30 毫秒的总毫秒、净在用堆字节、可见视图和控件数。净堆不能反映累计分配。

[浏览器用例](../../../prototypes/ai-chat-v02/reading-code-selection-browser.test.cjs)在两个夹具中分别正反向选择，比较相对段落的位置、宽高和复制内容。公式所在行的宽度相差约 0.88 CSS 像素，包含 KaTeX 和原生公式盒的差异。[原型性能](browser.json)用首段有粗体的夹具，选择后等待两帧并读取路径及复制结果，预热后交替测七对。依次为总毫秒、主线程毫秒、JS 堆净变化和回收后净变化字节、可见可聚焦元素和 Nodes 计数。
