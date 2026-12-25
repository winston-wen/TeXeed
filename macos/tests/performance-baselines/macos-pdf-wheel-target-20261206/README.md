# PDF 滚动与输出目标

使用上一轮 Win `2235abb`、Mac `9061c64` 共用的 `A.tex` 和 `B.tex`，输出一页和三页。A 与 B 同时可见，先使 A 活动，再只滚动 B。检查实际 PDFKit 裁切视图的坐标、同栏文字选区、圈点状态及文件菜单交给打印入口的 PDF。 [共用 TeX 文件](../../performance-fixtures/workspace-entry-routing)

Mac 沿用 AppKit 的原地滚动和惯性。触控板在手势开始时切换当前预览，无手势阶段信息的滚轮在有位移请求时切换。AppKit 将后续手势和惯性事件继续送给原来的视图。Control 或 ⌘ 滚动按指针锚点缩放，保留当前输出目标。 [Apple 手势阶段](https://developer.apple.com/documentation/appkit/nsevent/phase-swift.property) [Apple 滚动惯性](https://developer.apple.com/documentation/appkit/nsevent/momentumphase)

Mac 探针在禁止激活的 AppKit 进程中运行，窗口从未上屏。测试在 PDF 正文命中点合成带阶段和不带阶段的 Quartz 像素滚动事件，经预览的事件处理入口进入原生 `NSScrollView`。打印通过文件菜单取得实际 PDF 数据源，记录发生在打印窗口显示前。上下边缘记录最终裁切位置和打印页，编译期间使用闸门保留真实编译任务。再分别重选 A、关掉 B，核对取消延后切换。 [Mac 基准](baseline-functional.json) [Mac 候选](functional.json)

合成惯性使指针跨过 A，验证原生滚动事件保持可用，输出目标和 B 的圈点保持原样。该轮合成惯性的实际位移为 0。硬件触控板、系统级回弹动画幅度及编译中的右键弹窗仍待实测。

Windows 在 Hyper-V 客户机的独立桌面发送 `WM_MOUSEWHEEL`。实际打开打印预览并比较页数和当前页。用夹具挂起 A 编译，确认 B 先原地滚动、A 继续保持当前，放行编译后切到 B。 [Windows 原版记录](windows-2235abb.json)

在 Apple M6、macOS 27.2.1 上预热一对，交错采七对。分发、计入 60 ms 位置等待及打印、等待索引与保存结束的配对中位差依次为 +4.20、+7.90、+132.51 ms。可见控件均为 53，净在用堆配对中位差为 +20,096 B，包含 AppKit 缓存。两版都保存阅读状态，候选另随入口切换完成已有的桥接索引刷新。 [逐次性能样本](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/preview_command_target_native/run.py --app /path/to/TeXeed.app --wheel-only --before 9061c64
```
