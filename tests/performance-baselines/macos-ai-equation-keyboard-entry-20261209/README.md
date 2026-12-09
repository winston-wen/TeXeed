# 公式引用与表格阅读的键盘焦点

KUMA 的 Windows 0.6.29 正式主窗口分别显示正文和表格中的跨轮公式引用。单击后对应的阅读控件仍持有焦点，原有普通文字选区保留。此时按 Ctrl+Enter 的事件到达阅读控件，预览保持打开。Tab 从两处均到本轮答复时间，随后到主输入框。Shift+Tab 从正文到发送时间，从表格先回外层正文，再到发送时间。测试通过原生窗口操作，并另用程序设焦核实引用本身的键盘入口。 [KUMA 操作记录和日志路径](../macos-ai-qualified-equation-revision-20261209/README.md)

构建 245 的 AppKit 表格会在第一次 Shift+Tab 跳到发送时间。构建 246 先让本轮正文接收焦点，第二次 Shift+Tab 再到发送时间。正向 Tab、点编号预览、对应阅读控件的焦点及源选区均以原生 AppKit 事件和浏览器原型复测。

Apple M6、macOS 27.2.1 上交错测七对。正文从一次 Shift+Tab 起计时，表格从连续两次 Shift+Tab 起计时，两组都观察后续 180 ms 的焦点。正文和表格的同步配对中位差为 −0.002、−0.018 ms，包含延迟观察的差为 −0.05、+1.46 ms，净在用堆差为 +8,144、−4,224 B。可见控件数均为 23。焦点沿用已有的正文阅读区和时间控件。正文组的净在用堆差包含期间执行的 AppKit 布局和预览工作。 [逐对读数](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_history_equation_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --equation-focus --before 549735c9
node prototypes/ai-chat-v02/equation-reference-browser.test.cjs
```
