# 练习附件的选择、提交和上次提交

在「整理笔记」的文件练习中上传 `notes.txt`，引用 `additional.txt`，在附件列表取消勾选 `additional.txt`，提交并解锁。所选计数由 2 变为 1，提交后只记录 `notes.txt`。解锁及重开会话后，原附件单独列为上次提交。未勾选的引用仍在附件列表。此时发送另一条消息会按当时的勾选状态决定是否携带附件。

Windows 0.6.20（`2235abb`）的 [文件控件](../../../src/TeXeed.App/Controls/MarkdownView.FormAttachments.cs) 和 [提交状态](../../../src/TeXeed.App/Controls/AiPanel.FormAttachments.cs) 提供相同计数和三个菜单动作。已有 WPF [附件与解除锁定测试](../../../tests/TeXeed.AppTests/AiFormAttachmentTests.cs) 和 [判题后重开测试](../../../tests/TeXeed.AppTests/AiFormGradingUiTests.cs) 覆盖相应显示和数据。新的双文件夹具使用 Mac 实测及 Windows 源码对照。

[桥接测试](../../TeXeed.Mac.Tests/ai_practice_bridge.py) 使用本地 Responses 回环检查实际请求及重开的同一份会话。加 `--attachment-evidence` 可导出 [六个状态](attachment-stages.json)。用同一 JSON 输入 [AppKit 探针](../../TeXeed.Mac.Tests/ai_practice_attachment_native/Probe.swift)，核对计数和提示，以合成 NSEvent 验证右键和 Control 点按解析为同一份练习菜单，并调用三个真实菜单动作。锁定后相同动作不会发起附件请求。选文件的系统面板未在这组操作中开启。

构建 88 与候选先暖身一对，再交错各运行七次。独立的 AppKit 窗口不激活，采集六次连续状态更新及同步布局，等待 45 ms 后采净在用堆。同步耗时和稳定耗时的配对中位差分别为 −0.08 和 −0.01 ms，净在用堆 +4,544 B，包含按钮的状态及提示文案。控件由三减为二。 [原生读数](appkit-functional.json) · [配对样本](appkit-paired.json)

[原型回归](../../TeXeed.Mac.Tests/ai_practice_attachment_native/browser.cjs) 在 Chromium 通过 DOM 事件打开练习菜单、模拟选择文件并取消勾选，再提交、解锁和重开。两版先暖身一对，再用相同的取消勾选操作交错采七对。同步布局和等待后的配对中位差分别为 +0.1 和 +0.8 ms，净在用堆 −4,544 B，表单可见控件均为 13。 [功能读数](chromium-functional.json) · [配对样本](chromium-paired.json)
