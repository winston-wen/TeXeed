# macOS 全屏菜单性能

Apple M6、macOS 27.2.1（26B7131）。使用优化版 AppKit 测试程序，构建 28（9017907）和候选版使用同一个 800 × 580 点离屏 TeXeed 窗口、同一套原生菜单项和同一选区。每组用各自的进程，顺序交替。第 0 组为额外预热，不计入配对中位数。

```sh
python3 tests/TeXeed.Mac.Tests/fullscreen_menu_native/run.py --pairs 7 --output artifacts/macos-fullscreen-menu
```

阶段从派发原生窗口事件开始计时，同步耗时包含窗口布局。稳定耗时包含 36 ms 的等待及随后布局。堆数据是进程分配器的净在用字节变化，包含 AppKit 缓存；控件数按可见 `NSControl` 子视图统计。构建 28 的相同 Option 输入无法打开 TeXeed 菜单。离屏窗口可验证窗口事件和键盘焦点，不能验证 WindowServer 的系统菜单栏动画。

[逐次原始样本](native.json) · [Windows 原版窗口事件](windows-2235abb.json)
