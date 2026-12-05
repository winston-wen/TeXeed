# 行间长公式的独立横向滚动

共用会话包含 44 项的行间公式、编号 `(19)`、短式 `(6)`、原有主草稿和相邻正文。用同一份会话在 970、620、970 点原生窗口和同样宽度的浏览器中验证。 [夹具](../../performance-fixtures/ai-display-formula-layout.json)

`d71117d` 的 AppKit 长式被缩至 2,000 点，编号换行，原生阅读区内没有横向滚动控件。候选显示原 TeX 资源的自然宽 2,268.72 点。三种窗口宽度的公式视口分别为 776、426、776 点。三个单位为 150 点的 Quartz 横向事件将视口 X 依次改至 150、300、450 点，公式编号距阅读区右缘 24 点，外层位置均为 2,350.5 点。滚到最右端的 X 为 1,492.72 点，原生位图辨认到最后一项 `a_{44}`。短式保留普通 TextKit 附件，长式移出可见区时卸下内层视图，返回时恢复同一式的横向位置。 [基线](appkit-baseline.json) · [终态](appkit-candidate.json)

AppKit 窗口命中公式墨迹和编号时，将鼠标交给阅读区选择。滚到右端仍可右键整选或跨式拖选，复制中只有一份完整 TeX。原生批注保全整式，在编号上新开的会话有保护的来源，并回到原会话同一公式选区，保留原答和主草稿。实际滚条由横转纵时，外层 Y 从 2,350.5 变至 2,318.5 点。零增量的横轮首尾没有触发外层滚动。模拟的纯纵向动量归外层处理，但同一事件直接送给原生外层也停在 2,318.5 点。隐藏窗口中确认了动量路由，未读取到追加位移。

Chromium 使用原公式节点承载横滚，编号独立。浏览器实际横轮保留外层位置和待定位，普通纵轮移动外层。滚过的公式和编号分别验证全文批注、追问和回源。 [几何](chromium.json) · [浏览器复测](../../../prototypes/ai-chat-v02/display-formula-resize-browser.test.cjs)

Windows `2235abb` 的 `MarkdownView.Math.cs:191–210` 将行间公式放入 `ChatFormulaRow`，右键选中整式。`ChatFormulaRow.cs:24–39` 从行宽扣除编号宽度、12 DIP 间隔及公式缩进，编号绘制在行右侧。`ChatFormulaHost.cs:14–33` 仅溢出时创建横向 `ScrollViewer`。本轮新增读数来自 Mac 和 Chromium，原版对照来自这些 WPF 源码。新分支中未发送的来源预览另由 `AiPanel.BranchOriginPreview.cs:49–55` 的 `MarkdownView` 排版，待同夹具复测它的独立横滚。

使用 [原生复测入口](../../TeXeed.Mac.Tests/ai_display_formula_native/run.py)，传 `--wide --bridge <TeXeed.Mac.Bridge>`。基线加 `--before d71117d`，配对加 `--pairs 7`。 [七对原生样本](appkit-paired.json) · [测点与分配读数](../../../docs/ui-layout-and-performance.md#macos-行间长公式的独立横向滚动)
