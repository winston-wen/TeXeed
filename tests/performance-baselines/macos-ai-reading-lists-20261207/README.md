# AI 回答的基本列表

[KUMA 实测](kuma.json)来自已发布的 WPF 0.6.20（`2235abb6`），192 DPI。原版、AppKit、Chromium 151 共用[合成 Markdown](../../TeXeed.Mac.Tests/ai_reading_list_native/fixture.md)，两档栏宽 876／450 DIP，深浅主题，不发模型请求。原点是回答的文档视图，普通正文首字布局左缘为 x=5。

- 递归容器为 `List → ListItem → Paragraph`。每层基础内缩 27 DIP；有序列表依据末项位数，每多一位，整列再内缩 9 DIP。续行从同一正文列开始。段落到列表、列表到段落、母项进入子列表均为 10 DIP；同级相邻项及子列表回到下一母项为 0 DIP。
- 圆点直径 5.203 DIP；有序标记用与正文同基线的 IBM Plex Sans 18 DIP，句点墨迹右缘距首字布局线 15.414 DIP。AppKit 以矢量路径画圆、用 Core Text 画编号，原型以 CSS 圆和伪元素绘制。标记跟随正文主题色，不生成额外焦点或可选字节。原生图像对照容许 2× 设备像素的量化误差；布局和首行基线差小于 0.06 DIP。
- Windows 从真实拖选和 Ctrl+C 截获 UnicodeText；原生和原型走各自的复制路径。复制有序、无序和嵌套列表，保留各项文字换行及行内代码，不复制列表标记和缩进。原始 Markdown、草稿与未知字段保持。带 Markdown 手工续行、松散多段及引用／列表混合嵌套另设夹具，不由此夹具判定。

## 复测

- `python3 tests/TeXeed.Mac.Tests/ai_reading_list_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-reading-lists --capture`；历史对照加 `--baseline a466a5e2 --baseline-bridge <构建 156 桥接程序>`。桥接投影可单独运行同目录的 `verify_bridge.py <桥接程序>`。
- 生成原型后运行 `node --test prototypes/ai-chat-v02/reading-list-browser.test.cjs`。设置 `TEXEED_LIST_BASELINE` 与 `TEXEED_LIST_REPORT` 可配对采样，前者指向完整的历史原型目录内的 `index.html`（保留该版本的同目录脚本和字体）。
- 样本在 macOS 27.2.1、同机同夹具各测一对预热及七对保留样本，交替运行顺序。AppKit 统计包括冷开布局和三次调整宽度的延迟工作，堆是在用量变化，不含桥接子进程；Chromium 的稳定耗时包含两个动画帧，堆为 renderer 在用 JS 堆。

### 构建 156 → 157

| 指标 | 七对差中位（157 减 156） | 配对差范围 |
| --- | ---: | ---: |
| AppKit 首次进入读区 | −0.202 ms | −11.216 至 +3.868 |
| AppKit 三次改宽含延迟 | −4.798 ms | −20.740 至 +7.204 |
| AppKit 净在用堆 | +122,928 B | −127,104 至 +498,704 |
| AppKit 可见控件 | 0 | 0 |
| Chromium 首次同步／稳定 | +0.2／+0.3 ms | 两项均跨零 |
| Chromium 改宽同步／稳定 | +0.2／−0.1 ms | 两项均跨零 |
| Chromium 净在用堆 | +12,276 B | −45,280 至 +18,460 |
| Chromium 可见控件 | 0 | 0 |

原生新增长度随列表项数变化的源位置和绘制属性，Core Text 编号只在标记进入视口时创建；原型增加行内墨迹定位盒和 CSS 标记。两个堆样本的配对差均跨零，不将进程净在用量的中位差等同于列表对象的实际分配量。[原生与逐对样本](appkit.json) · [原型与逐对样本](chromium.json)。
