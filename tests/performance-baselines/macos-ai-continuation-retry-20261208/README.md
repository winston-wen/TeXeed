# 同轮续答中止后的页脚

KUMA 的 Windows 0.6.29 `0717344` 和 macOS 使用同一原轮、后续无关轮次和未发送草稿。原轮有表内单行输入、单选和复选。确认后让本机模拟服务等待，分别按停止及释放相同 JSON 格式的 HTTP 400。主窗口提供项目清单，四条错误摘要使程序中止的页脚比用户中止低 79.500 点。重试的网络请求再次携带原轮已确认的三个值，原轮编号、后续无关轮次、每次确认记录及主输入框草稿保留。 [KUMA 的控件边界、过程基线和按键记录](kuma.json)

构建 197 的「用户中止」与「程序中止」共用答复页脚。文字取持久化中止时刻，以本机时区显示。「↻ 重试」位于时间文字后，间隔 12 点，可访问名是「重试本轮」。876 与 479 点栏宽均同排，行高 26.5 点，向下留 16 点空隙后绘制 1 点分隔线。300 点栏宽换行后，行高为 43.4 点，命令在下一行左侧留 12 点。实际按钮宽与 KUMA 相差 0.003 点。Mac 的等待、用户中止和程序中止页脚整体都比 KUMA 高 3.338 点。等待转为用户中止时，两端页脚都下移 53.000 点。程序中止时都下移 132.500 点，剩余偏差在开始续答之前已存在。 [AppKit 位置与焦点](appkit-layout.json)

原生测试以页脚为起点，两次 Tab 到重试按钮和下一轮题面，两次 Shift+Tab 回到按钮和原页脚。按重试时收到焦点的页脚在续答开始时把焦点还给主窗口。确认对话接收的两次实际 HTTP 请求、停止后重读存档、用户与程序中止、重试、再次等待及独立草稿都在同一探针内复测。

以 Apple M6、macOS 27.2.1 的 876 × 727 点 AppKit 面板和同一个 HTTP 400 响应比较构建 196 `387ac128` 和 197。回环在先前确认请求到达后释放响应，每次开新进程，先热身再交替七对。196 可重试程序中止，用户主动中止后取消了会话读回，重试入口未出现，因此以程序中止作为可配对的测量路径。到重试按钮可见的时间配对中位差 +1.829 ms，范围 −3.212 至 +76.617 ms。继续等待 180 ms 后中位差 +7.547 ms，范围 −0.120 至 +87.019 ms。可见时净在用堆配对中位差 −23,696 B，稳定后为 +41,056 B，范围 −5,360 至 +89,840 B。两版均有 6 个可见阅读控件。 [AppKit 样本](appkit.json)

两套 AppKit 源码再共用 197 的桥接运行三对，稳定后净堆配对中位差仍为正（+86,112 B，范围 +23,344 至 +98,176 B），可见时间差为 +66.132 ms（+0.024 至 +72.660 ms）。桥接的时间格式和诊断文字在这三对中相同。新版为中止轮次按需挂载同一套答复页脚，等待页脚随原题状态缓存。采样在重试之前，保留以往中止记录发生在重试之后。读回存档和退出生成状态各可触发阅读区重排，现有净堆和总耗时仍无法把页脚挂载、正文重绘与 AppKit 缓存的费用分开。 [共用桥接样本](appkit-same-bridge.json)

Chromium 159 在 479 × 795 px 用同一 DOM 按钮确认并主动中止。两次热身后交替七对，停止动作的同步时间中位差为 0 ms，两帧后墙钟时间 +4.700 ms（−11.500 至 +13.100 ms），确认及停止路径的主线程任务时间 +0.025 ms。V8 采样配对中位差 +7,204 B（−21,796 至 +31,196 B）。原轮增加一个可用的重试按钮，页脚高度一致。真实浏览器点击另行验证了中止后重开、锁定作答、重试、键盘顺序及独立草稿。 [Chromium 样本](chromium.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
runner=tests/TeXeed.Mac.Tests/ai_practice_native/run.py
python3 "$runner" "$bridge" --record-retry
python3 "$runner" "$bridge" --record-retry --user-stop --narrow
python3 "$runner" "$bridge" --record-retry --user-stop --wrapped
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py "$bridge"
node prototypes/ai-chat-v02/turn-decision-browser.cjs
node prototypes/ai-chat-v02/continuation-retry-performance.cjs /path/to/build196/prototypes/ai-chat-v02/index.html artifacts/continuation-retry.json
```
