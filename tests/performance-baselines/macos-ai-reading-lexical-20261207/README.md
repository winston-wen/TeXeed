# AI 阅读区的 Markdown 行内词法

[KUMA](kuma.json) 的正式 WPF 0.6.20 与 AppKit 使用同一[原文](../../TeXeed.Mac.Tests/ai_reading_lexical_native/fixture.json)、876／450 DIP 和两种主题。KUMA 在真实主窗口采集实际字形、超链接与公式容器，并用复制事件截取 UnicodeText；未打开链接或请求模型。

- 普通 LF、两个尾空格及反斜线换行都留下一个可见换行。转义符按解析节点省略，仍保留字形的来源范围。实体节点不显示；不认识的实体保留字面。未解析引用留下字面尾部，合法定义只供解析引用。相对或非 HTTP(S)／邮件目标保留标签但不是链接；本地公式引用沿用原有交互。显示公式把同行文字分到前后两个正文段。
- 两端正文的画面分行、各段落间隔、URL 起点、正文相对面板的左缘和复制全文一致；装入同版字体后，AppKit 的正文／链接基线最大差 0.022 DIP。行间公式绘制的是 SVG 路径，三项 TeX 盒读数和 SVG viewBox 与 KUMA 相同。Chromium 检查相同字面、分行位置、可用链接及复制；公式继续用浏览器预览引擎，不用于核对 TeX 矢量轮廓尺寸。
- Cascadia Mono 的 KUMA 与本地应用包 SHA-256 相同。KUMA 更纱黑体为 1.0.40，本机原有字体为 1.0.43，两种字重都测得拉丁轮廓差异。TeXeed 私有字体目录接收 KUMA 的原文件；实际读取两种更纱黑体及思源宋体 TTC 第 10 项。未注册系统字体；Times New Roman 使用 macOS 已有字体，不复制受限的 Windows 文件。

原生使用 [run.py](../../TeXeed.Mac.Tests/ai_reading_lexical_native/run.py) 的 `--bridge`、`--output` 和 `--imported-fonts`，也可用 `--raw` 保留未导入字体的读数。用相同探针编译历史源码、传 `--baseline-probe` 和 `--baseline-bridge` 得到交错配对。原型先运行构建脚本，再执行 [浏览器复测](../../../prototypes/ai-chat-v02/reading-lexical-browser.test.cjs)；配对传 `TEXEED_LEXICAL_BASELINE` 与 `TEXEED_LEXICAL_REPORT`。

构建 160／161：Apple Silicon 同机预热一对、交错七对。首次加载包括冷配置和 CJK 公式就绪，改宽计入 145 ms 后续布局等待。候选直接打开已导入的字体，未改变等待方式。原生配对中位首载 −1219.55 ms、改宽 −3.46 ms、净在用堆 −328,624 B，可见控件均为 22。Chromium 首次同步／两帧稳定 +0.1／+1.7 ms，改宽稳定 −0.1 ms，堆中位差 +43,064 B（−1,385,628 至 +1,581,520 B），可见链接均为 3。两端没有新控件或常驻定时器；额外工作限首次 Markdown 解析和少量链接折行提示。

不提供参考字体的三对诊断中，首载中位差为 +21.01 ms，和实际导入后的改善不是同一结论；改宽含等待为 −0.36 至 +15.79 ms，控件数不变。未导入时 TeX 使用本机候选字面，公式画面不拿来断言轮廓等同。

[AppKit 配对样本](appkit.json) · [未导入字体的诊断](appkit-without-font-import.json) · [Chromium 配对样本](chromium.json) · [字体版本与轮廓差异](fonts.json)
