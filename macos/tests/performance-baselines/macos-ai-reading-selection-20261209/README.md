# AI 提问和答复的独立选区

KUMA 的 TeXeed 0.6.29 `0717344` 在实际 WPF 阅读区中加载两轮合成会话。四个 MarkdownView 均通过拖动创建了不同的选区，然后复测右键、主输入框、轮尾和左键返回。只读取内存中的复制载荷，系统剪贴板序列号保持，外部模型请求为零。原始矩阵、屏幕像素和截图位于 KUMA 的 `artifacts/ai-cross-turn-selection-0629-kuma-20261209/native-final/`。

Mac 在同一阅读滚动视口中按提问、已发送引文列表和每段答复保存各自的选区。打开菜单时恢复命中文本的选区。右击提问的选区内外均保留选区。右击答复的选区外会收起本段选区，其他控件的选区仍可调出。复制和标签沿用命中的文本和原位置。轮尾单击把焦点交给阅读滚动区，右键菜单初开保留来源，移入轮尾菜单项后隐藏来源选区。返回来源后恢复其选区。切换主题时以当前控件范围和原文字校验选区，公式重排沿用阅读区的字符偏移映射。

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py
python3 "$probe" --bridge "$bridge" --output artifacts/reading-selection --before 361c4b97 --before-owned --selection-scope --pairs 7
python3 "$probe" --bridge "$bridge" --output artifacts/reading-selection-citations --citation
TEXEED_SELECTION_DRAGS=1 python3 "$probe" --bridge "$bridge" --output artifacts/reading-selection-drag --selection-scope --foreground
```

配对采样使用 AppKit 选区 API 准备四个相同范围，并投递真实窗口右键、悬停及键盘事件。前台拖动验证另外投递实际的按下、拖动、抬起序列。引文探针用私有剪贴板核对普通提问和引用列表的独立复制，保存标签后重开回源。

Apple M6、macOS 27.2.1，以构建 216 `361c4b97` 为对照，交错采七对。建立选区耗时的中位差为 −0.038 至 +0.005 ms，净在用堆中位差为 +64 至 +384 B。选区的范围、方向和文字保留在随会话切换而清空的内存表内。除第一次打开提问菜单外，菜单打开耗时中位差为 −0.056 至 +0.185 ms。提问菜单首次打开的差为 −1.213 ms，样本范围 −3.830 至 +2.354 ms。恢复提问选区后会提取用于复制和标签的内容，首次命中及换主题后对应的净在用堆中位差为 +17,648 与 +13,152 B，两种测量的逐对差值均有正负。各样本的可见视图数相同。

[KUMA 记录摘录](windows.json) · [AppKit 逐对样本](appkit-paired.csv) · [前台拖动样本](foreground.json) · [AppKit 测试](../../TeXeed.Mac.Tests/ai_footer_context_native/Probe.swift) · [引文测试](../../TeXeed.Mac.Tests/ai_footer_context_native/CitationProbe.swift) · [原型测试](../../../prototypes/ai-chat-v02/reply-footer-browser.test.cjs)
