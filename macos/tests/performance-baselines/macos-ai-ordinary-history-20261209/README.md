# 等待答题时另开一轮讨论

KUMA 用 Windows 0.6.29 `07173444` 的实际 WPF 主窗口，从主输入框发送一条新讨论。首个 Responses 请求依次包含中止轮的原指令及标着「本轮未完成」的残答，作为历史观察传入的工具记录，待答轮的原问题及题面，新讨论问题。单选值只在题面的选项定义中出现。待答轮的实际选择和未确认文字草稿留在存档。首个回环响应扣住时，前轮确认暂时禁用，文本框和单选仍可用。新讨论完成及重开后，旧轮再次可确认，仍无确认记录。外部模型请求为 0。KUMA 原始记录位于 `artifacts/ai-ordinary-send-history-0629-kuma-20261209/ordinary-native-main-window/`。

Mac 构建 230 `0538494c` 的普通讨论请求漏掉这两个早期轮次。构建 231 按上述顺序保留。完整桥接回归还覆盖同轮续答、失败后重试、队列暂停、改稿和判题。追加一条普通讨论后，Mac 存档中的原题仍待确认，答案草稿完整。AppKit 另通过既有的手动重试回归，确认中止的轮次及历史观察仍能参与重试。agy 路径沿用本机 ACP 测试。

Apple M6、macOS 27.2.1，两版使用同一个包含中止轮、待答轮及草稿的最小桥接夹具，分别预热两次后交错跑七对。首个普通发送请求多 5 帧，解码后按同一 JSON 格式以 UTF-8 重编码多 464 B。截至保存回应的配对耗时中位差为 +1.623 ms，范围 −12.063 至 +19.924 ms，包含桥接进程启动。 [逐对样本](bridge-paired.json)

Chromium 151.0.7922.34，876 × 727，复用 40 轮历史及待答题的原型夹具。两对预热后交错七对，点击发送的配对中位耗时差为 0.0 ms，计入后续两个动画帧后为 −0.1 ms。V8 采样分配中位差为 +18,448 B，范围 −39,812 至 +137,992 B。数据快照只保留至当前请求结束。两版待答区均保留三个控件，新讨论均有一盏灯，原待答轮的纵向位移一致。构建 231 在回放期间禁用确认与结束，仍可编辑待答草稿，完成后恢复确认。 [浏览器逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py "$bridge" --context-evidence artifacts/ordinary-history.json
python3 tests/TeXeed.Mac.Tests/ai_manual_retry_native/run.py --bridge "$bridge" --output artifacts/ordinary-history-retry
node prototypes/ai-chat-v02/turn-decision-browser.cjs
```
