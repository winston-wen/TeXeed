# PDF 方向键与按视口翻页

Windows 原版用同一份三页 TeX 文档实测，普通方向键每次沿对应轴移动 16 DIP。原版 PDF 使用 WPF 物理滚动，翻页步长取当前视口高度，验证窗口中为 640 DIP。左右箭头取消待处理的 SyncTeX 请求，WPF 垂直滚动的人工阅读计数保持原样。 [共用 TeX 文档](../../performance-fixtures/workspace-entry-routing/B.tex) [Windows 原版读数](../macos-pdf-keyboard-reading-20261206/windows-2235abb.json) [WPF 步长与视口实现](https://raw.githubusercontent.com/dotnet/wpf/main/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Controls/Primitives/ScrollContentPresenter.cs)

Mac 用禁止上屏的 AppKit 窗口和实际编译的 PDF。视口高 601／861 点，PDFKit 倍率分别为 1.25／1.8。四个普通方向键在两种条件下均移动 16 个视口点，另一轴的坐标保持。Page Up／Page Down 分别移动 601／861 点，原生 PDFKit 活动页从第 2 页切到第 1／3 页。另用已返回的真实 SyncTeX 结果验证，单独按左箭头保留横向位置，同时保持人工阅读状态和竖向滚动计数。嵌入编辑控件的焦点规则和 Home／End 命令沿用上一轮的复测。 [同键历史对照](baseline-functional.json) [Mac 候选](functional.json)

测试本地构造了常带 `.function`／`.numericPad` 的普通方向键事件，也发送了 AppKit 已翻译为 Page Down 的 Fn+下箭头事件。识别端按事件给出的逻辑键区分两者。另检查左缘停位以及距顶边 23 点时按 Page Up 的实际落点。 [AppKit 键盘标志](https://developer.apple.com/documentation/appkit/nsevent/modifierflags-swift.struct/function)

同一台 Apple M6、macOS 27.2.1 与 `8c5bd12` 交错测七对，每个视口测六个阅读键并等待保存和 60 ms。601／861 点两种视口的同步配对差为 −0.006／−0.577 ms，结束配对差为 −4.16／−8.41 ms，净在用堆为 −45,936／−4,352 B，可见控件均为 36。跟踪闸门与 Fn 检查在测时段外。 [逐次原生样本](native.json) [候选 Home／End 回归](home-end-regression.json)

```sh
python3 tests/TeXeed.Mac.Tests/pdf_keyboard_reading_native/run.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --directions --before 8c5bd12
```
