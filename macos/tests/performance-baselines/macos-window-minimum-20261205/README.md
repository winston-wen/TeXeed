# macOS 主窗口最小尺寸

Windows 原版 2235abb 的主窗口定为 280 × 320 DIP，窗口钩子将尺寸按当前显示器 DPI 写入 `WM_GETMINMAXINFO` 的最小跟踪尺寸。欢迎页回归在 280 × 480 检查打开文档、新建文档、AI 设置、记录删除及翻页，再降至 280 × 320 确认最近列表仍有至少 40 DIP。Windows 原版另实测 700 DIP 的 ResearchNote 工作区。左栏 333、源码和预览各 240、两条线各 2 时，内部宽 817 DIP，窗口边缘裁切超出部分。 [窗口代码](../../../src/TeXeed.App/MainWindow.WindowMenu.cs) [欢迎页回归](../../../tests/TeXeed.AppTests/WelcomeTests.cs) [700 DIP 原始记录](../macos-workspace-dividers-20261205/windows-2235abb.json)

原版追加用真实 HWND 在 192 DPI 请求 105 × 115 DIP，得到 560 × 640 个物理像素，窗口逻辑尺寸为 280 × 320 DIP。这时「打开文档」「新建文档」「AI 设置」与窄标题栏的主菜单均可见。 [Windows 最小窗口原生读数](../macos-caption-context-20261205/windows-2235abb.json)

Mac 按外框计算 280 × 320 点。离屏 AppKit 用原生帧恢复接口将保存的 265 × 305 点恢复为 280 × 320。Mac 的标题栏占 32 点，最小内容区为 280 × 288。欢迎页在 280 × 320 与 280 × 480 保有四个完整的操作按钮，同一行的打开文档、新建文档及 AI 设置可用，打开示例移至下一行，最近列表分别高 47 点和 164 点。测试实点 AI 设置并返回，也检查教程翻页。700 × 675 时原有操作和列表坐标一致。 [AppKit 最小帧](https://developer.apple.com/documentation/appkit/nswindow/minsize) [Mac 窗位与命中结果](macos-geometry.json) [应用原生复测结果](integration.json)

同一份 ResearchNote 在 280 点宽时仍有六个可点的侧栏图标。展开侧栏时，窗口边缘裁切源码及预览。实点当前大纲图标折起侧栏后可见 238 点源码，预览从窗口右边缘外开始。「视图 → 工作区」仍可展开侧栏，拉宽到 700 点重新露出源码及预览。700 点宽且左栏 333 点时，Mac 实测内部 817 点、可见预览 123 点。

用 `python3 tests/TeXeed.Mac.Tests/window_minimum_native/run.py` 核对 AppDelegate 的帧限制、欢迎页、AI 设置返回、教程、原生侧栏和菜单路径。用 `python3 tests/TeXeed.Mac.Tests/window_minimum_native/measure.py --before-welcome /path/to/baseline/WelcomeView.swift` 交错测量前后版本的窗口重排。每版先预热，两版各七个独立优化 AppKit 进程，收集布局、显示、静置 65 ms 后的耗时，净在用堆及可见控件。 [性能样本](native.json)
