# 独占单行练习与相邻正文

KUMA 的 Windows 0.6.29 在 780×700 DIP 原生会话栏复测远端练习表。状态提示展开时，按 Tab 后的首个可见字形属于第 24 段。第 23 段还有 0.19 DIP 的文字框进入阅读区，字形全部在裁剪边上方。无提示时，首个可见字形属于第 23 段。两个状态均把聚焦的表内输入框下边贴齐阅读区底边。 [KUMA 读数](kuma.json)

AppKit 用实际绘制和字形范围核对同一位置。构建 203 在有提示时已经显示第 24 段，但首个独占输入框与后文的段距只有 6.05 点。构建 204 移除旧正文字形基线所用的段距补偿，实测间距为 10 点。无提示时纵向偏移为 970.375 点，KUMA 为 970.493 DIP。有提示时为 988.875 点，KUMA 为 989.123 DIP。普通与锁定练习在两种提示状态下复测了按键次序、解锁按钮及 Esc 回焦。 [AppKit 坐标、裁剪边与字形范围](appkit.json)

在正文之间的单行框，前一段基线相对框顶为 −15.948 点，后一段基线相对框底为 +32.177 点，对应 KUMA 的 −15.950／+32.177 DIP。连续两个单行框间距为 10 点，源码空行、可编辑焦点及未发草稿保留。 [原生摆放和逐对样本](appkit-placement-paired.json)

构建 203 与 204 同机热身后交替测七对。远端路径记录 Tab、反向遍历、局部裁切以及每个按键后的布局。同步派发配对中位差 +2.540 ms，含布局的整段 −0.796 ms，净在用堆 +10,976 B，各项范围均跨零。末次可见视图同为 9，可见控件同为 2。另一份单行框夹具测缩栏和改值，稳定时间配对中位差 +1.245 ms，净在用堆 +9,536 B，可见控件均为 33。 [远端键序逐对样本](appkit-focus-paired.json) · [单行框摆放逐对样本](appkit-placement-paired.json)

Chromium 151 同样从独占输入框起排正文，段距从 18 px 改为 10 px。聚焦、改值、缩栏及后续两帧的七对样本，稳定时间配对中位差 −7.4 ms，V8 采样分配 −8,548 B，可见控件数相同。 [Chromium 样本](chromium-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
driver=tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py
python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus distant --practice-ink
python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus distant --practice-ink --practice-status
python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus normal --practice-layout
python3 tests/TeXeed.Mac.Tests/ai_practice_text_placement_native/run.py --baseline 081f36fa --pairs 7
node --test prototypes/ai-chat-v02/{forms,form-viewport,form-unlock-queue}-browser.test.cjs
node prototypes/ai-chat-v02/practice-single-line-performance.cjs /path/to/build203/prototypes/ai-chat-v02/branching.html artifacts/practice-single-line.json 081f36fa .exercise-single-full --leading-prose
```
