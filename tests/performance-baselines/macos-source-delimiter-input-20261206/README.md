# TeX 源码的单光标括号输入

用同一 TeX 文档的临时编辑缓冲测试 `{` 补全、`[` 包住含 emoji 和汉字的选区、跨过已有 `}`、Backspace 删除空 `[]`，以及注释、转义和粘贴按字面输入。AppKit 通过 `NSEvent` 分发键入，粘贴走编辑器的原生命令和独立剪贴板。核对全文及 UTF-16 选区，撤销恢复原文；实际修改的原文件字节保持一致。

Windows 原版在本机窗口接收 `WM_CHAR` 和无修饰 Backspace，并执行实际编辑器粘贴命令。七个场景的正文、选区和一次撤销都得到对应结果。另确认输入反斜线即弹出命令列表，选中命令之前原文仅有已输入的反斜线。 [Windows 原生输入](https://github.com/winston-wen/TeXeed/actions/runs/47618652844/job/145984481397)

Apple M6、macOS 27.2.1，同一离屏窗口和同一组事件，构建 104 `fe53400` 与候选预热一对、交错七对。所有正式配对期间系统前台保持不变。同步时间从键事件开始直到返回，稳定时间包含 35 ms 的布局等待。 [逐次样本](appkit.json)

```sh
python3 tests/TeXeed.Mac.Tests/source_clipboard_native/run.py \
  --typing-pairs --baseline fe53400 --measure 7 --bridge /绝对路径/TeXeed.Mac.Bridge
```
