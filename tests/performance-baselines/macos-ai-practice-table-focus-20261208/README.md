# 宽练习表的键盘焦点与行内控件

## 当前窗口与旧记录

Windows 0.6.29 在 KUMA 原生主窗口使用 780 × 700 DIP 的同一份宽表练习。表格总宽为 1131.56 DIP，末格右留 9 DIP，横向裁剪宽 667 DIP。由附件按 Tab 到最远字段时，最终偏移为 455.56 DIP，字段在裁剪口的 X 为 547，宽 120 DIP。Mac 的偏移为 455.563 点。KUMA 复跑 0.6.23 的八列宽度相同，旧裁剪口仅宽 645 DIP，偏移为 477.56 DIP。差值对应 Windows 0.6.27 去掉的 22 DIP 右侧留白。 [KUMA 坐标和版本](kuma.json) · [两版的滚动条布局](../macos-ai-reader-edge-20261208/)

表内字段所在段落沿用正文练习的行高度量。AppKit 的选择框在构建 199 中比同一行的文本框低 1.3 点，构建 200 为 0.5 点，与 KUMA 一致。表高、八列边界、附件和作答框外框保持同一组布局值。已经归档的 645 DIP 混合表格及判题夹具在 Mac 以 758 点面板复测，保有与原 KUMA 样本相同的表格可用宽度。 [AppKit 坐标及两版快照](appkit-layout.json)

## 按键与渲染顺序

从附件到同表最远字段，KUMA 在起始偏移 100、200、350、429.56 和 455.56 DIP 均先记录焦点进入字段，随后观察到表格左端渲染帧，最后再定位到 455.56 DIP。按键前目标完整可见时顺序相同。逆向从 200 DIP 回附件后留在左端。外层纵向位置不动。

AppKit 探针分别采样回调中的新焦点、按键分发完成的左端位置及延迟布局后的字段位置。它覆盖这五个起点和一次反向切换。在回到左端后手动移动横轨时，旧的延迟定位取消。原生视图使用屏幕刷新回调推进定位。探针在屏幕外运行时由同一个定位任务按时收尾。原型同步测了窄栏中的 Tab、左端位置和字段稳定在右缘，混排的单行框仍宽 120 px。

原生前台探针通过 ScreenCaptureKit 从 120 Hz 实体屏采集测试窗口。五个起点均先显示左端，再显示偏移 455.563 点的远端字段。左端各出现一至两个采集帧。 [实体屏采集数据](appkit-display.json)

## 性能

构建 199 与 200 在同一台 Mac 的完整 780 × 700 点面板交错测七对。相同的原生键序包含横向裁切、跨轮焦点和每键 60 ms 的延迟布局采样。同步派发的配对中位差为 −1.364 ms，含等待的整段为 +2.325 ms，净在用堆为 +15,344 B，三项分布都跨零。两版末次均有 9 个可见控件和 37 个可见视图。 [AppKit 逐对读数](appkit-paired.json)

Chromium 151 在 560 × 800 px 面板，从同一表格横向偏移 25 px 按 Tab，稳定后均有 3 个可见字段。七对的主线程配对中位差 +0.123 ms，两帧后 −0.800 ms，V8 分配采样 +4,400 B，范围为 −8,660 至 +13,228 B。 [Chromium 逐对读数](chromium-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
driver=tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py
python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus normal --practice-table-tabs
python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus normal --practice-table-tabs --practice-table-display
python3 "$driver" --bridge "$bridge" --mixed-geometry
python3 "$driver" --bridge "$bridge" --mixed-grading
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue}-browser.test.cjs
```
