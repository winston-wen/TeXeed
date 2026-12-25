# 长回答拆段与合段的视口

夹具包含 40 轮会话，第 18 轮有 70 段。用 740×720 窗口打开第 44 段的右键菜单，选择「整理这一段」，把光标放在第 4 个 UTF-16 位置。按 Enter，检查上一段的位置和续段的光标；按 Backspace，确认回到接缝；按 Esc 回到排版，再按 Ctrl+S，重开会话验证实际保存。中段距视口上缘 150 点，底边场景在源码编辑框稳定后对齐视口下缘。

Windows 0.6.29 在 KUMA 的正式主窗口重复两次。中段拆段、合段和 Esc 后，第 43 段首字的 Y 均为 118.21 DIP。贴底时 Enter 把焦点交给视口外的续段，原段的首字不动。原样拆合后保存时，首个渲染帧显示了较后的轮次，稳定后原段回到整理前的位置，磁盘上仍是原有 70 段。 [Windows 读数和原始日志位置](kuma.json)

AppKit 使用 Apple M6、macOS 27.2.1 和相同的构建 240 桥接器，对照构建 240 与 241。从原生键盘事件计时至源码框取得焦点，随后核对排版稳定时的字形框、视口尺寸及光标位置。中段预热一对，交错采七对。拆段后上一段的位置变化由 18.375 点降至 0.5–1 点，下一段的位移由 56.5 点降至 36.625–37.125 点。合段回到接缝后，上一个段落距拆段前 1–1.5 点。两版打开整理时均为三个可见控件和一个源码输入框。拆段至续段获焦的中位耗时 301.59 → 299.43 ms，配对中位差为 −0.28 ms，净在用堆配对中位差为 −22,976 B。保存至状态稳定的配对中位差为 +4.80 ms，包含重排后的 250 ms 观察窗口。 [AppKit 配对样本](native.json) · [同夹具的较早记录](../macos-ai-inline-revision-20261205/)

底边预热一对，交错采三对。拆段的旧版会把视口向下滚 296 点，段落保存提示开合也会改变视口高度 18.5 点。构建 241 的三次外层偏移变化均为零，视口高均为 541 点，续段源码框从 Y 547.5 开始，键盘焦点在续段偏移 0。中位耗时 306.82 → 306.53 ms，净在用堆中位数 215,776 → 50,192 B。

Chromium 采用新建页面，分别测中段和底边。每种场景预热两对，交错采七对。从 Enter 事件捕获计时至第二次动画帧，CDP 以 512 B 间隔抽样堆分配，按与视口相交的可见控件计数。中段上一个段落的 Y 一直稳定，两版的中位耗时均为 13.5 ms，可见控件均为 1，抽样分配 98,928 → 102,560 B。底边旧版向下滚动 36 px 并露出续段，本版保留原视口，待用户滚动后可看到已取得焦点的续段。底边中位耗时 13.3 → 13.2 ms，可见控件 1 → 0，抽样分配 102,060 → 99,220 B。 [浏览器配对样本](browser.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --escape --measure
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --escape --measure --bottom-split
node prototypes/ai-chat-v02/turn-revision-browser.test.cjs --long-viewport
```
