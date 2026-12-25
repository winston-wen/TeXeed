# AI 主编辑框中的混合文件附件

以 UTF-8 的 keep.txt（内容为 KEEP 和一个 LF）与零字节 empty.txt 组成批次。附件快照保留原始字节，可在会话重开后继续使用。选择两项有效文件时保留一个批次和输入顺序。现有会话草稿使用 UTF-16 位置 2、长度 4 的选区。 [固定夹具](../../performance-fixtures/ai-attachment-drop/invalid-files.json)

## Windows 原版

原版 2235abb 的 WPF 会逐项报告不支持或空白的文件，使用读取成功的项目组成附件。在既有集成断言中，调用生产上传读取流程传入 unsupported.bin、空的 empty-upload.txt 和有效的 additional-text.ps1，检查结果只含一个 text/plain 项且提示包含两种异常。原版拖放调用同一读取逻辑，并另有直接触发 WPF 拖放事件的有效项目和全部拒绝测试。此处记录这些原版源码和断言。 [上传断言](../../TeXeed.AppTests/AiTests.cs#L184) · [拖放入口](../../../src/TeXeed.App/Controls/AiPanel.ComposerDrop.cs#L84) · [拖放专项](../../TeXeed.AppTests/AiComposerDropTests.cs#L78)

## AppKit

隐藏窗口经 AppKit 的 draggingEntered、draggingUpdated 和 performDragOperation 接受命名板上的 URL 文件清单，使用生产控制器和桥进程。另从系统文件选择器的完成回调入口传入同一批 URL，并经主输入框的命名粘贴板路线重复。上传夹具从完成回调进入应用，未自动点按系统面板。AppKit 错误动作构造并捕获实际 NSAlert 的文字，测试副本省略 WindowServer 的面板排序。所有样本保留原前台进程。 [原生复测](../../TeXeed.Mac.Tests/ai_attachment_drop_native/invalid_files.py) · [功能记录](functional.json)

构建 85 的两种输入顺序、两种上传顺序和粘贴均整批拒绝。候选在五种场景都只保留已勾选的 keep.txt，状态区显示「已跳过空文件 empty.txt」。重开后附件身份、快照、草稿相同。两版样本的项目文件字节和 mtime 均与试验前相同。全无效时，错误面板列出空文件和不支持的文件。直接请求另检查符号链接被拒绝、其它有效快照正常提交，以及全无效请求对存储字节无修改。 [功能记录](functional.json)

原有项目侧栏拖放、Shift 制作引用、混合项目及外部文件、两个同名文件的独立操作和回环读取均通过。 [原有流程复测脚本](../../TeXeed.Mac.Tests/ai_attachment_drop_native/run.py) · [保留的复测记录](previous-workflows.json)

Apple M6、macOS 27.2.1，820 × 620 点，两版优化 AppKit 和对应的构建 85/候选 Release 桥。每组先预热一对，再交错采七对独立进程。混合批次从分发到首次更新的中位耗时分别为 103.10 和 96.94 ms，配对中位差 −3.88 ms，七对范围 −7.93 至 +1.74 ms。再等待 50 ms 并完成布局后，配对中位差 −1.21 ms，范围 −11.81 至 +4.96 ms。构建 85 捕获错误面板文字，候选显示有效数和跳过提示。AppKit 进程净在用堆配对中位减少 1,681,712 B，范围 −1,699,568 至 −1,648,432 B，可见工作区控件均为 29。净堆含原生面板的构造与缓存。 [原生七对](native.json)

在两份有效文件的同操作对照中，分发、首次更新、稳定布局的配对中位差分别为 −0.002、+3.53、+8.02 ms。稳定布局范围 −0.10 至 +42.96 ms。净在用堆配对中位差 +61,216 B，七对均增加 54,128 至 96,112 B，控件仍为 29。仅变更全有效批次的成功文案，前一轮候选净堆配对中位差 −11,472 B。最终候选复用原状态标签，首次显示成功文案也覆盖上一批的跳过提示。净堆口径包含这次文本布局与缓存。连续桥接回读显示两条有效快照均保留，后一条响应仅带成功文案。 [正常批次七对](native.json) · [全有效批次省略成功文案的对照](native-before-success-notice.json) · [连续两批](functional.json)

## Chromium 原型

Chromium 159.0.8154.6、1000 × 800 像素视口，两种输入顺序交错，预热一对后采七对。旧原型保留两项，候选保留有效快照并提示空文件。首次更新配对中位差 −0.10 ms，两帧及 60 ms 后 −0.60 ms，净 JS 堆 −556 B，范围 −632 至 −484 B。可见控件均为 19。另实测浏览器文件选择、粘贴、全部空文件和重载恢复。 [浏览器脚本](../../TeXeed.Mac.Tests/ai_attachment_drop_native/browser.cjs) · [逐对样本](browser.json)
