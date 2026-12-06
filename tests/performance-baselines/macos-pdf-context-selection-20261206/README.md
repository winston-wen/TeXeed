# PDF 右键按下时清除范围外选区

Windows `2235abb` 在右键按下时调用 `CaptureContextLocation`，指针在待确认的圈选范围外即清除范围。编译期间延后切换目标预览的逻辑与这次清除独立。本轮使用 Windows 源码对照。 [原版 PDF 圈点](../../../src/TeXeed.App/Controls/PdfPreview.Ai.cs)

用 `workspace-entry-routing` 的一页 A 和三页 B，实际编译两份 TeX 后，将 B 放到独立栏。再次编译 A 并在编译开始处等待，在 B 第 2 页实际拖出一个待确认的区域。右键和 Control 点按各在框内、框外测试一次。框内按下保留区域，切回 A 的源码时取消未显示的菜单。框外按下时，构建 94 只安排菜单，切回源码取消菜单后旧框仍在。候选在按下时清除旧框，切回源码后也保持清除。两版在 A 收尾后仍显示原 B 文档。

Apple M6、macOS 27.2.1，同一签名桥接和优化 AppKit 探针预热后交错运行七对。右键和 Control 点按的同步处理配对中位差为 +0.0004 和 +0.0014 ms，分别记录到实际鼠标按下处理返回。编译和延后处理完成的耗时独立记录。净在用堆配对中位差为 −11,616 B 和 +2,832 B，两组的逐对差均有正有负。两种输入可见控件均为 52。 [逐次样本](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/preview_command_target_native/run.py \
  --busy-context-selection --before 23dedca --pairs 7
```
