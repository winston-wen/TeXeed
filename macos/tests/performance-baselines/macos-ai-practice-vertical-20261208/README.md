# 多行练习前后的段距

KUMA 用 Windows 0.6.23 正式版真实主窗口，在 780 × 700 DIP 的 AI 面板中将阅读区和表格滚到起点，记录容器、文字框和实际字形。Mac 以同一内容打开 AppKit 会话，读取 TextKit 行框和原生控件，并捕获屏幕布局。两端下表以面板左上角为原点。 [KUMA 逐层坐标](kuma.json) · [Mac 构建 182 和 183 坐标](native-layout.json)

| 读数 | KUMA | Mac 182 | Mac 183 |
| --- | ---: | ---: | ---: |
| 发送时间行顶边 | 70.690 | 75.625 | 75.625 |
| 前置单行框顶边 | 116.190 | 119.125 | 119.125 |
| 练习表格外框顶边 | 162.690 | 161.625 | 161.625 |
| 多行框外框顶边 | 298.187 | 297.125 | 297.125 |
| 多行框外框底边 | 381.187 | 380.125 | 380.125 |
| 外框底边和下段行框之间的段距 | 10 | 28.125 | 10 |
| 答复时间行顶边 | 419.313 | 436.375 | 418.250 |

源码空行仍在选区与复制的文档模型中，多行框按普通段落衔接。KUMA 的正文文字框顶边比该行排版起点再低 3.727 DIP，外框至文字框顶边实际为 13.727 DIP。Mac 用行框记录段距，练习框的内文字、行号栏、滚动视口和高度沿用各自的容器。

夹具的用户问题是「用键盘检查练习顺序」，模型提示词另存为「测试」。KUMA 与 183 的阅读区显示前者。原生回归还读取了保存数据，确认两个字段保留原值。

剩余位置差可以从 WPF 的层级分开核对。问题面板的底边距是 −5 DIP，回答正文另有 2 DIP 的上边距；前置输入到表格顶边的有效间隔为 10 DIP，表格本身的上边距为 6 DIP。Mac 修好多行段距后，答复时间在零滚动处早 1.063 点。先将两端前置输入框定位到视口顶边下 60 点再比较时，答复时间仍早约 3.79 点。

## 复测

```sh
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --full-practice-panel --practice-focus normal --practice-layout
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
node prototypes/ai-chat-v02/practice-paragraph-gap-perf.cjs \
  /absolute/path/to/f10d5859/prototypes/ai-chat-v02/branching.html \
  "$PWD/prototypes/ai-chat-v02/branching.html" artifacts/practice-gap-pairs.json
```

原生用相同键序、每键等待 60 ms，预热一对并交错测七对。同步派发配对中位差 −0.53 ms，含延迟布局的整段 −7.90 ms，净在用堆 −78,768 B，可见视图同为 37、控件同为 9。浏览器走四个多行稿高度，原型按两帧稳定时间计的配对中位差 −0.30 ms，V8 采样分配 +8,640 B，两项范围均跨零。三行外框同为 83 点，可见控件同为 13。 [原生逐对样本](native-paired.json) · [浏览器逐对样本](browser-paired.json)
