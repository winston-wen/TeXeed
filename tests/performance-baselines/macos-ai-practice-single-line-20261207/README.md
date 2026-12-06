# AI 单行练习：字面、编辑视口和反馈列

macOS 0.6.21 构建 136，参照 [KUMA 的 Windows 0.6.20（2235abb6）](../windows-ai-composer-2235abb6/practice-controls.md)。行内字段 120×36.5 DIP；独占一行的字段随回答栏变宽。在 876 DIP 面板中，独占一行的框从 x56 起、宽 741；面板收至 620 DIP 时宽 485。字段为反馈容器的第一列。判题标记出现后，行内框仍宽 120，标记位于框右 5 DIP，反馈容器末尾另留 2 DIP。外层答案仍负责折行，不让标记占用文本框的空间。

文本框边线 1 DIP，边线内横垫 8、竖垫 6。焦点进入时，真实文本编辑视口的局部原点为 (9,7)，高 22.5 DIP；宽 485／741 的字段，编辑视口宽 467／723。拖动分栏时独占行的可见编辑视口随之变化，原编辑器保留焦点及答案。文字为 18 DIP 等距更纱黑体 SC：深色 Light、浅色 Regular。普通绘制及编辑状态都由字体轮廓排版，不用位图。深色合成值 `ordinary 43` 在四倍采样下，两种状态均得到约 (11,11,97.25,17.50) DIP 的可见矩形；KUMA 记录为 (11.044,10.996,97.056,17.244)。AppKit 首字基线约 24.245–24.370 DIP，KUMA 为 24.37。灰印没有作为占位内容写入草稿。锁定仍允许选择，不开放编辑。

验证范围是普通字段内框、独占宽度、实际编辑视口、字形、打分占位与草稿、锁定。不同前置文本的当前行内框 x 不直接比较；表格自适应列宽、相邻正文整体垂直关系及单选、多选、文件控件另行核查。

## 同机配对

Apple M6、macOS 27.2.1。用构建 135（`bc841e1c`）作历史对照，同场景一对热身、七对交错。操作为真实聚焦、改值、锁定、加入评语和收窄面板。同步计时含布局；另等 60 ms 及完成排版校正后计时。AppKit 内存为操作前后净在用堆，不是累计分配。功能捕获另外采含真实编辑器的焦点前后像素，不计入性能配对。

| 指标 | 135 中位数 | 136 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 编辑、局部更新和缩栏同步 | 13.659 ms | 12.697 ms | −1.080 ms |
| 含后续布局 | 75.846 ms | 74.512 ms | −1.623 ms |
| 净在用堆 | 3,274,000 B | 3,217,920 B | −42,384 B |
| 可见原生控件 | 26 | 26 | 0 |

延迟配对差 −4.506～+1.015 ms，净堆 −151,744～+68,624 B；样本跨零。每个窗口只在首次聚焦单行练习框时建立该编辑器，多个字段复用。布局更新只改实际改变的占位宽高。改动不需要额外计时器或逐帧排版。

Chromium 159.0.8154.6 在同一页面夹具聚焦输入并模拟收窄，等两帧，七对同步与含两帧差分别 0.00／0.00 ms；CPU 差 +0.215 ms（−0.221～+0.510），V8 净采样分配差 −8,268 B，可见表单控件 10→10。V8 采样不包括原生排版内存。数据见 [AppKit](native.json) 与 [原型](browser.json)。

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_single_line_native/run.py --baseline bc841e1c --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue,composer-grid,branch-media,turn-revision}-browser.test.cjs

mkdir -p artifacts/practice-single-before
git archive bc841e1c prototypes/ai-chat-v02 | tar -x -C artifacts/practice-single-before
node prototypes/ai-chat-v02/practice-single-line-performance.cjs \
  artifacts/practice-single-before/prototypes/ai-chat-v02/branching.html artifacts/practice-single-browser.json
```
