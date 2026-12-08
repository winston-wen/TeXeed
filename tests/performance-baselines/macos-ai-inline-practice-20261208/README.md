# AI 阅读区的混排练习

KUMA 用 Windows 0.6.29 的原生主窗口和同一份合成会话测量。试验从阅读区顶端开始，面板高 727 DIP，宽 876 或 479 DIP。记录了正文、单选、单行框、复选、附件和三种行内公式。宽栏的三行混排行高为 23.4、36.5 和 29.4 DIP。窄栏的两条续行均为 23.4 DIP。源码换行的变体中，乙段的单行框独占一行，外框为 763 × 36.5 DIP。源码换行和自动折行的行间距均为 0，正文段间距为 10 DIP。 [KUMA 读数](kuma.json) · [合成回答](../../performance-fixtures/ai-inline-practice.md)

构建 198 的单选混排行及两条续行均为 28.125 点。构建 199 与 KUMA 的对应行框、正文和公式基线及控件外框最大差约 0.07 点。两端窄栏的 Tab 次序同为单选、单行框、复选、附件、答复时间，反向从附件回到阅读正文。宽窄往返保留四个控件、已填答案和独立的主输入草稿。AppKit 将窄栏正文绘入 PDF，页面含字体和路径且无图像 XObject。

既有宽表导航专项在两版均测得 455.563 点。旧 KUMA 夹具的裁剪口宽 645 DIP，偏移为 477.560 DIP；当前 KUMA 的裁剪口宽 667 DIP，偏移为 455.560 DIP。 [宽表主窗口复测](../macos-ai-practice-table-focus-20261208/)

## 性能

AppKit 在宽窄往返时热身两对，交替测量七对。收窄和复宽的同步派发配对中位差为 −0.302 和 −0.114 ms。包含 180 ms 延迟布局等待时，中位差为 −1.940 和 +5.519 ms，两组分布均跨零。收窄后的净在用堆多 2,736 B（+832 至 +10,112 B），复宽多 368 B（−19,760 至 +16,624 B）。新布局为混排段和控件占位保存属性，并在重新折行时就地度量当前行的附件。堆读数包含布局缓存，未单独归因到某种对象。各次都可见 4 个控件。 [AppKit 逐对样本](appkit-resize.json)

Chromium 151 的原型两条选项行从 28.125 缩为 23.406 px。单选顶边下移量相对本行顶为 0.5 px，复选与本行顶对齐。相同九次按键的七对样本中，主线程耗时配对中位差 −0.053 ms，两帧稳定 +0.800 ms，分配采样 −596 B。两版的每次选择结果及可见的 4 个控件一致。 [Chromium 逐对样本](chromium-choices.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
runner=tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py
python3 "$runner" --bridge "$bridge" --inline-practice --capture-practice-layout
python3 "$runner" --bridge "$bridge" --inline-practice --inline-practice-source-breaks
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport}-browser.test.cjs
node prototypes/ai-chat-v02/practice-choice-performance.cjs /path/to/build198/branching.html artifacts/chromium-choices.json 491e6904
```
