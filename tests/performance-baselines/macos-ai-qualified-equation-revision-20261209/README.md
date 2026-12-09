# 跨轮公式回源与未提交的整理稿

KUMA 使用 Windows 0.6.29 正式版 TeXeed。原生菜单打开第 1、2 轮的整理，修改两处正文，从第 3 轮的公式引用回源。单击只显示 `(1:1)` 预览，预览横轨从 0 滚至 85.21 DIP，正文选区和外层视口保持。双击及 Ctrl+Enter 都关闭第 1 轮整理并打开已保存的公式 `(1)`，维持第 2 轮整理和两份磁盘草稿。两轮原答、修订历史和源选区均保留。

短会话受到外层滚动下限约束，外层偏移 47.46 DIP，公式行顶距视口 67.56 DIP，正文公式横滚维持预置的 205 DIP。折叠目标在可见区上方 1304.47 DIP 时，双击展开第 1 轮与两级必要标题，保留无关标题及第 4 轮折叠。公式行顶距视口 24 DIP，正文公式横滚为 0。双击后焦点在源轮阅读区，Ctrl+Enter 后在源公式引用。模型请求为 0。KUMA 原始日志位于 `C:\Users\winst\Desktop\texeed\artifacts\ai-cross-formula-draft-origin-0629-kuma-20261209` 下的 `mouse-main-window`、`keyboard-main-window` 和 `folded-main-window`，文件名均为 `cross-formula-draft.json`。

Apple M6 的 AppKit 夹具在公式之后增加 42 段，使源轮到目标的外层滚动距离可复测。采用实际鼠标和键盘事件，校验视口位置、打开的整理容器、源选区、主编辑框草稿以及磁盘上的原答与整理草稿。Mac 鼠标组保留阅读区选区，键盘组通过阅读区选中引用来接收按键。Windows 的独立引用键盘焦点仍待对齐。

macOS 27.2.1 上交错运行构建 243 与 244 的原生夹具，各预热一次后测七对。构建 243 关闭浮窗后视口保持在 1957 点，公式仍在视口上方 1822.75 点，两个整理容器仍在。构建 244 把外层偏移改为 112.25 点，公式行顶距视口 24 点，仅关闭目标轮的整理。两种触发的结束等待均包含 220 ms 的布局观察窗口。双击和键盘的结束耗时配对中位差分别为 +272.60、+273.26 ms，净在用堆 +419,696、+419,472 B。两版可见 AppKit 控件均为 23。

构建 244 等候目标轮已有的草稿写入，必要时写回尚未保存的修改，再排版目标轮并定位公式。已保存的同一段无需重复写入，写回后直接撤下单轮整理区，省去一次草稿视图刷新。测量涵盖上述写入等待、远处的公式布局和视口恢复。净在用堆包含排版、滚动和桥接对象在测量时刻的存量。 [逐对读数](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_history_equation_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --before f066d5e4 --qualified-draft
node prototypes/ai-chat-v02/equation-reference-browser.test.cjs
```
