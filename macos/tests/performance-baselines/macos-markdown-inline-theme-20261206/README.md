# Markdown 原位链接与代码主题

用同一 UTF-8 LF 文稿在原位阅读和编辑。将光标放在末行，切换深色和浅色，核对实际渲染区里链接的前景、下划线，以及行内代码的表面和等宽字体。Mac 两种主题中的链接分别是 `#F9CC6C` 和 `#0969DA`，代码底色分别是 `#403838` 和 `#EAEEF2`。文档字节以及 UTF-16 位置 75 的光标都保持。 [共同夹具](../../performance-fixtures/markdown-inline-theme/inline.md) · [原生复测](../../TeXeed.Mac.Tests/markdown_live_native/theme.py)

Windows 原版通过「视图 → 主题」切换了同一文稿，AvalonEdit 可见行的四处实际颜色与 Mac 样本一致。两端都保留链接下划线和等宽代码字形。Windows 代码族为 Cascadia Mono、Consolas 和 Microsoft YaHei UI，Mac 使用系统等宽字体。原版也保留了偏移 75 的光标和文件字节。 [Windows 实测](windows-2235abb.json)

Apple M6、macOS 27.2.1 上，以构建 62（`10a4983`）交错测七对独立 AppKit 进程，复用同一签名桥。启动后首次切换，候选比基线在文本属性更新步骤多留存约 377,360 B，主要差值在这个步骤，取色、诊断文字和字形矩形检查在另一个测量阶段。冷启动组在 70 ms 后仍留存的配对中位差为 389,856 B；先切换一遍两种主题后再测的配对中位差为 15,568 B。绘制继续复用编辑区，代码和链接在每次更新中分别共用颜色对象。 [首次切换七对](native.json) · [已切换两种主题七对](native-warm-themes.json)
