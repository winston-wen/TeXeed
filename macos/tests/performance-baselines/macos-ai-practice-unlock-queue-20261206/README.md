# 手动解锁后暂停排队

沿用 [练习排版夹具](../macos-ai-practice-unlock-20261206/) 的长答和已提交的「保留答案」。增加两条待发送消息，第一条带原答引文，第二条带本地模拟文本附件。主框草稿为「保留原稿」。正常打开时的队列恢复会另行记录暂停原因。为核对手动解锁自身如何保存状态，AppKit 探针在打开会话和公式排版完成后安排未暂停的队列。

桥接测试使用同一临时会话，核对解锁和暂停同时保存。暂停时调用真实的队列派发入口得到零请求。重开、重填后明确继续排队，确保顺序、附注和附件随两条消息保留。基线桥接结果来自安装版构建 50。构建 51 沿用相同的手动解锁和队列保存代码。Mac 的可见队列标题、继续按钮和状态提示另在禁止激活的 AppKit 窗口检查。

Win11HyperV 原版 `2235abb` 使用同一夹具。公式显示后，在私有桌面左击锁定的输入框，由 WPF 自动化触发弹窗内的「解锁本轮题目」。关闭并重开后，两条待发送消息和原草稿均保留。明确点击「继续排队」前，回环模型收到零次请求。原生重填和点击继续后，两条请求各发一次，按原顺序携带新答案与引文、附件名与附件内容。原提交仍为「保留答案」。原版对已暂停原因的保留由源码核实。 [原版运行记录](windows-2235abb.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_unlock_queue_native/bridge.py --bridge /绝对路径/TeXeed.Mac.Bridge --output artifacts/ai-unlock-queue
node prototypes/ai-chat-v02/form-unlock-queue-browser.test.cjs
```

性能的 `native.py --help` 列出可复用的两个 AppKit 探针、桥接二进制和实际生成的公式 SVG。探针源见 `ai_practice_unlock_native/Probe.swift`。AppKit 七对同机测试采用 Apple M6、macOS 27.2.1、Swift 6.4.2。两边都使用 Release 桥接和优化编译，从打开弹窗的动作量到存盘并显示新状态，另包含 65 ms 延迟检查。净在用堆为 AppKit 原生 `malloc` 使用差，包含原生控件和布局缓存。
