# AI 非末轮练习确认的焦点交接

KUMA 用 TeXeed 0.6.29 的原生 WPF 窗口，在已滚动的阅读区确认第 1 轮，期间第 2 轮已完成。确认按钮获得键盘焦点，原轮显示「等待 AI 响应」时焦点一度落在页脚，随后回到主窗口。整个过程由主窗口持有系统焦点。原轮页脚和选项的屏幕位置、阅读偏移均保持。原轮重试也依次经过重试按钮、页脚和主窗口。 [KUMA 事件和坐标](windows.json)

Mac 确认后等待桥接保存已确认答案。原轮收到接受事件才替换页脚内容、绘制进度灯并经页脚交还焦点。页脚只在交接时可程序聚焦，普通 Tab 次序照常。准备阶段保留刚按下的确认按钮焦点，同时阻止重复确认。连接错误时仍可在原处调整设置或改答。原型在可靠保存后沿用相同的确认和重试交接次序。

Mac 同样在第 2 轮完成后确认第 1 轮。滚动夹具含 11 段前导文字、TextKit 练习表、单选及复选。KUMA 的长读区样本使用单选题，比较焦点次序及各自的视口稳定性。与 KUMA 相同的短夹具另核对过绝对位置，构建 219 的页脚顶加保存的 8 点滚动偏移为 301.150 点，KUMA 为 301.213 DIP。

最终的 Mac 前台测量中，确认及重试均经原轮页脚回到主窗口，原轮显示一盏进度灯，读区纵向偏移保持 471.025 点。479 和 300 点栏宽另通过主动中止、重试、重开和键盘遍历。

Apple M6、macOS 27.2.1，对照构建 219 `945f48cc`，同一桥接与滚动夹具预热两对、交错采七对。同步派发差中位数 −0.011 ms，至等待状态及延迟布局结束为 −8.942 ms（−20.533 至 +13.056 ms）。净在用堆中位差 +56,032 B（−105,840 至 +129,264 B），包含桥接接受事件、状态布局和 AppKit 焦点交接。准备确认复用已布局的页脚。两版各有 5 个可见阅读控件和 1 盏进度灯，阅读偏移均不变。 [AppKit 配对样本](appkit-paired.json)

Chromium 在 479 × 795 像素的同一夹具中，从确认到中止交错复测七对。中止后两帧的配对中位差为 −2.3 ms，含确认、焦点转交和中止的主线程任务时间差为 +1.547 ms（+0.353 至 +3.126 ms）。V8 采样分配差为 −8,372 B；重试控件、页脚高度、已确认的选择和草稿均保持。 [Chromium 配对样本](chromium-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_practice_native/run.py
TEXEED_PRACTICE_FOREGROUND=1 python3 "$probe" "$bridge" --focus-order --connection-binding --record-retry
python3 "$probe" "$bridge" --focus-order --baseline-sources /path/to/b219/src/TeXeed.Mac/Sources/TeXeedMac --measure-output artifacts/practice-focus.json
node prototypes/ai-chat-v02/turn-decision-browser.cjs
```
