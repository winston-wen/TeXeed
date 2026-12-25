# 等待作答和重试

macOS 0.6.42 build 323 对照 f06e60f0。Windows 参照 KUMA 上 192 DPI 的主窗口，重试键位按 0.6.42 的 1e06b5a5 核对。等待状态从 x=56 开始，文字宽 91，间隔 7，灯直径 13。确认和结束按钮分别为 95×28 和 80×28，左右各含 1 点边框和 9 点内边距。下表按阅读区宽度列出按钮左上角相对页脚的位置，单位为 DIP。

|宽度|确认|结束|
|---|---|---|
|≥376|175, 0|278, 0|
|288–375|175, 0|64, 28|
|265–287|64, 26.5|167, 26.5|
|250–264|64, 26.5|64, 54.5|

## 复测

在仓库根目录运行，原型使用 Playwright Chromium。原生探针使用优化构建。先预热，再交替执行七对，比较同一台 Mac 上的相同操作。首次留存该场景，以前一版为基准。

```sh
python3 tests/TeXeed.Mac.Tests/ai_live_status_native/run.py --decision --output artifacts/waiting --baseline f06e60f0 --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_live_status_native/run.py --retry --output artifacts/retry
mkdir -p artifacts/waiting-old
git archive f06e60f0:prototypes/ai-chat-v02 | tar -x -C artifacts/waiting-old
node tests/performance-baselines/macos-ai-waiting-actions-20261214/bench.cjs artifacts/waiting-old
```

geometry.json 与 retry.json 记录布局、颜色和按键，paired.json 保存原生配对数据。browser.json 每行依次为总耗时、任务耗时、回收前后 JS 堆变化、可见交互控件数及逐宽度的状态行高、结束按钮横坐标和焦点保持情况。原型每档等待两帧。堆数据是净变化，不代表累计分配。

|中位数|322|323|配对差中位数|
|---|---:|---:|---:|
|原生 15 档同步布局 ms|4.040|3.717|−0.044|
|原生含等待 ms|1027.505|1020.229|+0.891|
|原生布局堆 B|36688|51120|+13856|
|原生可见视图|6|7|+1|
|按键含采样和等待 ms|691.422|87.167|−602.968|
|按键堆 B|65856|66112|−8096|
|原型总耗时 ms|325.852|307.926|−23.988|
|原型任务 ms|112.797|110.475|+0.631|
|原型回收前堆 B|946496|972812|+26436|
|原型回收后堆 B|596044|592504|−2948|
|原型可见控件|16|16|0|

原生多一个可见状态灯。布局净堆配对差为 −5968 至 +56352 B，包含灯的显示与布局，无法从净值单独分离动画开销。按键阶段包含等待、取色和旧按钮模拟点击的延时，不能据此推算真实按键延迟。原型新增灯的对齐测量，回收前堆增长在七对中均出现，回收后未见持续增长。各宽度均保留结束按钮焦点。
