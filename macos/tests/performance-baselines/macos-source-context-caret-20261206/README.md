# 源码右键的选区方向

三行源码用 LF 分隔，末行无换行。

```text
甲一文本
乙二文本
丙三文本
```

1. 从第一行「甲」后拖到第二行「乙二」后，再反向拖一次。另用 Shift+→、Shift+← 从相同起点逐字符扩选。四种手势的 UTF-16 选区均为 `[1,6]`（起点、长度）。
2. 在第三行「文」处右键，分别复制、剪切。每次命令前重新选区。正向光标停在 7，取 `乙二文本\r\n`。反向光标停在 1，取 `甲一文本\r\n`。剪切将光标放到删除行的原起点 5 或 0，一次撤销恢复文档及剪切前的光标 7 或 1。
3. 在选区内的第一行「文」处右键，两项命令均操作 `一文本\n乙二`。复制保留选区，剪切可一次撤销。在第一行行首和第二行「乙二」后作矩形选区，右键第三行后光标位于最后范围 `[5,2]` 的末端 7。

Windows 0.6.20 `2235abb` 的 `LatexEditor.AiMark.cs::CaptureAnnotationContext` 在选区外按 AvalonEdit 的当前 `CaretOffset` 收起选区，`LatexEditor.MultiCaret.cs::ResetMultiCaret` 先把光标放在最后一段的末端。本次 Windows 记录来自这两个源码路径。待补原版同夹具的运行数据。

macOS 使用构建 74 `973acd7` 和候选在同一文件缓冲区验证。测试窗口禁止激活，始终保持隐藏。普通拖选将按下事件传入 `NSTextView.mouseDown`，移动和松手由该编辑器的 AppKit 原生追踪循环读取。副键事件送入文稿自己的 `menu(for:)`，执行同一 `NSMenu` 项。桌面上的可见弹窗待另测。测试将探针进程的 AppKit 通用剪贴板指向私有剪贴板。键盘两个方向的 `selectionAffinity` 均为 downstream，鼠标两个方向均为 upstream。 [构建 74](build-74-functional.jsonl) · [候选](candidate-functional.jsonl)

[原生复测工具](../../TeXeed.Mac.Tests/source_clipboard_native/run.py) 的 `--context-caret --baseline 973acd7 --measure 7` 对比键盘及鼠标，两项均先交错预热一对，再采七对。`--context-caret-before` 可在既有 B74 探针二进制中单独检验旧行为。`--hidden-menu` 运行普通源码、只读、选区、CRLF、撤销、整行粘贴和 Markdown 单元格测试。
