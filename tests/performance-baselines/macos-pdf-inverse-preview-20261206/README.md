# PDF 反向定位与打印来源

打开同一项目的单页 A 及三页 B，将 B 预览移到右侧独立栏，选回 A 预览。选中 B.pdf 第二页的 `Bravo second page.`，在该句字符中间 ⌘点按，等待 SyncTeX 定位，随后打开打印。选回 A，重置 B 阅读位置和源码焦点，对同一点执行右键「跳转到源码」，再次打开打印。两次记录均检查 B 的 PDFKit 文档、当前文字选区、倍率及页码。 [共用源码夹具](../../performance-fixtures/workspace-entry-routing/)

构建 84 的两种入口都到达 `B.tex` 第 8 行。⌘点按随后打印 A.pdf 第 1 页，右键会使用 B.pdf 第 2 页。候选的两种入口均使用 B.pdf 第 2 页。七对样本中的打印来源与单次功能检查一致，两个 PDF 仍显示在原栏。记录真实 TeX 编译、反向定位和打印菜单解析出的 PDF，打印面板在捕获来源后拦截。 [基线](appkit-baseline.json) · [候选](appkit-candidate.json) · [七对 AppKit 样本](appkit-paired.json)

Windows `2235abb` 使用相同夹具实测过 B 的普通右键、关闭菜单后打印 B，以及同样的两个菜单项。Windows 原版按 Control 点按在入口切换后查找源码，依据 `MainWindow.Entries.cs:165–169` 与 `Controls/PdfPreview.cs:566–573`。同一字符的快捷键和右键定位配对为本轮 Mac 实测。 [Windows 原版事件与文件哈希](../macos-workspace-command-targets-20261206/windows-2235abb.json)

`python3 tests/TeXeed.Mac.Tests/preview_command_target_native/run.py --app ~/Applications/TeXeed.app --inverse-only --before a055657` 复测。 [性能读数](../../../docs/ui-layout-and-performance.md#macos-pdf-反向定位与打印来源)
