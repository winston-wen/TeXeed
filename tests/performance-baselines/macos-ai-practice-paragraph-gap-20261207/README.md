# AI 正文独占单行练习的段落距离

macOS 0.6.21 构建 138。沿用 [KUMA 原版的单行练习实测](../macos-ai-practice-text-placement-20261207/kuma-text.json)，Windows 0.6.20（`2235abb6`），深色，192 DPI，合成项目。

原版按 10 DIP 的段后距布局。Mac 将源文的空白分隔留在原位置用于选区、复制和源码映射，但相邻独占单行框的空白行只产生一次视觉段距。TextKit 的居中占位在与相邻正文相接时有 3.95 DIP 的基线差，段距在框的前后作相反补偿。连续两个框共用一个 10 DIP 段距。框自身的大小、普通段落、行内输入、表格及多行输入不随此改动改变。

| 实际正文基线相对框的位置 | Windows | Mac 137 | Mac 138 |
| --- | ---: | ---: | ---: |
| 前一段基线减输入框顶 | −15.95 | −30.125 | −15.95 |
| 后一段基线减输入框底 | +32.177 | +54.25 | +32.175 |

实际构造 876／520／480 DIP 的原生面板，三档基线结果一致；独占框宽继续随回答栏改变。额外夹具在两框前后保留多道换行，框行还有水平空白。两框在 345 DIP 宽的回答栏从同一左边缘铺满，实测框到框距离 10；后一个框仍获得原生编辑焦点并读出已填值。分支原型以 10 px 段距保留既有会话和草稿。

## 同机性能

Apple M6、macOS 27.2.1。构建 137（`553bd8cb`）与构建 138 使用同一练习夹具、IBM Plex Sans 字体、三档窗宽和相同探针，各一对热身后交错七对。量首次放入回答，再量真实聚焦、修改及缩栏；两处同时记录同步时间和 60 ms 后的结果。内存是整个原生进程的净在用堆，不等于累计分配。

| 指标 | 137 中位数 | 138 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 打开放入回答：同步布局 | 19.572 ms | 22.416 ms | +0.632 ms |
| 打开放入回答：含随后布局 | 81.762 ms | 83.544 ms | +0.604 ms |
| 打开放入回答：净在用堆 | 3,649,200 B | 3,644,112 B | −8,352 B |
| 编辑和缩栏：同步布局 | 13.057 ms | 12.827 ms | −0.144 ms |
| 编辑和缩栏：含随后布局 | 74.210 ms | 74.439 ms | +0.011 ms |
| 编辑和缩栏：净在用堆 | 1,635,360 B | 1,702,896 B | +705,488 B |
| 首次／缩栏后可见控件 | 31／32 | 31／33 | 0／+1 |

首次布局配对范围 −0.203～+3.689 ms。编辑和缩栏的净堆配对为 −1,413,056～+2,109,952 B。保留同样模式、但不向 WindowServer 排序测试窗的诊断对照中，缩栏的净堆配对为 −20,608～+37,120 B，中位 +13,136 B；可见控件数仍是 32→33。整窗显示的净堆波动不能归因于单个段距对象。段距处理只在有可见的独占单行框时检查其相邻换行，不增加常驻视图和计时器。参见 [原生测量](native.json)、[不排序窗口的诊断](no-window-order.json)。

Chromium 159.0.8154.6 同一独占单行框聚焦、输入、缩栏并等待两帧，七对同步／结束耗时差为 0.00／−0.10 ms，V8 采样分配中位差 +956 B、可见控件 8→8。[原型测量](browser.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_text_placement_native/run.py --baseline 553bd8cb --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_practice_text_placement_native/run.py --baseline 553bd8cb --pairs 7 --no-window-order
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue,composer-grid,branch-media,turn-revision}-browser.test.cjs

mkdir -p artifacts/practice-gap-before
git archive 553bd8cb prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf | tar -x -C artifacts/practice-gap-before
node prototypes/ai-chat-v02/practice-single-line-performance.cjs \
  artifacts/practice-gap-before/prototypes/ai-chat-v02/branching.html artifacts/practice-gap-browser.json 553bd8cb
```
