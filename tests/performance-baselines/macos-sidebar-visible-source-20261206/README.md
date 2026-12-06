# 分栏中收起侧栏的源码焦点

同一 ResearchNote 项目在应用内编译 PDF。左栏打开 `main.tex`，右栏同时放置 `sections/introduction.tex` 和 PDF 标签。两边均在原生编辑器输入独立未保存文字并选中一段，再从侧栏搜索实际项目内容。两份源码同时可见时，⌘B 收起左栏后焦点回到最近使用的右侧源码。选择右栏 PDF 后重复搜索和收起，构建 98 始终未将真实键盘焦点移到可见左侧的 `main.tex`，候选每次均移到该编辑器。两份草稿的文字及选区均通过核对。实际关闭源码标签只保留 PDF 后，候选收起搜索栏时释放隐藏搜索编辑器的焦点。

另用当前栏目图标再次收起、检查 42 点图标区以及恢复 374 点展开宽度。既有单源码焦点和两项目宽度恢复回归均通过。 [功能日志](appkit-functional.json)

Windows 原版 `2235abb` 的标签刷新在原源码编辑器不可见时改用另一可见源码。收起侧栏时，键盘焦点从侧栏返回该编辑器。此次核对范围是 Windows 源码。 [标签切换和编辑器选择](../../../src/TeXeed.App/MainWindow.Tabs.cs) · [侧栏收起](../../../src/TeXeed.App/MainWindow.Navigation.cs)

构建 98 `c05ea10` 与候选使用同一桥接程序、ResearchNote、同样的轴宽、草稿及搜索词。各进程预热一次，采集七次从搜索区收起的分发、再等 60 ms 的排版、净在用堆及可见控件。正式预热一对进程，再交错七对，以每个进程七次的中位数比较配对差值。 [逐对原始数据](appkit-paired.json)

[原生复测入口](../../TeXeed.Mac.Tests/workspace_native/run.py) 接受 `--sidebar-split-focus before` 和 `--sidebar-split-focus check`。使用 `--sidebar-focus check` 核对单源码焦点，并用 `--divider-history` 核对项目间宽度恢复。
