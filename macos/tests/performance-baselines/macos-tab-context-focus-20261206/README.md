# 标签右键的弹出时机和网格焦点

Windows `2235abb` 先在基础栏或独立栏的 `PreviewMouseDown` 记录焦点，随后由标签的 `PreviewMouseRightButtonUp` 打开实际命中的标签菜单。后台标签作为菜单范围的参照，该栏原活动标签继续显示。`Ctrl+F4` 关闭焦点所在栏的活动标签。 [Windows 标签条](../../../src/TeXeed.App/Controls/EditorTabStrip.xaml.cs) · [基础栏](../../../src/TeXeed.App/MainWindow.Tabs.cs) · [独立预览栏](../../../src/TeXeed.App/MainWindow.PreviewDocks.cs) · [关闭键](../../../src/TeXeed.App/MainWindow.xaml.cs)

Windows 原生输入在右键按下时记录到右栏和当时显示的文件，松手时打开后台标签的四项菜单，同时观测到逻辑焦点回到左栏。该轮在菜单打开后停止，关闭菜单后的焦点和快捷键目标另行复测。 [Windows 原生输入记录](https://github.com/winston-wen/TeXeed/actions/runs/47609820009/job/145956686909)

用 AppKit 实际编译一页 PDF 和两页 PDF。先聚焦左栏源码，在右栏保留设置为活动标签，再对后台的 PDF 标签做右按和 Control 点按。随后把两份 PDF 放入同一独立栏，继续对后台 PDF 标签做同样操作。探针在透明离屏 AppKit 窗口送出分开的鼠标按下和松开，读取原生菜单开始跟踪的阶段、四项命令和焦点。跟踪期间投递 Esc，若隐藏菜单仍在跟踪则用 AppKit 取消跟踪并据实记录。菜单关闭后执行真实 ⌘W，另从原生菜单执行「关闭右侧标签」，核对实际关闭范围、两栏活动标签、源码草稿及磁盘字节。

以构建 102 `6b55965` 为基线，在仓库根目录运行 `python3 tests/TeXeed.Mac.Tests/tab_drag_native/run_focus.py --previous 6b55965 --tab-context-focus --rounds 7 --app /绝对路径/TeXeed.app`。两版共用同一优化编译条件、原生事件动线和桥接。分别统计鼠标按下返回、触发实际菜单跟踪的同步阶段、菜单收起且等待 410 ms 完成保存后的总时长，以及净在用堆和可见 `NSControl` 数量。 [逐次样本](native.json)

用 [PDF 忙态夹具](../../TeXeed.Mac.Tests/preview_command_target_native/run.py) 的 `--busy-context-selection` 复测另一个 PDF 窗格同样接收两种手势，按下即清除框外旧选区，框内保留。中键关闭、网格焦点与标签留白拖动沿用标签工作区探针。
