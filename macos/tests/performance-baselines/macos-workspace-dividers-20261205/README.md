# macOS 工作区分隔线

Windows 原版 2235abb 在 192 DPI 的 Hyper-V 来宾中以 1040 × 675 DIP 的窗口打开 ResearchNote，工作区位于 (0, 40)，大小 1040 × 635 DIP。Mac 使用 1040 × 635 点的离屏 AppKit 工作区、同一份源码和编译后两页 PDF。两端以工作区左侧为横坐标原点，取分隔线中点高度发出输入。

- 源码 SHA-256 为 `da422bfb40ce1744f8993ae5b90fbb26c99250d903671d3872a82dbe633b3a6e`。复测可用 ResearchNote 的 CRLF 副本。
- Windows 编译 PDF 的 SHA-256 为 `191082e1f9db68cb2b58edd01e51990cbae471147b1ee443ceb9372baf5b66b1`。复测时将该 PDF 与源码放入同一目录。
- 两条分隔线面积为 8 点，线宽为 2 点。Windows 在中心左右 3 DIP 可抓住，左右 5 DIP 交给相邻内容。实际左边界受 192 DPI 鼠标坐标取整影响。Mac 原生命中测试覆盖精确正负 4 点和相邻区域。
- 默认列宽为 294、2、380.513、2、361.487。分隔线抓取点从边缘移动 1、5、25 点时，线随指针移动，原路返回时恢复原位。
- Windows 和 Mac 依次拖到左栏最小值 242，向右改到 842、1032、1242，各主栏均保留 240。窗口 700 点而左栏 333 点时，内容总宽为 817 点。中央分隔线碰到两端后反向移动一个有效单位，列宽分别从 240/463 到 241/462、从 463/240 到 462/241。
- 左栏 333 点及主栏 431/272 的夹具中，折叠后只留 42 点图标条，主栏为 610.634/385.366。恢复左栏和关闭再打开预览均回到 333、2、431、2、272。
- Mac 探针发送 AppKit 鼠标和键盘事件到原生命中视图，并检查夹带焦点、左右箭头 10 点及 Esc 恢复。Windows 方向键步长与 Esc 通过 WPF 控件源码核对。 [Windows 原生记录](windows-2235abb.json) [Mac 鼠标分发记录](macos-events.json) [WPF 源码](https://github.com/dotnet/wpf/blob/main/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Controls/GridSplitter.cs)

运行 `python3 tests/TeXeed.Mac.Tests/divider_native/run.py --project /path/to/ResearchNote --before-sources /path/to/baseline/src/TeXeed.Mac/Sources/TeXeedMac --samples 7`。每版预热一次，两种优化 AppKit 二进制交错运行七对。交互以共同的中心抓取和移动 25 点为基准，测量布局和显示耗时、净在用堆及可见控件，另等待 65 ms 采样。先测试鼠标在分隔线上释放，再测试相同的左栏拖动在离线 12 点处释放。离屏运行不需要主显示器的鼠标输入。以 `--app-dispatch` 运行时，鼠标事件经过 NSApplication 正常分发。两条分隔线都另外采样了静止线条、悬停和拖动的绘制结果。用同一候选构建分别保留或清空 PDF，独立进程交错复测两种松手位置，捕捉悬停绘制和预览重排对净在用堆的影响。 [绘制采样](macos-paint.json) [分配量补测](macos-heap-diagnostic.json)

另外运行 `python3 tests/TeXeed.Mac.Tests/workspace_native/run.py --divider-history` 确认未留历史的项目继承当前栏宽，已有历史的项目恢复自己的栏宽。
