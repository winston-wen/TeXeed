# Markdown 原位格逐步撤销

使用两文件和一列 Markdown 表格的 [跨平台原始夹具](../macos-markdown-tab-switch-order-20261206/original-observations.json)。点击「原样」所在单元格，使用 ⌘A 选择格内文字，再通过两次实际 Unicode 按键提交「已」和「改」。每字等真实桥接修改进入草稿。Esc 后点 sibling 标签，再点回 main。分别在正文按两次 ⌘Z，或点回原格后按两次 ⌘Z。接着在原处按 ⌘⇧Z 重做。

Windows 原版两次撤销得到「已改 → 已 → 原样」。Mac 候选在正文和格内都实测同一序列，重做逆序恢复。格内从首字边界点开，光标始终为 0。正文切回时光标为 38，Mac 两次撤销后分别选中 UTF-16 范围 `{33,1}` 和 `{33,2}`，原版正文最后的光标偏移为 0。Mac 正文和格内操作均保留原焦点，两篇文件的磁盘字节和修改时间保持原样。 [功能样本](appkit-functional.json)

七对样本计时到第一次撤销的文稿和排版完成，并在操作结束后 70 ms、520 ms 读取进程在用堆。 [逐对性能数据](appkit-paired.json)

运行 [AppKit 探针](../../TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)，带 `--cell-undo-groups --bridge <TeXeed.Mac.Bridge>`。运行基线时，附加 `--before --source-root <baseline checkout>`。已有两版探针时，用 `--binary` 指定候选、`--paired-before` 指定基线。
