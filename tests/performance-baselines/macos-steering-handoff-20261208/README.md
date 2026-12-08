# macOS 引导交接提示

当前轮还有未确认的引导时，输入框上方保留交接提示。最后一条引导确认后或当前轮停止时清除该提示。未确认的消息按原状态保存在待处理列表。使用 Windows 0.6.24 `05ad9ca9` 的提示语和收起条件。Windows 采样在 `main` 的 `tests/performance-baselines/steering-handoff-20261208.json`。

AppKit 探针使用 876×727 点窗口和包含 72 段正文的旧轮。首次测试通过发送框的按钮提交引导，第二次在 390 点宽的窗口把已排队项转为引导。回环服务暂缓发送响应时，探针通过相同的 AppKit 回执入口验证提示及其他通知，再让真实桥接响应结束并检查落盘数据和独立草稿。原型使用可控制的浏览器时钟，分别确认两条引导，检查等待提示何时消失，以及停止后列表如何保留未确认的引导。

```bash
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_queue_native/run.py "$bridge" --steering
python3 tests/TeXeed.Mac.Tests/ai_queue_native/run.py "$bridge" \
  --steering --benchmark f10d5859 --shared-bridge --rounds 7
node prototypes/ai-chat-v02/branching-followups-browser.test.cjs
```

构建 182 与 183 使用同一桥接程序，热身两对后采七对交错样本。回执耗时含一次任务让出及布局，内存记录净在用堆差值。性能模式逐次记录视口读数；功能模式继续检查视口位移。 [原始样本](native.json)

直接引导的回执配对中位差为 +0.22 ms，净在用堆 −22,816 B，可见控件均为 24。转为引导并显示独立提示时分别为 +0.03 ms、−4,128 B，控件均为 24。成对结果中两版派发和完成时的视口偏移均为 0。先前在隐藏窗口的旧版运行读到 187 点偏移，在可见窗口的新版运行有一次读到 3 点偏移。正式配对未再复现，触发条件仍待确认。
