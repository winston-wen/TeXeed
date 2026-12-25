# 回复结束时已打开的解锁提示

KUMA 在 Windows 0.6.29 `07173444` 的实际 WPF 主窗口发送普通讨论并用回环扣住生成。正常完成、通过停止按钮的辅助功能调用停止、向停止按钮投递鼠标消息停止，三组稳定后都保留同一个浮窗、按钮及源框实例，旧按钮仍禁用。三组屏幕物理像素的原浮窗均为 `[1250, 845, 416, 81]`，按钮为 `[1396, 857, 248, 57]`。正常完成后源框向上移动 69 像素，两组停止后移动 88 像素。焦点仍在源框时，Tab 重开浮窗、贴回源框下方并聚焦启用的按钮，后续命令才实际解锁。把鼠标移入或点到原禁用按钮没有启用或解锁它。KUMA 独立复测了回复仍在生成时的 Tab。焦点保留在同一源框，原位置不变，重新打开的浮窗仍显示禁用按钮。

KUMA 留存于 `artifacts/ai-form-unlock-idle-transition-0629-kuma-20261209/` 的 `unlock-complete-main-window`、`unlock-stop-invoke-main-window` 和 `unlock-stop-pointer-main-window`，以及 `artifacts/ai-form-unlock-tab-while-generating-0629-kuma-20261209/held-tab-main-window/`。三种终态都核对了点回源框、解锁、重开与两份原提交。停止按钮的物理指针按下和松开尚缺实测。隔离桌面只完成了原生鼠标消息与辅助功能调用。

Mac 构建 233 `07218ebc` 在回复结束后直接启用可见按钮。构建 234 保留原浮窗坐标与禁用状态。按 Tab 时当前源框继续接收按键，浮窗状态按本次操作重新取得。回复期间焦点停在源框，结束后可将逻辑焦点交给重新启用的按钮。正常完成与停止回归都经过原生键盘事件，确认只有乙题解锁，甲乙历史、乙题原空值及新的未发送草稿都保存。原型复测了生成中按 Tab、回复结束后的被动状态、重新定位与解锁。

Apple M6、macOS 27.2.1，876 × 727 点 AppKit 窗口，两版共用已安装的同一桥接及本地回环。两对预热后交错测七对。初测有约 95 ms 的状态轮询档位，复测改用 10 ms 间隔。点击发送至回环扣住响应的配对耗时中位差为 +24.486 ms，范围 −8.597 至 +35.701 ms。此阶段还没有打开浮窗，包含进程启动和回环调度。放行应答至画面稳定的配对中位差为 +8.675 ms，范围 −59.331 至 +84.113 ms，包含两版共有的 120 ms 等待。Tab 重新激活及读回存档的配对中位差为 +2.729 ms，实际解锁及读回的配对中位差为 +0.713 ms。生成中、答复稳定及解锁后净在用堆的配对中位差分别为 −656、−5,776 和 −1,968 B，各阶段的差值范围跨过零。两版主窗口都保留 27 个可见控件，复用一个浮窗及其按钮。 [AppKit 逐对样本](appkit-paired.json)

Chromium 151.0.7922.34，1000 × 800。两对预热、七对交错，模拟结束回复的同步耗时中位数均为 0.1 ms，含两帧的配对中位差为 −0.1 ms。窗口位置和可见按钮数均相同，旧版自动启用与新版等待再次 Tab 的差异每对均出现。采样分配包含后续实际解锁，配对中位差为 +19,576 B，范围 −17,632 至 +89,920 B。新版在用户再次按 Tab 时才测量和定位可见提示，采样差值包含这次布局和后续共用的解锁、存储。 [原型逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --unlock-transition
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --unlock-transition --discussion-stop
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
```
