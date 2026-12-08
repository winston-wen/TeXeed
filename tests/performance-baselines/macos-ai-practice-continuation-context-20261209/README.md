# 早期轮次参与同轮续答

KUMA 使用 Windows 0.6.29 `07173444` 的实际 WPF 窗口和回环 Responses 服务。会话依次包含中止轮、未确认的待答轮、确认目标和已完成的后续轮。选择目标选项时请求数为 0。点击确认后，首个请求按顺序包含中止轮的原指令、残答和作为历史观察传入的工具记录，以及较早待答轮的原指令和题面。请求也包含目标轮及其确认值。前轮未确认的答案、后续轮、主输入框草稿均未发送。焦点从选项到确认按钮，经原轮状态区返回主窗口。确认值在回复到达前已落盘，完成及重开后续答仍在原轮。

KUMA 另在回环扣住响应期间排队一条消息，再让响应以 HTTP 400 结束。确认值保留，队列暂停。手动重试只发出一次请求，沿用确认值，完成及重开后队列仍暂停。两组原始记录在 KUMA 的 `artifacts/ai-confirmed-continuation-context-0629-kuma-20261209/`，分别位于 `context-success-main-window/` 与 `context-queue-retry-main-window/`。两组均无外部模型请求。

Mac 构建 229 `50431b34` 的首次确认和重试均漏掉较早的中止轮和待答轮。构建 230 按 Windows 的轮次顺序纳入这些历史。Mac 存档中的半截流式回复若缺少「本轮未完成」标记，在组装模型上下文时补上，保留原存档。回环夹具在失败和重试的请求中逐项核对题面、残答、历史操作观察及它们的顺序，并检查后续轮次、未确认的作答、主草稿和队列内容均未发送。已确认值在存档中只出现为一条确认记录。单独的判题和排队回归同时覆盖批改、解锁和重交。原型测试使用本地回放，核对写入模拟请求的数据以及原有草稿和后续轮次。

Apple M6、macOS 27.2.1，使用同一个 876 × 727 点 AppKit 探针复测构建 229 和 230。用两对预热及七对交错样本重放较早轮确认、滚动到后续轮、接收片段和完成回复的过程。收到片段至延迟布局结束的配对耗时中位差为 −4.575 ms，完整回复至延迟布局结束为 −3.934 ms（−70.917 至 +4.700 ms）。两阶段净在用堆的配对中位差为 0 B 和 +8,480 B，最终差值范围为 −9,936 至 +17,488 B。这里记录的是 AppKit 进程净堆，桥接进程另计。两版最终视区均无可见交互控件，焦点保持在主窗口，原段落位移小于 0.001 点。构建 221 在同一视口夹具上完整回复至布局结束的历史中位数为 469.598 ms，构建 229 和 230 的本次中位数为 434.274 和 426.259 ms。 [逐对样本](paired.json) · [历史样本](../macos-ai-practice-continuation-viewport-20261209/appkit-pairs.json)

同机桥接夹具也经两对预热及七对交错，比对真实回环请求和存档。首个确认与重试均多 5 帧，测试将 `input` 解码为 JSON 后以同一 UTF-8 格式重编码，增加 490 B。应用收到桥接请求至回复并保存的配对中位差为 +2.624 ms 和 +0.360 ms。测量包含桥接进程启动。

Chromium 151.0.7922.34，876 × 727，使用 40 个普通历史轮加待答轮、目标轮和后续轮。依次测确认点击、随后两个动画帧、可见控件和 V8 分配，两对预热后交错七对。新增快照保留了点击当时的数据。配对中位差为 +0.2 ms 和 +0.3 ms，两版目标轮均为一个可见控件、一盏状态灯，轮次位置变化相同。V8 采样分配增加 42,268 B，范围 +27,848 至 +63,232 B。直接结构化复制省去 JSON 文本中间产物，相同夹具的配对中位增量由 53,832 B 降至 42,268 B。 [逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py "$bridge" --context-evidence artifacts/continuation-context.json
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --focus-order --continue-reading
node prototypes/ai-chat-v02/turn-decision-browser.cjs
```
