# 双 AI 输入栏撤销和重做

同项目打开两个 AI 会话。左栏和右栏的草稿预存「左栏原稿」和「右栏原稿」。在两栏分别追加 `ab` 和 `xy`，等各自保存，回左栏焦点按 ⌘Z、⇧⌘Z。候选再到右边同样操作，通过本地回环模型可靠发送左稿，输入新稿，切换到文字相同的第三会话，再重开右栏。各步记录两个真实 AI 输入框、顶部编辑菜单命中、UTF‑16 光标和实际项目 JSON。右键断言剪切、复制和粘贴的顺序、目标与既有选区状态。

探针从生产编译输入挂载两个 AppKit 会话控制器及真实编辑菜单。预存草稿用本地桥接文件，键盘撤销使用 Quartz 转换后的 AppKit 事件，⇧⌘Z 的字符为 `z/Z`。构建 71 `68ab991` 的撤销落在最后改动的右栏，连同右栏 JSON 一起更新，当时焦点仍在左栏。候选仅更新当前输入栏。可靠发送后，左栏旧稿的命令失效，右稿及撤销可用。重开右栏读回完整文字。 [夹具](fixture.json) · [构建 71](appkit-build-71.json) · [候选](appkit-candidate.json)

Windows `2235abb` 的 `MainWindow.AiWorkspace.cs:19–21,59–64` 每会话创建独立 AiPanel，`AiPanel.xaml:57` 定义自己的 WPF TextBox，`AiPanel.xaml.cs:320–327` 将编辑写入本会话草稿，按键拦截只处理发送命令。顶栏 `MainWindow.xaml:25` 的编辑菜单未配置撤销或重做。原版这个夹具尚未运行。可在原版两栏用同一草稿和文本，分别按 Ctrl+Z、Ctrl+Y，查验实际输入、键盘焦点和各自落盘。

[原型测试](../../../prototypes/ai-chat-v02/composer-undo-browser.test.cjs) 连续试键盘输入、普通刷新、同文切换、删除到空后切另一个空稿、可靠发送，以及切换后在分支视图粘贴文件。两份同文或空白的草稿均各自开始记录编辑历史。

AppKit 基线与候选交错七对。记录 Quartz 分发、包括正常 300 ms 草稿防抖并等待桥接落盘的耗时、应用进程净在用堆及两栏可见控件。七对中始终焦点在左栏，候选写回左栏，基线接到按键后误把右栏写回。 [七对样本](appkit-paired.json)

复测运行 [原生探针](../../TeXeed.Mac.Tests/ai_composer_undo_native/run.py) 并加 `--bridge <TeXeed.Mac.Bridge>`。配对运行加 `--pairs 7`，复用已编译的两版可加 `--reuse-binaries <先前测试根>`。

另作五对诊断。两版将键盘焦点留在最后录入的右栏，执行同一文本改动，单独读取分发完成时及磁盘持久后的净在用堆。AppKit 运行环境为 arm64 macOS 27.2.1，本地桥接；窗口透明，前台应用未切换。 [同草稿配对](appkit-matched-draft-paired.json)
