# AI 回答的 Markdown 引用段

[KUMA 实测](kuma.json)来自已发布的 WPF 0.6.20 `2235abb6`，192 DPI。两端与原型使用同一份 [Markdown](../../TeXeed.Mac.Tests/ai_reading_quote_native/fixture.md)，覆盖单段、多段、内外两层和恢复正文，深浅主题各测 876／450 DIP。使用合成会话，不读个人记录、不发模型请求。坐标原点是回答内文档视图，正文布局左缘为 x=5。

- 每层 `Section` 自己拥有 3 DIP 左色线、14 DIP 左内边距、2 DIP 上下内边距。最后一个普通段仍保留其 10 DIP 段后距，因此末行框底到本层色线底边为 12 DIP。进入和退出引用框的实际相邻间隔分别为 10／14 DIP。
- 在 AppKit 中量文本首字墨迹、基线和各层色线的实际像素，色彩转换允许每通道 1 级量化误差；使用真实位置组装右键命令，核对无选区、段落复制和选区保留。原型在实际 DOM 位置触发右键并检查剪贴板源文本。跨层选区的三行没有额外 Markdown 分隔空行，字面 `>` 保留；原始 Markdown 和未发送草稿均未修改。
- 引用内的字体、位置和基线对照原版；退出引用后核对正文左缘、外间距和折行。既有普通正文在恢复行上的基线与 WPF 仍有不足 1 点的原生差异和约 2.2 点的原型差异，未为单独一行改写全局正文字体。

## 复测

- `python3 tests/TeXeed.Mac.Tests/ai_reading_quote_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-reading-quotes --capture`。配对时加 `--baseline 4e2af2b4 --baseline-bridge <155 版桥接程序>`，使两个版本各自使用对应源码构建的桥接。
- 生成原型后 `node --test prototypes/ai-chat-v02/reading-blockquote-browser.test.cjs`。配对时设置 `TEXEED_QUOTE_BASELINE`、`TEXEED_QUOTE_REPORT`，分别为旧 `index.html` 和样本 JSON 路径。
- 每侧在相同机器以独立夹具运行，首对预热弃用；七对交错，排版耗时包含等待期间的布局任务。原生堆为进程净在用量，不含桥接进程；原型为 renderer 的净在用 JS 堆样本。

### 构建 155 → 156 配对样本

| 指标 | 七对差中位（156 减 155） | 配对差范围 |
| --- | ---: | ---: |
| AppKit 首次进入读区 | +3.068 ms | −12.865 至 +12.226 |
| AppKit 三次改宽含延迟 | −1.769 ms | −14.750 至 +1.963 |
| AppKit 净在用堆 | +98,432 B | −138,672 至 +120,432 |
| AppKit 可见控件 | 0 | 0 |
| Chromium 首次同步／稳定 | +0.200／+0.100 ms | 两项均跨零 |
| Chromium 改宽同步／稳定 | +0.100／−0.100 ms | 同步 0.000 至 +0.200 |
| Chromium 净在用堆 | +1,832 B | −1,359,828 至 +1,389,199 |
| Chromium 可见控件 | 0 | 0 |

原生只为包含引用的段保留语法投影和矢量色线数据；原型只为引用段内的文字保留一个行内偏移容器。两端未增加可交互控件，堆差范围跨零。[AppKit 逐对样本及实际字面](appkit.json) · [Chromium 逐对样本及实际字面](chromium.json)。
