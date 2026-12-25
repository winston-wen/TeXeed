# AI 回答的 Markdown 主题分隔线

[KUMA 读数](kuma.json)采自已发布的 WPF 0.6.20（`2235abb6`），192 DPI。三端使用[精确 Markdown](../../TeXeed.Mac.Tests/ai_reading_thematic_native/fixture.json)，876／450 DIP，深浅主题，合成会话，0 模型请求。坐标以回答文档视图左上角为原点。

- `---`、`***`、`___` 在 Markdown 解析器识别为主题分隔线时是空段落的矢量底边，厚 1 DIP，颜色 `Guide`。行框高 29.125 DIP，上下间距 12／16 DIP；横线起点由当前列表或引用容器决定，右端与该区正文右界相同。
- 同一夹具中，两空格的星号线结束前一列表，线后正文从根层起；四空格的横线保留在母项内，下一正文与母项同列。引用段线起点额外右移 17 DIP。正文行紧跟一行 `---` 时是 Setext 二级标题，保留标题编号及折叠语义，不画分隔线。
- 原生比较了实际显示像素的颜色、宽度、线厚和下方文字基线；原型核对实际画面布局和父容器。KUMA 截获真实 Ctrl+C；原生与原型的五份纯文字载荷与原版一致，不复制语法标记和结构空白。源内容、草稿及未知字段均保留。

## 复测

- `python3 tests/TeXeed.Mac.Tests/ai_reading_thematic_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-reading-thematic --capture`。历史对照加 `--baseline b206afbb --baseline-bridge <构建 158 桥接程序>`；同目录 `verify_bridge.py` 核对 Markdown 解析和源偏移。
- 生成原型后运行 `node --test prototypes/ai-chat-v02/reading-thematic-browser.test.cjs`。配对用 `TEXEED_THEMATIC_BASELINE`（完整历史原型目录中的入口）和 `TEXEED_THEMATIC_REPORT`。
- 与构建 158 在同一 Mac、同一夹具运行一对预热和七对交错样本。AppKit 稳定测量含排队重排，Chromium 稳定测量含两个动画帧。堆数为在用量采样，不含桥接子进程。

| 指标 | 159 减 158 的配对中位 | 差值范围 |
| --- | ---: | ---: |
| AppKit 首次进入读区 | −2.687 ms | −10.315 至 −0.190 |
| AppKit 三次改宽含延迟 | +5.415 ms | −0.209 至 +17.837 |
| AppKit 净在用堆 | +24,864 B | −210,048 至 +273,584 |
| AppKit 可见控件 | 0 | 0 |
| Chromium 首次同步／稳定 | 0.0／−1.1 ms | 两项均跨零 |
| Chromium 改宽同步／稳定 | −0.4／+0.1 ms | 两项均跨零 |
| Chromium 净在用堆 | +82,892 B | −1,440,880 至 +1,484,643 |
| Chromium 可见控件 | 0 | 0 |

改宽还需定位并重绘可见的分隔线行；线沿用同一文本视图与主题色，不新建视图、不缓存位图。原型复用 `hr`，在标记有歧义时解析一遍缩进修正后的结构；宽度改变本身不重新解析。堆差范围跨零，不用于估算结构属性单独占用。[AppKit 样本](appkit.json) · [Chromium 样本](chromium.json)。
