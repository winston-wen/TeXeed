# Markdown 表格连续 Tab

用 UTF-8 LF 双表夹具。点入 `First` 后按 Tab，依次选中 `Value`、`A11`、`Alpha` 三格，分别键入 `V-new`、`A11-edited`、`Alpha-done`。末格再按 Tab，文档获得焦点并把光标放在本表之后。第二张表保持排版，草稿只改三格，磁盘字节与修改时间保持原样。 [双表夹具](../../performance-fixtures/markdown-cell-focus/two-tables.md)

Mac 构建 59 `c8121da` 从第一格的字形坐标送入 AppKit 左键，再由原生窗口分发 Tab 及逐字符键盘事件。三格选区分别为 UTF-16 的 [0, 5]、[0, 3]、[0, 5]。末 Tab 时立即进入正文，等三次实际桥接写入后光标由未写入的偏移 62 跟随到偏移 74。无停顿和第一笔已到桥接但尚未返回两种场景均通过。坐标以隐藏窗口内容区域左下角为原点。 [原生实测结果](mac-functional.json)

另用两个干净副本复测反向导航。首格 `First` 按 Shift+Tab 后关闭格内输入，正文光标立即停在表后空行的 UTF-16 偏移 62，等候 300 ms 后仍在同一位置。点 `Value` 后跨行按 Tab 到 `A11`，选区为 [0, 3]；紧接 Shift+Tab 回到 `Value`，选区为 [0, 5]，等待后仍是同一原生输入框和同一选区。两次操作均保留草稿、第二张表和原文件字节及修改时间。 [反向导航样本](mac-reverse-navigation.json)

Windows 原版 `2235abb` 用同一夹具，在一个原生按键批次内完成四次 Tab 和三格文字替换。格内选区为 [0, 5]、[0, 3] 和 [0, 5]，末 Tab 后 AvalonEdit 光标立即回到第 6 行、UTF-16 偏移 74。最后两格操作发生时可视行仍待刷新。首格 Shift+Tab 回到同一第 6 行的偏移 62，`Value` 到 `A11` 再返回 `Value` 的全选与 Mac 一致。三项均保留未保存的完整草稿、第二张表、原磁盘字节和修改时间，原生运行 4.52 秒。 [Windows 原版事件摘要](windows-2235abb.json)

```sh
python3 tests/TeXeed.Mac.Tests/markdown_cell_focus_native/run_tab.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
```
