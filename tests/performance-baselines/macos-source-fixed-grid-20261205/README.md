# macOS 源码固定网格

Windows 原版为 0.6.20（2235abb）。Mac 对照版本为 17b9e77。原生探针用 AppKit 源码编辑器验证选区和实际可见墨迹。撤销与重做会检查文字和 Tab 占用的格数。

- [原生复测入口](../../TeXeed.Mac.Tests/source_fixed_grid_native/run.py)
- [Mac 位置与墨迹](geometry.json) · [Windows 原版位置](windows-2235abb.json)
- [Mac 七组性能对照](native.json) · [绘字诊断](ink-diagnostic.json)

性能场景使用 120 行 CRLF 混排源码和同一台 Apple M6。以 660 点窗口打开源码，缩到 380 点，在可见行中键入，再拉回 660 点。分别用默认 Sarasa 和 Arial 20 点测试。计入字体重排、窗口绘制与 55 ms 的同等等待。性能脚本会在编译前复制探针源码，使整组对照使用相同测试。

绘字诊断用同一份源码，保留固定步距与 Tab，由 AppKit 按默认方式画字。位图检查确认宽字超出首格，故诊断确实绕过了字形缩放。比较包含相同的前后台窗口、字号及输入动作。
