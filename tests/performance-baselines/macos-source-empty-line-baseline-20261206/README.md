# 源码空行基线

同一 Mac 原生编辑器按空白、输入 `123`、撤销，再输入和确认标记串「中」的顺序检查源码行号。构建 84 在深浅主题的空白行号 1 墨迹顶边为 17 点，输入后为 17.5 点。使用 TextKit 的额外行框和默认基线后，深浅主题各阶段的整栏 2 倍位图均逐像素相同。真实插入点顶边在两版均为 14 点，横坐标为 32→54.5→32 点，预编辑和确认时均为 47 点。 [AppKit 字形和插入点](functional.json)

Windows 0.6.20 `2235abb` 的既有私有窗口复测在空文件中读到一个行号，三行填字样本的同行号与正文数字的基线和墨迹重合。现存本地日志未保留完整空行字形坐标。AvalonEdit 对每条逻辑行取第一个视觉行的文字位置。Mac 另通过原有浅深色、13 个视觉行只画两个行号、当前行、末尾空行、Menlo 24 和 Markdown 模式往返复测。 [AvalonEdit 的行号来源](https://github.com/icsharpcode/AvalonEdit/blob/v6.3.1/ICSharpCode.AvalonEdit/Editing/LineNumberMargin.cs#L80-L95)

以构建 84 为同场景基线，预热后交错七对。浅色和深色的稳定耗时配对中位差为 +2.34／−0.50 ms，逐对均有正负。净在用堆配对中位差为 −5,904／+4,560 B，对应范围 −11,488 至 +8,784 B 和 −20,144 至 +14,880 B。可见原生视图保持 11 个。计时含首次绘制、两次文稿改变和额外 60 ms 等待。 [逐对样本](paired.json)

运行 [原生探针](../../TeXeed.Mac.Tests/source_gutter_native/run.py) 并指定 `--empty-baseline --bridge <TeXeed.Mac.Bridge>`，用 `--measure 7 --baseline a055657` 复现配对。已有二进制可用 `--candidate-binary` 和 `--baseline-binary`。其余既有折行和当前行测试使用 `--highlight`。
