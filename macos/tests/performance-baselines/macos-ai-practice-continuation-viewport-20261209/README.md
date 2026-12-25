# AI 同轮续答期间的阅读视口

Windows 0.6.29 的同轮续答把事件写入响应缓冲，只有状态更新会刷新原轮页脚。保存完整续答后，阅读区才收到原轮新增的正文及过程记录。KUMA 先前验证了长首轮已经滚动时的确认、焦点交接及轮内状态。交错夹具在确认后滚到第 2 轮，再让第 1 轮收到 28 段正文并在最后保存。 [Windows 实现](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/src/TeXeed.App/Controls/AiPanel.TurnInput.cs#L95) · [KUMA 先前事件记录](../macos-ai-practice-confirmation-focus-20261209/windows.json)

KUMA 在 192 DPI 隔离桌面的 WPF 原生主窗口重复此夹具两次。收到片段到等待 160 ms，第 2 轮第 18 段的同一正文行保持在屏幕 y796 像素。实际滚轮将它挪到 y732。保存完成后，该行移至 y280，向上跳 226 DIP，520 ms 后读数相同。最上方可见正文从第 12 段变成第 18 段。两次结果一致，焦点仍在主窗口，草稿和第 2 轮内容都保留。Mac 构建 224 收到片段时也保持位置，保存前后的读数均为 205.575 点。Mac 与原型按项目的阅读视口规则保留滚轮到达的文字位置。这一场景的 Windows 与 Mac 滚轮步长不同，各自用最后一次滚轮之后的坐标作基准。 [实测阶段和坐标](kuma-0629.json)

AppKit 通过合成滚轮事件将第 2 轮第 18 段带入视口。回环服务发送长正文片段后保持连接，读区再接收一次 38 点滚轮输入。服务完成后从实际排版行框读取该段位置，核对主窗口焦点、原轮 ID、两轮原有顺序及独立主编辑草稿。最终正文已就绪后继续观察 160 ms，检查排队布局期间的位置。前台 876 点窗口和离屏 479、300 点分栏的原段落位置都保持在第二次滚轮后的坐标。

Mac 有横跨整个阅读区的惰性 TextKit 文档。新正文增长时，布局可能刚算到目标轮次的题面。补到目标视口底部后才按原轮次相对位置滚动，避免以暂时的较短文档高度限制偏移。

Apple M6、macOS 27.2.1，优化 AppKit 探针使用相同桥接和 876 × 727 点夹具，构建 220 `fbf3cdd5` 与候选各预热两次，再交错记录七对。构建 220 在收到片段时将段落向下挪动 1,605.125 点，完整答复替换临时内容时又向上挪动 490.500 点。构建 221 两次均保持段落位置，两版均持续保有主窗口焦点。最终视口内的交互控件均为 0。 [AppKit 配对样本](appkit-pairs.json)

收到片段并等待 160 ms 后，耗时配对中位差 −1.316 ms，净在用堆差 −19,904 B。释放完整答复到显示的配对中位差 +13.781 ms，包含延迟布局后的差 +14.029 ms（−56.478 至 +74.017 ms），净在用堆差 +237,216 B（+221,200 至 +245,104 B）。此阶段的采样从片段传输以后开始。旧版在结束时丢弃已排版的临时内容，且最后停在前一轮。新版继续布局后续轮次的实际视口，结束时保留不同范围的行片段，净数无法单独归因于某个控件。开发期间核对出原轮页脚和已保存正文曾分别重建文档，最终合并成一次；优化前同项耗时配对中位差 +70.715 ms。 [合并前的 AppKit 配对样本](appkit-two-layouts.json)

Chromium 151.0.7922.34，876 × 727，合成的两轮会话、长回复和滚轮事件，构建 220 `fbf3cdd5` 与候选交错跑七对，另有两对预热。浏览器用第一轮还没有回答正文的夹具测量两版完整渲染。旧版后来段落移动 1,073.719 像素，候选因滚动取整移动 −0.281 像素。原视口保留时可见交互控件为 0，旧版移到第 1 轮页脚时为 1。同步重建 DOM 的配对中位差 −0.2 ms，经 Playwright 可见性轮询及随后两帧的差为 −1.1 ms。V8 采样分配的配对中位差 +29,608 B，范围 −100,572 至 +163,804 B，测量窗口包括答复定时器等待和观察。原型交互回归另覆盖已有正文渲染缓存，新增的续答在保存后出现。 [Chromium 配对样本](browser-pairs.json)

```sh
base="artifacts/practice-continuation-b220"
mkdir -p "$base"
git archive fbf3cdd5 src/TeXeed.Mac/Sources/TeXeedMac prototypes/ai-chat-v02 | tar -x -C "$base"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py \
  --focus-order --continue-reading \
  --baseline-sources "$base/src/TeXeed.Mac/Sources/TeXeedMac" \
  --measure-output artifacts/practice-continuation-appkit.json
node tests/performance-baselines/macos-ai-practice-continuation-viewport-20261209/browser-measure.cjs \
  "$base/prototypes/ai-chat-v02/index.html" prototypes/ai-chat-v02/index.html artifacts/practice-continuation-chromium.json
```
