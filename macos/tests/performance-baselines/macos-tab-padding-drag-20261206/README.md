# 标签留白拖动

Windows `2235abb` 的标签边框接收左键按下，预览眼睛及关闭控件各自处理。边框的按下事件记录工作区拖动，跨过系统阈值后捕获鼠标并开始投放。所在栏在按下时取得焦点，原活动标签保持显示。标签标题在单击后切换活动标签。 [标签边框](../../../src/TeXeed.App/Controls/EditorTabStrip.xaml.cs) · [基础栏焦点](../../../src/TeXeed.App/MainWindow.Tabs.cs) · [独立预览栏焦点](../../../src/TeXeed.App/MainWindow.PreviewDocks.cs)

Mac 探针在离屏 AppKit 窗口中打开并编译两份 TeX 文稿。真实命中测试确定标题、左右留白、图标和独立网格的留白。命中的视图收到带目标窗口的 Quartz 按下事件，同一个 AppKit 跟踪循环接收拖动和松手。探针在调用 WindowServer 之前截获产品传入的标签和粘贴板内容，用这两项和落点驱动原生工作区的进入及放下回调。选用底边分栏、移到现有栏以及回拖清空原栏。另核对源码草稿和磁盘原件字节、当前标签及图标动作。Windows 原版专项也通过真实按下、拖动和放手，验证标题及留白起拖后跨栏，预览眼睛及关闭控件各自处理。 [Windows 原版复测](https://github.com/winston-wen/TeXeed/actions/runs/47608076236/job/145951176878)

在仓库根目录运行 `python3 tests/TeXeed.Mac.Tests/tab_drag_native/run_focus.py --previous 6a7975e --tab-grip --rounds 7 --app /绝对路径/TeXeed.app`。两版共用同一个 TeXeed Bridge，构建和测试输出写入 `artifacts/`。首对预热，随后交错运行七对独立进程。首个标题场景以同一右栏 PDF 为活动项，先让预检操作结束并完成布局。测量分为进入系统拖动会话前、落点同步布局后、再等待 410 ms 完成延迟保存及布局。净在用堆取同一 AppKit 进程操作前后的 `malloc_zone_statistics`，可见控件统计工作区中非隐藏且有可见矩形的 AppKit `NSControl`。 [逐次样本](native.json)

原型以单栏展示会话标签。击中留白时保持当前会话，点标题或按 Enter 切换并接续原有草稿。 [浏览器复测](../../../prototypes/ai-chat-v02/settings-login-browser.test.cjs)
