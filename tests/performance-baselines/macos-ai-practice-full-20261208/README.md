# 完整 AI 面板的练习键盘焦点

KUMA 用 Windows 0.6.23 正式版真实主窗口测量，AI 面板为 780 × 700 DIP。原生键盘回放覆盖两种状态提示及普通、远端、锁定三种练习。坐标以面板左上角为原点，独立弹窗从 192 DPI 的屏幕坐标换算。 [KUMA 数据](kuma.json)

普通路径按控件实际顶边遍历同一轮的练习。第一个单选项按左键后，焦点、勾选和阅读位置保持原状。Tab 从最后一项到本轮答复时间后，依次走过下一轮的问题、发送时间、外层回答、答复时间和主输入框。构建 181 在下一轮问题与发送时间之间反复，182 按相同键序走完。下一轮答复时间完整占 43.5 点，键盘目标的矩形覆盖分隔线，原生继续复用同一个可访问目标。

远端表格从前置输入按 Tab 后贴齐阅读底边，反向回到前置输入时贴齐顶边。无提示时，Mac 和 KUMA 的表内框均为 `[209, 542.5, 120, 36.5]`。有提示时，Mac Y=524.00，KUMA Y=523.87。Mac 探针的顶端行框仍报告第 23 段，KUMA 的实拍画面从第 24 段开始。Mac 还需核对第 23 段是否有实际可见字形，以及两端长正文的累计行距。

锁定表格输入框获焦时显示辅助窗。Tab 进入解锁按钮，Esc 关闭并返回原输入框。两端弹窗与按钮的矩形分别为 `[209, 196, 208, 40.5]` 和 `[282, 202, 124, 28.5]`。Mac 使用可见边框做对照，原生透明窗口的外框可能更高。 [Mac 六场景读数](native-layout.json)

普通路径先将前置输入放在视口顶边下 60 点，再测完整焦点序列。第一轮后续控件的绝对位置还需逐段复测，例如表内输入框 Y=196.00 对 KUMA 199.787，答复时间 Y=416.75 对 KUMA 402.413。Mac 探针中的多行焦点矩形取最内层文本控件，比较外框及行号须使用对应容器坐标。

构建 204 对照 KUMA 的 Windows 0.6.29 复测三个键盘路径，按实际字形区分首行框和首个可见段，并将首个独占单行框后的正文段距调整为 10 点。 [构建 204 的裁剪、段距和焦点](../macos-ai-practice-leading-gap-20261209/)

## 复测

```sh
driver=tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
for scenario in normal distant locked; do
  python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-focus "$scenario"
  python3 "$driver" --bridge "$bridge" --full-practice-panel --practice-status --practice-focus "$scenario"
done
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
node prototypes/ai-chat-v02/practice-turn-focus-perf.cjs \
  /path/to/a5824acb/prototypes/ai-chat-v02/branching.html \
  prototypes/ai-chat-v02/branching.html artifacts/practice-turn-focus.json
```

原生探针和 Chromium 159 均预热一对并交错测量七对。原生每键等待 60 ms，同时记录实际焦点、视口及控件边界。同步派发配对中位差 +2.38 ms，含延迟布局的整段 −2.57 ms，净在用堆 +84,160 B，末次可见视图和控件数一致。新版确实滚入并布局了下一轮，现有采样未将这部分分配从总变化中单列。浏览器只回放跨轮的五个 Tab，最后等待两帧。稳定时间配对中位差 −0.83 ms，V8 采样分配 −23,416 B，滚至新位置后多看到 2 个既有控件。 [原生配对](native-paired.json) · [浏览器配对](browser-paired.json)
