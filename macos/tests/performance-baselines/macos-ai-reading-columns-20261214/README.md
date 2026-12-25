# 会话宽度与回答分栏

[Windows 参照](kuma.json)来自 KUMA 0.6.39（300c159f）深色 WPF，窗口内容高 727 DIP，使用 [Markdown 夹具](../../TeXeed.Mac.Tests/ai_reading_columns_native/fixture.md)。记录相对 MarkdownView 的六个首字横坐标和基线，保留三位小数。先选取，再依次改宽。布局切换会清除原选区，测量后重新选取。双列选整个表格时末尾含换行，单列选到第四段正文末尾时无末尾换行。测试比较统一为 LF 的文本，整篇预期按夹具段落拼接。复制测试使用内部数据。

[AppKit 深浅主题](native.json)按相同尺寸运行 ai_reading_columns_native/run.py --edges，使用构建 294 的桥接程序。对每个段落检查横坐标和基线，容差 0.1 点。另用 legacy_anchors.py --strict 核对 [旧会话书签与批注](anchors.json)，五次布局各 58 项，检查原稿、草稿和锚点保存值。旧会话窗口高 720 点。

原型用 reading-columns-browser.test.cjs 改变整个窗口尺寸，检查首字横坐标、相对首段的纵向距离、选区、复制和重开。横坐标原点取面板内 51 点，首段从 56 点开始。浏览器字形矩形的顶边不能证明绝对基线一致。

[原型配对](columns-final.json)比较 36be3f60 与修正后的 Chromium 页面。每次新开 876 × 727 页面，加载字体后按参照顺序改宽九次，每次等待两帧。交替顺序，预热一对，保留七对。elapsed 为 Playwright 全程毫秒，cpu 为浏览器 Performance.TaskDuration 差值（毫秒），heap 为 JSHeapUsedSize 净变化字节，visible 为最后一帧会话中有尺寸的元素数。净变化不代表累计分配。该场景没有同条件的更早浏览器样本。

[初测](columns-results.json)每次改宽重复读取外框，净堆配对差中位数 +248 B。改用已读取的阅读框宽度，复测为 −424 B。九次改宽全程配对中位差 +3.99 ms，主线程 +0.85 ms，最终两版均为 72 个可见元素。旧版在 630 和 629 提前转入单列。[同布局对照](columns-control.json)用 638 和 637 替代这两档，主线程配对差中位数 −0.91 ms，全程 +0.87 ms，范围 −6.49 至 +10.58 ms。不同布局下测得的时间差包含两次额外的双列排版，无法精确拆分帧调度成本。
