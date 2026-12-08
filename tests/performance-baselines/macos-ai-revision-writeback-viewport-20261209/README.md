# AI 改稿写回期间的后续轮次阅读

Windows 0.6.29 的改稿在保存后刷新被替换的轮次，未变更的轮次复用其呈现对象。先前的 KUMA 组合复测覆盖了改稿审批、拒绝、同意、焦点交还和版本历史；本页的连续滚动场景没有新的 KUMA 动态读数。 [Windows 写回及刷新实现](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/src/TeXeed.App/Controls/AiPanel.Revisions.cs#L228) · [KUMA 审批与历史](../macos-ai-revision-approval-20261207/)

AppKit 在隔离的 970 × 710 点窗口中使用实际桥接和本机回环服务。第 1 轮改稿增加 22 段，第 2 轮连带改稿增加 16 段。两次都在释放回复前把第 3 轮第 18 段滚入视口并选中，用实际行框检查到达位置。两次写回均在原轮增加版本，独立第 3 轮和已有分支快照保持。完成状态和正文在同一次阅读区刷新中应用，必要时补齐目标视口的 TextKit 布局。

Apple M6、macOS 27.2.1，构建 221 `5871ca7a` 与候选共用桥接，预热两对再交错记录七对。旧版在原轮、连带轮写回后，目标段落分别下移 838.902 和 610 点。候选位移为 −0.098 和 0 点。新旧两版的原生选区与阅读控件焦点均保持，目标区域的可见交互控件均为 0。 [AppKit 七对样本](appkit-pairs.json)

| 配对中位差 | 原轮写回 | 连带轮写回 |
| --- | ---: | ---: |
| 回复释放到正文就绪 | −17.149 ms | −8.800 ms |
| 含 160 ms 后续布局观察 | −15.669 ms | −0.794 ms |
| 净在用堆 | −745,200 B | −1,385,744 B |

两阶段的时间和净堆范围均跨零，计入桥接写回、轮询和 TextKit 布局。完整改稿结束后再等 520 ms 的净在用堆配对中位差 −233,344 B。

Chromium 151.0.7922.34 在 970 × 790 的夹具中，以较早轮次的长段落替换模拟批准，预热两对后交错采七对。旧版让后续段落下移 450 像素并丢失正文焦点与选区；候选位移为 0，并保留两者。同步批准到返回的配对中位差 +1.2 ms，至后续两帧的差 −0.3 ms，可见控件两版均为 0。V8 采样配对差 −10,464 B（−31,476 至 +26,232 B）。 [Chromium 七对样本](browser-pairs.json)

```sh
base="artifacts/revision-writeback-b221"
mkdir -p "$base"
git archive 5871ca7a src/TeXeed.Mac/Sources/TeXeedMac prototypes/ai-chat-v02 | tar -x -C "$base"
bridge="artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
resources="artifacts/macos/TeXeed.app/Contents/Resources"
runner="tests/TeXeed.Mac.Tests/ai_related_revision_native/run.py"
python3 "$runner" --build-only --resources "$resources" --source-root "$base" --output "$base/appkit"
python3 "$runner" --bridge "$bridge" --resources "$resources" --baseline-bridge "$bridge" \
  --baseline-binary "$(find "$base/appkit" -name TeXeedRevisionProbe -type f)" \
  --paired-phase viewport --output artifacts/revision-writeback-appkit
node tests/performance-baselines/macos-ai-revision-writeback-viewport-20261209/browser-measure.cjs \
  "$base/prototypes/ai-chat-v02/index.html" prototypes/ai-chat-v02/index.html artifacts/revision-writeback-chromium.json
```
