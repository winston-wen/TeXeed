# Markdown 表格退出与后续焦点

使用 UTF-8 LF 的双表 Markdown。每次重新打开夹具，点击第一张表中的 `A11`，在末尾键入 `-edited`。接着分别按 Esc 后点第二张表的 `B11`、按 Enter 后点末段文字，以及只按 Esc。前两次检查焦点最终留在新单元格或末段所点的字符上。第三次检查按键立刻回到正文，写入草稿以后光标仍在第一张表下面。三种操作都核对两张表的完整源码和未保存的磁盘内容。 [共用夹具](../../performance-fixtures/markdown-cell-focus/two-tables.md)

Mac 在禁止激活的进程中使用隐藏 AppKit 窗口。测试按正文的实际布局坐标命中单元格及末段文字，触发原生键盘事件和实际桥接写入。两个点击序列均在第一张表的改动写入草稿时开始。B47 在写入完成后把两处新焦点都带回第一张表下方。候选退出键即回到正文，之后的写入随 TextKit 更新源码位置。 [B47 基准](baseline-functional.json) [Mac 候选](functional.json)

Windows 0.6.20 `2235abb` 在 Hyper-V 独立桌面向原版窗口连续发送退出键和后续点击。Esc 后 4.26 ms 点击 B11，实际 WPF 焦点留在第二张表的输入框。Enter 后 5.73 ms 点击末段，两端光标最终都在 UTF-16 偏移 150。只按 Esc，两端都到第一张表之后的偏移 69。三个 Windows 起始副本的 SHA-256 一致，各自的原始字节和修改时间均保留。三次草稿均与期待源码完全一致。 [Windows 实测](windows-2235abb.json)

```sh
python3 tests/TeXeed.Mac.Tests/markdown_cell_focus_native/run.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --before a433aca
```
