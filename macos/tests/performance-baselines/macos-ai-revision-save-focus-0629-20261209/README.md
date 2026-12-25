# 整理焦点和文件保存

KUMA 的 Windows 0.6.29（`0717344`）以独立 PDF 分栏、未落盘的 TeX、一轮正在整理的答复和独立会话草稿复测，向隔离桌面的真实主窗投递 Win32 鼠标及 Ctrl+S。点 PDF 正文时，`PreviewScrollViewer` 取得键盘焦点。点当前 PDF 标签时，标签条内的标题按钮取得焦点。两者保存并编译 TeX，保留整理草稿。点底栏页数文字同样激活 PDF 分栏，键盘焦点落在已恢复排版的 `TurnRevisionEditor`，保存目的地仍是该轮。完成整理后回主窗口，写入原答与用户稿两版。点击另一轮答复和主输入框后各自取得焦点，保存源文档。 [KUMA 结果](kuma.json)

Mac 构建 210 同步区分页数文字、PDF 正文和标题按钮。点页数文字时先将源码段收回读区中的同一排版段，切换 PDF 分栏，并保留整理保存目标。标签标题本身可以保持键盘焦点。整理提交成功后焦点回主窗口。正在保存时重复按键沿用同一任务。原型在成功保存时把整理焦点交回工作区，源于主输入框的 AI 改稿操作保留主输入框焦点。

AppKit 在透明离屏且禁止应用激活的主窗中投递 PDF 的三个原生鼠标动作。完成整理的测试覆盖输入状态、Esc 后排版段、页数文字及两个保存快捷键。普通答复和主输入框另用真实取得键盘焦点的透明夹具窗复测。点击前按 TextKit 字形坐标命中文字，点击后核对实际键盘焦点和文字光标，再按 ⌘S。两项均保存 TeX，键盘焦点留在所点控件，整理草稿和主输入框草稿继续保留。夹具关闭后恢复原前台应用。浏览器也使用真实鼠标和键盘事件。 [AppKit 功能读数](native-functional.json) · [键盘窗口的鼠标读数](native-pointer.json)

本地 Responses 回环分别复测预先提交手工稿、批准和拒绝连带改稿、变更版本、等待用户选择改稿方向、重开及原追问回源。修订写到各自轮次，既有追问快照保留，重开没有再次写入。 [改稿功能记录](ai-functional.json)

使用相同的 1500×1050 点合成项目和同一桥接器，构建 209 和 210 在 Apple M6 上先预热一对，再交错测七对。计时包括原生点击或 Esc 路由、键盘分发和实际保存后的延迟布局。PDF 底栏的两版保存目标不同，因此单独比较保存目标和耗时。可见控件按实际可见矩形统计。 [AppKit 配对](native-paired.json) · [Chromium 初测](browser-paired.json) · [Chromium 复测](browser-repeat.json) · [早期历史夹具](../macos-revision-save-focus-20261206/)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_revision_save_focus_native/run.py --bridge "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_revision_save_focus_native/run.py --bridge "$bridge" --modes reader composer --real-pointer
python3 tests/TeXeed.Mac.Tests/ai_revision_save_focus_native/run.py --bridge "$bridge" --baseline 99ff42d3 --modes pdf-footer pdf-tab escape --pairs 7 --observe
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py "$bridge"
node --test prototypes/ai-chat-v02/{turn-revision,related-revision}-browser.test.cjs
```

浏览器性能脚本接收改前和改后的 `index.html` 路径以及输出路径，使用它们各自目录的外部脚本和字体。 [浏览器测量脚本](../../../prototypes/ai-chat-v02/revision-save-performance.cjs)
