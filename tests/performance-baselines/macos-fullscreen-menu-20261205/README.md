# macOS 全屏菜单性能

Apple M6、macOS 27.2.1（26B7131）。使用优化版 AppKit 测试程序，构建 28（9017907）和候选版使用同一个 800 × 580 点离屏 TeXeed 窗口、同一套原生菜单项和同一选区。每组用各自的进程，顺序交替。第 0 组为额外预热，不计入配对中位数。

在 `c03c820` 的检出目录复跑以下命令。当前版本的应用顶边复测见[独立记录](../macos-fullscreen-hover-20261206/)。

```sh
python3 tests/TeXeed.Mac.Tests/fullscreen_menu_native/run.py --pairs 7 --output artifacts/macos-fullscreen-menu
```

阶段从派发原生窗口事件开始计时，同步耗时包含窗口布局。稳定耗时包含 36 ms 的等待及随后布局。堆数据是进程分配器的净在用字节变化，包含 AppKit 缓存；控件数按可见 `NSControl` 子视图统计。构建 28 的相同 Option 输入无法打开 TeXeed 菜单。离屏窗口可验证窗口事件和键盘焦点，不能验证 WindowServer 的系统菜单栏动画。

[逐次原始样本](native.json) · [Windows 原版窗口事件](windows-2235abb.json)

## 实际屏幕与排版设置

在 1352 × 878 点的带刘海 Mac 显示器上，隔离 App 原生进入全屏。系统菜单栏在指针离开顶边时仍可见，窗口自己的标题条在 y=8 点出现。实体路径通过系统坐标的鼠标事件从顶边点击「排版」，等下拉绘制后点击「设置…」。排版设置窗体显示 PDF 自动裁边和自动宽度上限，点击「取消」后关闭。Windows 归档中的标题菜单在 y=8 未出现，y=1 打开。

另外在同一屏幕测试 AppKit 的窗口级自动隐藏菜单栏选项，菜单栏可见性与标题条行为保持原样。请求同时完全隐藏 Dock 和菜单栏时，该次原生全屏进入未完成。这两种试验选项均未用于交付。 [Apple AppKit 的选项约束](https://developer.apple.com/documentation/appkit/nsapplication/presentationoptions-swift.struct)

在构建 44 的隔离副本中，点击绿色按钮进入原生全屏后实测 ⌥B 打开排版菜单。第一次 Esc 回顶层，第二次 Esc 收起菜单并恢复源码编辑器焦点。单独按 Option 也可打开和收起菜单。[实体键盘与焦点事件](physical-keyboard.json)
