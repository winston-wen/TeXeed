# 阅读区中键自动滚动

Windows 原版为 0.6.20（2235abb）。Mac 对照为构建 30（83f7601）。PDF 使用相同的 60 页原档，SHA-256 为 `58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337`，与裁边专项共用。PDF 手动 350%，定位第 20 页，520 × 640 的视口在中心触发中键。移开 8 单位仍停在原处，向右下及左上各移 100 单位，回到中心再按中键。独立步骤复测 12 单位死区、13 单位起动、拖动后松手、滚轮、Esc 和在窗口角落显示标记。

Mac 在同一台机器以相同文件和 AppKit 探针交错跑七对，每版额外预热一次。起动同步耗时从提交 AppKit 鼠标事件到回到调用处。整段耗时包含驻留时间，净在用堆包含 PDFKit 布局和缓存。可见控件以 NSControl 统计。中键指示是临时绘制的一个视图。

- [共用夹具](windows-2235abb-fixture.json) · [Windows 原生输入与捕获](windows-2235abb-events.json) · [Windows 同一版心的双轴专项](windows-2235abb-matched-diagonal.json) · [Windows 同一版心的范围](windows-2235abb-matched-extent.json)
- [Mac PDF 原生七组样本](pdf-native.json) · [Mac PDF 原生复测入口](../../TeXeed.Mac.Tests/pdf_context_native/run.py)

## AI 阅读区

使用共用夹具的 30 轮对话、未发送草稿和第 12 轮的宽表格变体。Mac 从 2519.423 点开始，实际视口为 850 × 529 点。复测向下、反向和回到死区时同一段正文的位置。另覆盖可编辑表单、链接、主编辑框、切换会话、隐藏栏位、窗口失去焦点和生成跟随。原生滚轮滚动保留中键指示。离屏窗口中的轮事件先经过 AppKit 的事件监视器，缺少 WindowServer 命中目标时再交给阅读控件。

```sh
python3 tests/TeXeed.Mac.Tests/ai_reader_autoscroll_native/run.py \
  --before 83f7601 --pairs 7 \
  --fixture tests/performance-baselines/macos-reader-autoscroll-20261205/windows-2235abb-fixture.json \
  --bridge /绝对路径/TeXeed.Mac.Bridge --output artifacts/macos-ai-reader-autoscroll
```

两版在同一台 Apple M6、macOS 27.2.1 机器使用优化版 AppKit 编译，交错采样七对，另预热一对。分别记录创建指示与完成滚动后的在用堆。后者含文字布局、视口刷新和系统缓存。视图数量按实际可见的 AppKit 视图统计。Chromium 原型复测真实鼠标、普通滚轮、12／13 单位阈值、按键退出和草稿焦点。

首次显示指示的耗时中位数 0.105→0.949 ms，配对净在用堆增加 13,680 B。活动时可见视图 68→69，退出后均为 68。在每次 240 ms 的测量窗口内，偏离 13 点移动 0.966 点，偏离 ±100 点分别移动 +84.741、−85.558 点。七次实测中同段正文的屏幕位移与阅读偏移一致。完成整段动作后的净在用堆配对增加 1,445,840 B，范围 −337,952 至 +1,473,280 B。旧版的同一组中键动作没有移动正文，因此这部分样本同时含新版本随视口移动的文字布局和缓存。

- [Mac AI 原生七组样本](ai-native.json) · [Chromium 原型复测](../../../prototypes/ai-chat-v02/reader-autoscroll-browser.test.cjs)
