# 跨轮回源保留长公式横向位置

KUMA 正式版 0.6.29 在原生正文公式上预置横向偏移 205 DIP。由后面的轮次双击或在夹具设焦后按 Ctrl+Enter 回源，目标轮整理区退出，正文重新可见，横向偏移仍为 205 DIP。预览的横向轨独立，单击后可从 0 滚至 85.21 DIP。[KUMA 复测详情](../macos-ai-qualified-equation-revision-20261209/README.md)

AppKit 夹具在同一轮中放两条可横滚公式，用连续 Quartz 横向滚动事件分别移到 205 和 119 点。正文开始整理后切到远处的源引用，打开预览并返回首条公式。原型与 AppKit 都检查两条公式的独立位置。构建 244 每次回源都把偏移还原为 0 和 0。构建 245 保留 205 和 119，目标公式行顶仍距外层视口 24 点，保留源选区、两份草稿和第 2 轮整理。

Apple M6、macOS 27.2.1，同一桥接程序和夹具交错测七对。双击及 Ctrl+Enter 的结束耗时配对中位差分别为 −2.93 和 +2.78 ms，净在用堆分别增加 9,568 和 10,976 B，可见 AppKit 控件均为 25。两个样本组都从触发回源计时，等待目标轮还原后观察 220 ms。原生在滚动发生时保存非零偏移，由可见公式重新挂载时恢复。净在用堆的增量涵盖偏移记录、公式识别信息和恢复时的 AppKit 滚动布局。 [逐对读数](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_history_equation_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --qualified-draft --positioned-rails --before e37764a2
node prototypes/ai-chat-v02/equation-reference-browser.test.cjs
```
