# PDF 输出缺失时的打印提示

使用关闭实时预览的隔离配置。分别在欢迎页、新开未编译的 TeX、独立 Markdown 中测试「文件 → 打印与预览」、⌘P 和 ⇧⌘P。然后打开从正常缓存加载三页 PDF 的 TeX，停在第 2 页 180%，把 `.texeed/preview` 中的实际 PDF 改名并复测。放回同一文件，通过高级打印检查页码和裁切。关闭 PDF 标签后再次改名、复测和放回文件。

Windows `2235abb` 的 `MainWindow.Print.cs:10–15` 在路径为空或文件不存在时写入状态栏。菜单和两个 Ctrl 快捷键走同一入口，见 `MainWindow.xaml:24` 与 `MainWindow.xaml.cs:885–886`。欢迎页的 Windows 工作区状态栏随工作区隐藏，Mac 的欢迎页禁用打印入口，两端在欢迎页均无可见提示。此前的 Windows 原生打印记录覆盖已加载 PDF 的实际页面和打印任务，输出缺失的分支目前依据源码。 [Windows 已加载 PDF 的原生记录](../macos-print-source-paper-20261205/windows-2235abb.json)

Mac 文件缺失时记录高级打印接收的 PDF 或错误提示入口。文件恢复后构造真实高级打印控制器并等待首面栅格。探针全程保持窗口未排序到屏幕，所有操作限于临时项目。

从仓库运行 `python3 tests/TeXeed.Mac.Tests/print_missing_pdf_native/run.py --bridge <核心桥>`。与构建 73 配对时传入 `--revision 687a6fa --pairs 7`，包含两对热身和七对正式结果。 [功能记录](native-functional.json) · [配对样本](native-paired.json)

计时从派发文件菜单项至状态栏更新，或至既有流程准备好打印来源、错误信息。正式候选复用原状态栏通知，第一轮另外保留了完整工作区更新的读数。 [完整工作区更新对照](native-full-update.json)
