# AI 阅读区的围栏代码

[KUMA 实测](kuma.json)来自已发布的 WPF 0.6.20 `2235abb6`，192 DPI。Mac 和原型使用同一份 [Markdown 夹具](../../TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md)，包含一个 TeX 代码行、含两个空行的 Python 围栏和两条 160 字符源码。正文和引用只作为比较位置，围栏视觉和可复制内容是本次调整的对象。所有测试用隔离会话，不打开个人会话、不发送模型请求。

WPF 的代码是正文文档内的 `Paragraph → Run`。两端使用 Cascadia Mono Regular 14 点，行高 23；KUMA 实测 22.997 DIP、行内基线 12.987。外侧 10／14 DIP 只由相邻段边界负责，四侧内边距均为 14 DIP。[0.6.39 KUMA 复测](../macos-ai-reader-code-wrap-20261214/fences.json)在 876／450 DIP 的底色宽为 763／337（0.6.20 为 741／315），末块折成 4／10 个显示行。空行仍占完整行高，没有行号、独立水平滚动或新焦点容器。鼠标选区保留源码而非视觉折行；「复制所在段落」的语义以整块代码为单位。

## 复验方法

- `python3 tests/TeXeed.Mac.Tests/ai_fenced_code_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-fenced-code --baseline 60827fbf`。AppKit 记录原生排版片段、选区、右键构造的真实命令、两轴滚轮和 Tab 目标，像素检查使用带实际色彩描述的画面。字符选区中的真实换行与「复制所在段落」的范围独立核对，不写系统剪贴板。其他栏宽未用于定量对照。
- 生成原型后 `node --test prototypes/ai-chat-v02/fenced-answer-code-browser.test.cjs`。Chromium 验证实际文字矩形、字体基线、纯源码选区、真实右键和滚轮，不在复制时使用账号或项目。配对模式用 `TEXEED_FENCED_CODE_BASELINE` 指向上一构建的 HTML，用 `TEXEED_FENCED_CODE_REPORT` 保存 JSON。
- 旧版与候选版使用相同夹具交错运行，首对预热弃用。AppKit 冷开和改宽时间含异步布局；堆为进程净在用量，未测累计分配或桥接进程。Chrome 同浏览器用相互独立的两个页面。

### 构建 154 → 155 配对样本

| 指标 | 七对差中位（155 减 154） | 配对差范围 |
| --- | ---: | ---: |
| AppKit 首次排版含延迟 | +3.827 ms | −52.984 至 +11.663 |
| AppKit 三次改宽含延迟 | +2.192 ms | −5.202 至 +20.373 |
| AppKit 净在用堆 | −13,120 B | −364,576 至 +63,232 |
| AppKit 可见控件 | 0 | 0 |
| Chromium 初次同步／稳定 | +0.100／+0.800 ms | 两项均跨零 |
| Chromium 改宽同步／稳定 | 0.000／−0.200 ms | 两项均跨零 |
| Chromium 净在用堆 | +3,416 B | −4,324 至 +13,212 |
| Chromium 可见控件 | 0 | 0 |

没有新增滚动控件；Chrome 和 AppKit 的堆差范围均跨零。 [AppKit 配对及实际字面](appkit.json) · [Chromium 配对及实际键鼠](chromium.json)。
