# 过程记录的键盘焦点

Windows 0.6.24 在 KUMA 已安装的 WPF 主窗口上测试，面板为 780 × 700 DIP，192 DPI。AppKit 构建 187 复测 780 与 430 点及深浅主题。两端夹具均有三条折叠过程记录，展开时分别显示时间、两行详情和 24 行详情。

从提问区按 Tab，焦点依次经过发送时间、三条过程标题、回答和答复时间。Shift+Tab 原路返回，外层视口保持原位。Enter 按下时切换标题的展开状态，焦点仍在标题。Space 或 Esc 均保留状态。展开后在有代码详情的标题按 Tab，进入只读文本区。连续 Tab、Shift+Tab 和 Esc 保持文本区焦点，两轴滚动条均不进入键盘焦点顺序。首次进入长详情时横向偏移为 8 点，两行详情保持为 0。

深色标题焦点线采用 `#FFF1F3`。KUMA 三条焦点框为 `[56, 97, 78, 26.5]`、`[56, 123.5, 78, 26.5]` 和 `[56, 150, 78, 26.5]`。AppKit 四组的焦点容器顶部比 KUMA 的像素换算多 0.125 点，宽高相同。 [焦点、边界与视口读数](focus.json)

## 复测

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_process_records_native/run.py \
  --bridge "$bridge" --activity-layout 780-dark --activity-keyboard
node prototypes/ai-chat-v02/activity-records-browser.test.cjs
```

用 `--record-keyboard` 记录六次连续 Tab 的耗时、分配器净在用堆、可见视图数和焦点路径。可加 `--sources` 指定旧版源码并用 `--binary` 复用探针。两版使用同一桥接程序、780 点深色面板和相同本地夹具；每版先预热，再交替顺序测七对。等待 80 毫秒及布局回读计入稳定耗时。 [AppKit 成对样本](native-paired.json)

相对构建 186，构建 187 的配对中位差为同步派发 +0.12 ms、界面稳定 −2.56 ms、净在用堆 +18,576 B。七对的堆差均为正，范围 +2,144 至 +56,512 B。可见视图均为 66。相同六键在旧版到达下一轮回答，在新版按原版顺序到达本轮答复时间。新增标题复用同一个焦点视图，并读取对应 TextKit 行框绘制点线。总堆差尚未拆分到各次焦点框布局。 [逐对读数](native-paired.json)

Chromium 使用相同夹具，从两行详情标题执行 Space、Enter、Space，再在可见详情上按 Tab、Shift+Tab、Esc。预热一对后交替采七对。派发用时包含等候详情出现，稳定用时再包含两帧。配对中位差为派发 −10.64 ms、稳定 −16.09 ms、V8 采样分配 −26,532 B，可见控件数相同。新版在 Enter 按下时立即挂载详情，末次焦点停在文本区。 [原型逐对读数](browser-paired.json)
