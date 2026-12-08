# AI 会话关系图

KUMA 的 Windows 0.6.29 主窗口在 192 DPI 下测了 620 和 330 DIP 两档栏宽。标题和说明随栏宽伸展，各离左右边缘 20 DIP。四个节点保留 260 × 54 DIP，纵向步长 78 DIP。330 DIP 栏的视口底部留出 12 DIP 横轨，横向滚动范围是 138 DIP。节点图框、标题与字形基线分别记录。 [KUMA 实测](kuma.json) · [共同夹具](../../performance-fixtures/ai-conversation-graph.json)

Mac 在相同栏宽测到相同的标题、说明和节点图框。关系栏可用高度为 695 点，KUMA 为 727 DIP。扣除栏高差后，横轨与各自底边齐平，AppKit 裁剪视口上边对齐到 58.50 点，KUMA 为 58.57 DIP。原生视图输出的矢量样本中，六处标题起点及基线与 KUMA 相差不到 0.005 点。标题和说明取用户字体目录中的 Microsoft YaHei UI，节点为 Microsoft YaHei。深浅主题的文字、背景、填充、普通框与焦点框颜色通过核对，各样本零图片对象。 [原生前后读数](appkit-geometry.json) · [矢量数据](appkit-vector.json)

窄栏单击长标题的可见部分只选中节点。依次按 ↑、↓、↓ 后，横向偏移为 22、64、106 点，点击横轨的右端可到 138 点。Return 打开孙会话并将焦点交给项目窗口。切回原关系标签后，焦点在标签按钮，选中节点与 106 点偏移保持。移入节点时手形指针和完整标题提示内容已校对，KUMA 的定向输入未复现实际提示浮窗的打开时机。原型也核对了两档宽度、横轨高度、保存的横向位置及返回焦点。 [Chromium 几何](chromium-geometry.json)

关系图和 PDF 的分栏重开、历史改名及双击打开使用 `--workspace-only`。继续到独立的「↑ 上游会话」流程时，构建 194 和 195 在此窄栏的实际读数相同，来源首字符框顶为 1149.125 点，视口纵向原点为 904 点、高 508.5 点。字符框顶比稳定后的视口中线高 9.125 点。完整探针继续检查中线，等待 KUMA 同夹具复测。

原生在同一 1280 × 795 点窗口夹具反复从会话按钮打开关系标签，构建 194、195、195、194 分进程各先热身两次，再各测七次。同步打开的配对中位差为 −0.020 ms，500 ms 时净在用堆 +4,232 B（−23,600 至 +24,528 B）。可见视图 108 → 105，可见控件同为 31，仍只保留一个图。固定标题直接按各自行框布局，节点与选框复用同一画布。净在用堆含 Core Text 字体、标题布局和 AppKit 缓存，样本无法拆分各项成本。Chromium 七对在相同四节点对话中测首次进入，含两帧稳定时间配对中位差 +0.3 ms，V8 采样量 +27,340 B（−74,428 至 +155,568 B），可见按钮同为 4。原型节点内部各有一个负责截断的标题元素，每个关系标签对应一份选择及视口位置。 [AppKit 性能](appkit-performance.json) · [Chromium 性能](chromium-performance.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_relations_native/run.py --bridge "$bridge" --verify-geometry
python3 tests/TeXeed.Mac.Tests/ai_relations_native/run.py --bridge "$bridge" --workspace-only
python3 tests/TeXeed.Mac.Tests/ai_relations_native/run.py --bridge "$bridge" --measure
python3 tests/TeXeed.Mac.Tests/ai_answer_image_native/run.py --bridge "$bridge" --preview-only
node --test prototypes/ai-chat-v02/{branch-navigation,branching-references,reading-rail}-browser.test.cjs

mkdir -p artifacts/relations-before
git archive 32835a40 src/TeXeed.Mac/Sources/TeXeedMac prototypes/ai-chat-v02 | tar -x -C artifacts/relations-before
python3 tests/TeXeed.Mac.Tests/ai_relations_native/run.py --bridge "$bridge" --measure \
  --sources artifacts/relations-before/src/TeXeed.Mac/Sources/TeXeedMac
node prototypes/ai-chat-v02/relation-graph-performance.cjs \
  artifacts/relations-before/prototypes/ai-chat-v02/index.html artifacts/relations-browser-performance.json
```
