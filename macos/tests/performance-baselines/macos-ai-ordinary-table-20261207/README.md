# AI 阅读区普通表格

以同一份 [Markdown](../../TeXeed.Mac.Tests/ai_ordinary_table_native/fixture.md) 检查两张表的自然宽、拉伸、左对齐、折行、分隔线和内侧横滚。Windows 参照为 KUMA 已发布的 WPF 0.6.20 `2235abb6`，192 DPI，结果正规化为 DIP，记录在 [kuma.json](kuma.json)。两端均从隔离的合成会话进入，不发送模型请求，不读取个人历史。表 A 的最后一列包含宽度临界的 38 个汉字，表 B 用右端单元格检查实际可见性。

## 可重复运行

- AppKit: `python3 tests/TeXeed.Mac.Tests/ai_ordinary_table_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ordinary-tables --baseline 6858627f`。两种主题，876→450→876 点。测内层实际单元格、字形、基线、滚动剪裁和 Tab 目标，同时核对未发送草稿、Markdown 及未知字段。向探针发送水平滚轮事件并检查末格真实字形进入视口，不仅检查偏移数值。跨会话正文/表格与同会话跳转单独回归通过。
- 原型：构建 `python3 prototypes/ai-chat-v02/build.py`，运行 `node --test prototypes/ai-chat-v02/ordinary-answer-table-browser.test.cjs`。已有 Playwright 工具链时可设 `TEXEED_PLAYWRIGHT_PATH`、`PLAYWRIGHT_BROWSERS_PATH`。配对时设 `TEXEED_ORDINARY_TABLE_BASELINE` 为 6858627f 原型副本的 HTML、`TEXEED_ORDINARY_TABLE_REPORT` 为输出 JSON 路径；追加 `TEXEED_TABLE_RETAINED_HEAP=1` 则单独复测 GC 后的在用 JS 堆，不用该批次判断速度。

## 同机前后对照

构建 151（`6858627f`）到构建 152；同一测试进程模式、交错顺序，首对预热弃用，各七对。AppKit 在每对每侧均冷开项目；改宽含每档 145 ms 调度窗口，报告全批实际耗时。堆为默认分配区净在用量（包括探针和实体行框），不等于累计分配或桥接进程占用。Chromium 同一浏览器使用分离页面，普通样本不强制回收，稳定后检查在用量；诊断样本另通过 CDP 回收。

| 指标 | 成对中位差（152 减 151） | 范围或说明 |
| --- | ---: | --- |
| AppKit 冷开到阅读可用 | +0.977 ms | −4.556 至 +7.780 |
| AppKit 三次改宽含延迟布局 | +0.951 ms | −4.355 至 +8.624 |
| AppKit 内表 Tab 派发 | −1.029 ms | −3.136 至 −0.358；现在离开内表到本轮答复时间 |
| AppKit 表 B 横滚和末格测量 | +0.004 ms | +0.00004 至 +0.008；范围含字体布局查询 |
| AppKit 净在用堆 | −821,696 B | −836,528 至 −332,992；不可归为单个控件 |
| AppKit 可见控件 | 0 | 两版均 22 |
| Chromium 初次布局同步／稳定 | +0.300／−0.100 ms | 宽度需预量每个实际单元格；保留已复用的测量上下文 |
| Chromium 改宽同步／稳定 | +0.100／−0.100 ms | 不重新测全部单元格 |
| Chromium 净在用／GC 后净在用 | +16,028／−4,216 B | 各自范围跨零；未发现稳定留存增加 |
| Chromium 阅读区可见控件 | 0 | 两版均 3 |

逐对原始计量和实际几何：[AppKit](appkit.json)、[Chromium](chromium.json)。几何结论限于普通 AI 回答表格；含练习、行内公式和图片的表格以及普通 Markdown 文档编辑器走各自的布局路径。
