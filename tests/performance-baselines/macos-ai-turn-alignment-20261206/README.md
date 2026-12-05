# AI 提问、轮号及页脚

Windows 原版 `2235abb` 的两组数据来自私有 WPF 窗口。页脚记录保留视口、时间行、分隔线与字形的位置，引文使用 [原版同段文本](../../TeXeed.Mac.Tests/ai_footer_context_native/fixture.json)。[轮号记录](windows-ordinal-geometry.json) 采用逐项重建的三种首行、一级标题和折叠行，记录 620→430→620 DIP 的实际布局和双击命中。两个私有窗口捕获途径均返回空白图，轮号字形取 WPF 实际绘制树的 GlyphRun。Mac 在独立的位图片段内捕获轮号，其具体字形延续各平台当前字体。

Apple M6、macOS 27.2.1、Swift 6.4.2，同一份原生夹具与构建 44 `d183096` 交错七对。每组三轮尺寸检查先于测时。性能每进程先测 620 再测 430 点，预热一对不计入样本。净在用堆为两次原生 `malloc` 区统计之差，包含字体和布局缓存。图片回归复用已安装的桥接程序和本机临时项目，图片服务只监听回环地址。

```sh
python3 tests/TeXeed.Mac.Tests/ai_reading_lanes_native/run.py --baseline d183096 --pairs 7 --diagnose-paint --output artifacts/ai-turn-alignment
node prototypes/ai-chat-v02/reading-lanes-browser.test.cjs
node prototypes/ai-chat-v02/reply-footer-browser.test.cjs
```
