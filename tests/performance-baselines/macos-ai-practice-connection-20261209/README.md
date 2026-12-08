# AI 正文练习的续答连接

Windows 0.6.29 在确认或重试时，经同一入口核对本轮原先的连接。Mac 在调用模型前执行同一检查，界面给出重新激活原连接的提示。桥接在锁定会话并读到实际轮次后另行核对连接。 [Windows 续答入口](../../../src/TeXeed.App/Controls/AiPanel.TurnInput.cs) · [Windows 连接检查](../../../src/TeXeed.App/Controls/AiPanel.Models.cs)

Mac 构建 218 的桥接测试用两个本机回环地址。由 A 出题，保存选择后切至 B，确认会向 B 发出请求，把原轮连接改为 B，并写入确认记录。构建 219 拒绝在 B 上确认或重试，两路径的请求计数及会话文件字节均不变。重新激活 A 后可确认、重试、在原轮收到后续问题并再次确认。AppKit 探针同时核对了提示、原有轮次和草稿，以及确认时的原轮进度灯和阅读位置。原型在重开已确认任务而当前连接不同的情况下，保留锁定的选择和重试入口。

KUMA 的实际 WPF 窗口另跑通出题、保存选项、重开确认、第 1 轮续答、普通练习随消息提交、判题解锁和再次提交。选中及重开都未增加模型请求。续答期间阅读偏移为 457.073 DIP，选项相对视区顶边保持 187.10 DIP。收到普通回复后再提交的题继续锁定，两次答案与首次判题评语均在存档中。原始记录在 KUMA 的 `artifacts/ai-exercise-chain-0629-kuma-20261209/scrolled-chain-main-window/`，包括 `chain-prepare.json` 和 `chain-resume.json`。

Apple M6、macOS 27.2.1，AppKit 构建 218 `f2746742` 和 219 同用新桥接及有原连接记录的 876 × 727 点夹具。使用原连接确认，两对预热后交错七对。点击同步耗时差中位数 +0.002 ms，至等待状态及其延迟布局结束的差 −1.495 ms，范围 −7.706 至 +28.007 ms。净在用堆差中位数 −7,920 B，范围 −37,248 至 +23,024 B。各样本均有 5 个可见阅读控件和 1 盏进度灯，阅读偏移变化为 0。 [AppKit 配对样本](appkit-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --connection-binding --record-retry
node prototypes/ai-chat-v02/turn-decision-browser.cjs
```
