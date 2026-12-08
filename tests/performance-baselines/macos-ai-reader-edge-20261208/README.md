# macOS AI 阅读区滚动条贴边

Windows 0.6.27 从 AI 阅读区外框去掉 14 DIP 右边距，并从历史滚动容器去掉 8 DIP 右边距。左侧视口仍从分栏 x8 开始。KUMA 在 780 和 430 DIP 的主窗口测得轨道分别从 x766 和 x416 开始，宽均为 14 DIP。 [KUMA 主窗口读数及采样](https://github.com/winston-wen/TeXeed/blob/8bccde5d530f5ca201f69fedebf407d0e42d8f1f/tests/performance-baselines/ai-reader-edge-20261208.json)

Mac 保留外框、历史容器和滚动条各自的布局职责，两层容器右边均与分栏对齐。没有溢出时依然预留 14 点；第一次溢出不改变正文宽度。正文、表格、提问及引文以 x56 起排，分隔线和行尾命中边界使用视口右侧的各自内边距。独立编辑历史窗沿用自己的阅读容器。

```sh
python3 tests/TeXeed.Mac.Tests/ai_reading_lanes_native/run.py \
  --baseline e4ba00de --pairs 7 --output artifacts/macos/ai-reader-edge
node --test prototypes/ai-chat-v02/{reading-lanes,reading-rail,reading-columns,turn-fold,reading-reopen}-browser.test.cjs
```

原生功能夹具用 780 和 430 点直接核对轨道、视口、正文、引文、表格和分隔线，并从中间宽度切回。性能沿用 Mac 原有阅读布局夹具和 620／430 点两档宽度，构建 189 和 190 各预热一次，随后交错七对。指标包含原生绘制和延迟布局，固定等待从耗时扣除。KUMA 的绝对坐标以主窗口 AI 分栏为原点，本地探针以 AppKit 分栏为原点，两端正文夹具和纵向尺寸各自独立。

Mac 在 780／430 点下分别测得轨道起点 x766／x416、视口 x8 及宽 758／408 点，均与 KUMA 相同。正文起点为 x56，620 点时正文和表格使用 507 点，问题及引文使用 533 点。原型的轨道、正文坐标和折叠行命中通过回归，滚动条显示、翻页、拖动和独立公式横滚沿用原行为。 [原生矩形与菜单](appkit-geometry.json)

620／430 点的同步派发配对中位差分别为 +0.054／−0.022 ms，含后续布局及绘制为 +1.174／+0.461 ms。净在用堆配对中位差分别为 +3,536／−2,688 B，两档差值范围均跨零；可见控件始终为 24。现有滚动条及两个容器直接使用新的边距约束。 [七对 AppKit 样本](appkit-paired.json)

独占练习框宽度随回答栏增加 22 点，四种宽度的图片位置和宽高比通过复测。长公式在 970 → 620 → 970 点时每次横滚 150 点，编号留在同一行右侧，阅读区纵向位置保持原值。完整公式回源试验在恢复原公式选区的等待处超时，回源焦点另待两端对照。 [长公式原生矩形与横滚](wide-formula.json)

## 冷开后的同栏焦点

Windows 0.6.28 修复从冷开项目的 AI 标签切回源码时首次聚焦失败。Mac 构建 189 和 190 使用保存为左栏 AI 活动、右栏源码活动的 ResearchNote 项目。冷开后在已保存的 AI 草稿中给编辑器焦点，再向原生窗口发送 Ctrl+Tab。七对均在按键派发后立即聚焦左栏源码，等待布局后焦点仍在原处。直接输入并循环返回后，两份草稿均保留，右栏活动标签未变。本次保留现有 AppKit 聚焦路径。 [KUMA 冷开回归](https://github.com/winston-wen/TeXeed/blob/79715ef163317cb412f1e24521a37b02db3ae06b/tests/performance-baselines/tab-focus-cold-open-20261208.json) · [Mac 七对样本](cold-focus.json)

```sh
python3 tests/TeXeed.Mac.Tests/workspace_source_chrome_native/run.py \
  --baseline e4ba00de --cold-ai --pairs 7 \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
```
