# PDF 未发送区域批注原位编号

夹具沿用 Windows `ThemeTests.WriteThemePdf` 的 3 页 600 × 800 点文档。第二份 PDF 末尾加入 ASCII 注释，使图面相同而指纹不同。A 第 1 页原始左上坐标与区域尺寸为 `(75, 90, 100, 50)`，B 为 `(220, 165, 80, 42)`。两条未发送批注为「甲区原稿」「乙区原稿」，主草稿为「保留主草稿」。生成器同时写入一轮历史。

- `a.pdf` SHA-256 为 `116f1e7511acc68a859d7b0e3549fcd5ff9279695f25148d5c00c929f0ca3ece`。
- `b.pdf` SHA-256 为 `bdbe071cfbc54f8f6d4a8d4f3218f625b2a568c445fbb93bbcc35507aa6b4095`。

两端分别打开两个预览，A 从 70% 缩放到 84%，B 保持 70%。连续两次 PageDown 到第 2 页后，A 编号隐藏，B 的位置保持。PageUp 回第 1 页时原区域仍在视口上方，Ctrl+Home 把编号带回。点击 A 的编号，光标置于已有批注末尾。原生输入「续」并按 Ctrl+Enter 保存同一条批注。两端用各自的预览逻辑坐标核对编号相对位置。较早的 Mac 计时样本用工具栏翻页。 [Windows 读数](windows-2235abb.json) · [Mac 构建 56 键盘复测](build56-keyboard.json)

Mac 冷开专项保留 PDF 预览并且不显示 AI 面板，直接点击 A 处编号，核对焦点、同一批注 ID、未编辑的 B 批注、主草稿和历史轮。冷开时桥接只提供待发批注的位置数据，点击后才读取会话。AppKit 运行不激活应用，测试事件仅投递给隔离窗口。

```sh
python3 tests/TeXeed.Mac.Tests/pdf_annotation_pins_native/run.py --bridge /path/to/candidate/TeXeed.Mac.Bridge --cold
python3 tests/TeXeed.Mac.Tests/pdf_annotation_pins_native/run.py --bridge /path/to/candidate/TeXeed.Mac.Bridge --cold --keyboard
python3 tests/TeXeed.Mac.Tests/pdf_annotation_pins_native/run.py --compare 1c88640 --baseline-bridge /path/to/build54/TeXeed.Mac.Bridge --bridge /path/to/candidate/TeXeed.Mac.Bridge
```

优化 Swift 构建在同一台 Mac 上先预热一对，再交错取七对。打开耗时从可用入口动作量到批注正文获取焦点。构建 54 从「引用」列表打开已有条目。保存与延迟布局读数扣除固定 50 ms 的观察期。分配量为按真实打开、编辑、保存后进程在用堆差量取。控件只统计两个可见 PDF 预览。
