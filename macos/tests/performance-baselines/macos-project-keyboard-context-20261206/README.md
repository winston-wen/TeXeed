# 项目文件树的键盘菜单

焦点在项目文件树且选中可见的文件行时，Shift+F10 在该行打开同一组三个 TeX 文件菜单动作。菜单取所选文件的路径和当时可用状态。键盘唤出时以可见行居中，鼠标右键和 Control 点按按各自鼠标位置触发。 [Mac 入口](../../../src/TeXeed.Mac/Sources/TeXeedMac/WorkspaceView.swift#L339)

## Windows 原版

2235abb 的文件 TreeViewItem 挂载生产项目文件菜单。WPF PopupControlService 在 Shift+F10 和菜单键触发时从键盘焦点元素寻找 ContextMenu，使用居中定位。已有原版记录覆盖同一类文件菜单及其鼠标入口。本项 Shift+F10 的来源为原版构建代码和 WPF 实现。 [项目文件节点](../../../src/TeXeed.App/MainWindow.Files.cs#L249) · [菜单动作](../../../src/TeXeed.App/MainWindow.FilePriority.cs#L20) · [WPF 键盘和放置实现](https://source.dot.net/PresentationFramework/System/Windows/Controls/PopupControlService.cs.html)

## AppKit

固定夹具含 sections 文件夹及三个文件行。选中 loaded.tex，键盘事件的位置指定在另一个文件 readonly.tex，验证菜单命令仍取焦点和选区。测试使用禁止激活的透明离屏窗口、真正的 AppKit NSEvent 键位和窗口分发。命令在 AppKit 菜单进入跟踪时采样。 [原生复测](../../TeXeed.Mac.Tests/sidebar_context_native/run.py)

候选从 Shift+F10 打开三个可用命令。三个命令分别通过真实菜单动作交给 loaded.tex。鼠标右键和 Control 点按的对照仍指向 readonly.tex。目录、无选择、树外焦点和其它修饰键均无项目文件菜单。离屏菜单未处理测试进程合成的 Esc，采用 NSMenu 的原生取消接口复证回到所选项及树焦点。实际键盘 Esc 由系统菜单处理。 [功能记录](functional.json) · [AppKit 菜单取消接口](https://developer.apple.com/documentation/appkit/nsmenu/canceltrackingwithoutanimation%28%29?changes=_8)

Apple M6、macOS 27.2.1，优化 AppKit 构建 86 与候选先预热一对，再交错采七对。先执行右键对照，再测 Shift+F10。候选从发键到菜单开始跟踪的中位数为 0.524 ms，范围 0.507 至 0.657 ms。构建 86 的键盘入口不弹菜单，候选使用实际系统菜单，等待 40 ms 取消并再等待布局后，净在用堆配对中位增量 +269,600 B，范围 +253,344 至 +352,880 B，耗时 +49.60 ms。工作区可见控件均为 14，候选的原生菜单在跟踪期间显示三个命令。原右键路径在相同取消条件下，菜单开始耗时、稳定耗时、净在用堆的配对中位差分别为 +0.009 ms、−3.49 ms、−2,928 B。 [逐对样本](paired.json)
