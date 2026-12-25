# AI 书签栏的焦点、翻页与控件位置

KUMA 使用 Windows 0.6.29 `0717344` 正式版，在隔离的真实主窗口向 WPF 投递键鼠消息。夹具有两轮、八条书签及 30 个尾段，无外部模型请求。780 与 430 DIP 的 AI 栏宽下，窗口内的书签栏位置随浮球变化，控件相对面板的矩形一致。排序下拉包含两个高 26 DIP 的候选，列表每页可完整显示两行。 [摘录的 Windows 数据和原始产物路径](windows-0717344.json)

Windows 的 Ctrl+G 聚焦查询框并清空查询。点击浮球保留原焦点，查询框或主输入框按 Esc 均关闭书签栏并聚焦浮球。打开排序下拉后，移动高亮不提交，Esc 同时关闭下拉和书签栏。列表从第 1 项按三次 PageDown 到第 2、4、6 项，再按 PageUp 到第 5 项。查询 Enter、列表 Enter、点击书签稳定后的焦点均为主窗口，可见引文距阅读区上沿 24 DIP。

Mac 原生夹具使用相同的会话和局部坐标。鼠标左键投给实际结果行，另用原生窗口键盘事件验证查询、列表和下拉。以 `run.py --keyboard-parity --bridge <桥接程序>` 复测。原型在仓库根目录以 `node --test prototypes/ai-chat-v02/bookmarks.test.cjs prototypes/ai-chat-v02/hierarchical-bookmarks.test.cjs` 复测。 [Mac 原生入口](../../TeXeed.Mac.Tests/ai_bookmark_shelf_native/run.py) · [构建 212 的控件位置与交互结果](macos-b212.json)

原型在同一 Mac 的无头 Chromium 中比较构建 211 与候选，一对预热后交错采七对。面板首次打开同步中位由 5.2 ms 到 5.0 ms，约两帧后的样本由 14.0 ms 到 13.3 ms。再次打开时，候选从一个匹配项恢复八项，同步中位由小于采样分辨率到 0.6 ms。首次打开的可见控件中位由 18 个到 8 个，包含完整视口和与其相交的项目。浏览器净在用堆中位由 43,500 B 到 44,444 B，包含恢复列表和布局的成本。 [浏览器复测入口](browser.cjs) · [配对样本](browser.json)
