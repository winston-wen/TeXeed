# 标签拖动图像与落点

Windows 原版 `2235abb` 的 [标签拖动](../../../src/TeXeed.App/Controls/EditorTabStrip.xaml.cs) 通过鼠标捕获和指针位置处理重排、换栏和分栏，只画目标提示框。Mac 的 AppKit 拖放保留原有标签载荷、坐标和目标提示框，来源不绘制标签副本。指针越出应用窗口不能放置标签。

以下命令取实际项目的两篇 TeX 文稿，真实命中标题、左右留白和独立分栏留白，核对拖放交接的标签标识、原始矩形和指针位置。命中眼睛或 × 不起拖。使用同一交接数据调用生产目标的 `draggingEntered`、`performDragOperation`，验证边缘分栏、拖回原栏、拖入其他栏及保留未保存源码。夹具覆盖原版工作区布局；屏幕大小造成的自动开页位置和标签条双指手势沿用各自逻辑。

```sh
python3 tests/TeXeed.Mac.Tests/tab_drag_native/run_focus.py \
  --app ~/Applications/TeXeed.app --tab-image --previous e753bfb
```

独立探针复用真实 `PDFDockTab`，发 AppKit 鼠标事件并记录其真实 WindowServer `NSDraggingSession`。它不复制或替换交接的数据，只枚举 AppKit 接收到的图像组件，并核对拖放坐标和载荷。两个夹具的窗口均禁止激活。该探针不会移动桌面真实指针；工作区落点在上面的隐藏 AppKit 目标夹具验证。

```sh
python3 tests/TeXeed.Mac.Tests/tab_drag_native/compare_tab_image.py \
  --baseline e753bfb --pairs 7
```

[工作区原生路径](workspace.json) · [WindowServer 配对样本](session.json)
