# 未发送追问出处的长公式

在 970 点窗宽，从 44 项行间公式 `(19)` 实际右键新建追问，输入并保存「这条长公式的首轮草稿」。在 970→620→970 点的出处预览分别横移 150 点。点击「追问出处」返回父会话的原式选区，再从本地保存的会话重开该追问。 [共同公式夹具](../../performance-fixtures/ai-display-formula-layout.json)

基线 `a055657` 的分支预览公式宽 2,000 点，无横滚，编号折到下一行左侧第 14 点。候选保留 2,268.72 点的 TeX 画布，实际可横滚宽度为 905、555、905 点，横移后内层 X 为 150、300、450 点。三个窗口的编号始终与公式同行，每次滚动中读到的编号坐标及外层 Y 均保持原值。AppKit 以实际子分支和本地文件复核首稿、父会话整式选区和出处身份。另打开已设置 `LastSentAt` 且轮次为空的旧分支，其原出处没有出现新的横滚。 [基线](appkit-baseline.json) · [终态](appkit-candidate.json)

Chromium 的旧出处在可用宽度 912、562、912 px 内承载所需宽度 2,190 px 的公式，本身无横滚。候选使用 `.equation > .math` 的独立横向视口，保留原编号及返回链接。实际点击首轮发送进入模拟回放以后，出处由已发送状态的原有入口承接。 [旧版原型](chromium-baseline.json) · [本次原型](chromium-candidate.json) · [浏览器复测](../../../prototypes/ai-chat-v02/draft-origin-formula-browser.test.cjs)

Windows `2235abb` 的 `AiPanel.BranchOriginPreview.cs:17–22,42–55` 按所在分支、轮次和最近发送时间确定预览，用包含实际公式的 `MarkdownView` 排版。`ChatFormulaRow.cs:24–39` 和 `ChatFormulaHost.cs:14–33` 负责独立横向视口和行尾编号。这一 Windows 对照使用源码，本轮现场读数来自 Mac AppKit 和 Chromium。

原生复测以 [run.py](../../TeXeed.Mac.Tests/ai_draft_origin_formula_native/run.py) 和 `--bridge <TeXeed.Mac.Bridge>` 启动，历史基线加 `--before a055657`，七对耗时加 `--pairs 7`。 [原始配对](appkit-paired.json) · [性能读数与测点](../../../docs/ui-layout-and-performance.md#macos-追问首稿的公式出处)
