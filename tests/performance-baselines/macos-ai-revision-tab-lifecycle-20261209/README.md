# 普通发送和会话标签切换

KUMA 的 Windows 0.6.29 并行保留两个轮次的整理，向回环模型发送一条普通消息。生成时及回复落盘后，两个整理容器都可见，源码保持收起。切到相邻会话再切回，原容器继续使用，视口仍在 45.62 DIP，焦点留在标签标题。 [KUMA 原始日志位置](../macos-ai-cross-turn-revision-20261209/kuma.json)

Mac 用 1450×900 点的主窗口和相邻会话标签。两个轮次各留一份未提交的整理稿，从主输入框发送普通消息。回环服务在探针读到待回复消息后才放行。探针通过每轮的正文右键菜单确认生成时、落盘后和切换标签后的整理状态，核对切回前后的实际视口、获焦控件及两轮整理对象。最后读回磁盘，确认两轮的用户整理稿、原答、未改动的历史和相邻会话的输入草稿。构建 242 的切换焦点进入主输入框。构建 243 的焦点停在本次激活的标签标题。

在同一 Apple M6、macOS 27.2.1 和构建 242 桥接器上预热一对，交错测七对。两版的视口都保持在 90 点，可见控件都是 48 个。标签往返耗时包含 160 ms 的延迟排版观察，中位数为 394.41 和 393.48 ms，配对中位差为 −1.57 ms。净在用堆的配对中位差为 −11,104 B。两版均核对回复落盘和两轮草稿保留。 [AppKit 配对样本](native.json)

Chromium 专项通过发送按钮和两个标签完成同样的试用，再核对切回后可用的逐轮撤销、保存和取消。原型复用两轮原有的整理节点和撤销记录。七对样本另测两个标签的往返，预热两对，计时至视口恢复。视口均保持在 90 px，两版耗时中位数为 57.96 和 59.41 ms，配对中位差为 +1.04 ms。CDP 堆抽样中位数为 1,080,632 和 1,076,528 B。返回后，整理容器由零增加到两个，源码输入框均为零。 [浏览器配对样本](browser.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run_lifecycle.py --bridge "$bridge" --output artifacts/revision-lifecycle
node prototypes/ai-chat-v02/turn-revision-browser.test.cjs --cross-turn
```
