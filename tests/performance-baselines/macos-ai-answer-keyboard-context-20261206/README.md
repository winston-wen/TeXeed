# AI 阅读区的键盘菜单

Windows 原版 `2235abb` 在回答正文收到 Shift+F10 或菜单键时，按当前插入点保存段落位置并由 WPF 显示回答菜单，菜单命令沿用当前选区。答案和滚动表格共用菜单。已有 Windows 原生记录覆盖鼠标打开正文菜单和尾注命令，新用例的原版键盘依据为源码。 [回答的键盘处理](../../../src/TeXeed.App/Controls/AiPanel.Annotations.cs) · [段落目标](../../../src/TeXeed.App/Controls/MarkdownView.Clipboard.cs) · [原版鼠标实测](../macos-ai-context-20261205/) · [尾注实测](../macos-ai-footer-context-20261205/)

AppKit 用同一临时会话和同一运行时对照构建 94 `23dedca`，将真实 Shift+F10 键事件送至聚焦的阅读控件。基准的正文和表格四个键盘场景均未弹出菜单，普通右键仍打开八项。候选在正文和表格保留有无选区的状态及焦点。正向和反向跨段选择各自定位活动端的段落。已发送引文继续使用自己的三个命令，历史查阅继续只允许复制。原生菜单的选择测试实际保存一条针对所选正文的标签，再从无选区的光标进入指定段落的原位整理，两处都保留会话草稿。 [功能观察](keyboard-actions.json)

七对测量在 Apple M6、macOS 27.2.1 的离屏 AppKit 窗口完成，复用等同的文稿、运行时和菜单探针。两版预热一对，交错次序。弹出时间计至 AppKit 开始跟踪菜单，基准的键盘路径只有调用返回耗时。键盘分发时间包含探针等待 25 ms 后关闭已打开菜单。净在用堆采集于同一事件返回后，包含 AppKit 步骤和菜单缓存。 [原始样本](native.json)

正文有选区、纯光标与表格相应两项的键盘弹出中位数为 0.233、0.196、0.183、0.167 ms。新路径在同一次按键实际创建并追踪八项 AppKit 菜单，四类净在用堆配对中位差分别为 +794,080、+878,400、+860,304、+830,640 B。此差值覆盖菜单建项和系统转接保留的内存，探针未将两部分单独计量。菜单关闭后可见控件数保持正文 75、表格 80。既有鼠标入口的首次弹出中位数为 14.204 → 14.142 ms，净在用堆配对中位差为 +3,504 B，各对为 −10,192 至 +8,240 B。 [逐对读数](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge /绝对路径/TeXeed.Mac.Bridge --keyboard-context --keyboard-actions --output artifacts/ai-keyboard-functional
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge /绝对路径/TeXeed.Mac.Bridge --keyboard-context --before 23dedca --pairs 7 --output artifacts/ai-keyboard-paired
```
