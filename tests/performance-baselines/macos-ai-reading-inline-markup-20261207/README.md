# AI 回答的斜体、删除线和强调

三端使用同一[合成回答](../../TeXeed.Mac.Tests/ai_reading_inline_markup_native/fixture.json)，与 [KUMA 正式 WPF 0.6.20](kuma.json) 对照深浅主题、876／450 DIP。

- `*`、`_` 单标记和 `^` 采用正文基线的合成斜体，不抬升或缩小。`**`、`__`、`++`、`==` 仅以主题色强调，不加粗或增加背景。单、双波浪号均用正文色删除线。
- WPF 的两种正文字体剪切均为 87/256；Core Text 以同一矩阵处理已打包的 IBM Plex Sans 以及冬青黑体回退字形。删除线中心在基线上方 5.563 DIP，厚 1.080 DIP；横线随折行分段，不画被折行吞并的空格。
- 原生比对局部链接、TeX SVG 外框和相邻正文基线，未对占位链接做导航。原型按其字体与动态公式后备引擎验证整体行高、主题颜色和同样的标记语义。两端复制都与正式版的纯文字载荷相同；原文、草稿与未知字段保留。

回归：`python3 tests/TeXeed.Mac.Tests/ai_reading_inline_markup_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-reading-inline-markup --capture`；同目录 `verify_bridge.py` 可单测语法投影。生成原型后跑 `node --test prototypes/ai-chat-v02/reading-inline-markup-browser.test.cjs`。原生配对用 `--baseline b9ad0b68 --baseline-bridge <构建 159 桥接程序>`，浏览器配对用 `TEXEED_INLINE_MARKUP_BASELINE` 和 `TEXEED_INLINE_MARKUP_REPORT`。

构建 159／160 同机一对预热、七对交错。原生首次呈现包含公式解析和布局，改宽包含延迟工作。配对中位首次 −6.184 ms、改宽 −2.193 ms、净在用堆 +32,608 B（范围 −332,640 至 +609,392 B）。Chromium 首次同步／稳定 +0.2／+0.1 ms，改宽均约 0.0 ms，堆差中位 +28,033 B（范围 −1,350,360 至 +1,482,059 B）。可见控件均不变。原生用染色属性和可见字形范围描线，不增设视图；原型沿用行内节点，格式解析在换宽时不重跑。[原生样本](appkit.json) · [原型样本](chromium.json)。
