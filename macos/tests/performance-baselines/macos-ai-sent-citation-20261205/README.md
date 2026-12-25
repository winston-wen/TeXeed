# macOS 已发送引文菜单

Windows 0.6.20 原版 2235abb 与 Mac 以同一段 61 个 UTF‑16 代码单元的已发送引文在 620 × 850 和 430 × 850 窗口复测。右键单击序号、文本或本块其他行不移动原有选区。菜单依次为「为所选内容添加标签」「复制」「全选」。单独选中「清晨开始」时只复制这四字；全选把范围限制在引文块，复制整段及末尾换行并省略显示的序号。Windows 对带提问和仅引文分别保存 @question:1 和 @question:0，指针偏移为 18，长度为 4，包含序号的文本偏移为 11。Mac 的存盘记录与 Windows 的块身份、旧版修订摘要和选区上下文一致。冷重开重新显示对应引文，选区仍为空。旧 Mac 提问标签继续沿用原定位及选区行为。

AppKit 探针带正式应用的 IBM Plex Sans 字体资源，中文采用系统 Hiragino Sans GB W3。实际折行边界在两端一致。620 点为 0／27／55／61，430 点为 0／16／33／50／61。单独缺省字体资源的诊断在 620 点宽把第二处分行提前了一个字符。样本文件同时记录这两次测量。

同一 Apple M6、macOS 27.2.1，预热一组后交错采七对独立进程。同步耗时从鼠标事件到 NSMenu 开始跟踪，净堆在菜单跟踪结束时读取。历史版本同一命中处无菜单。候选首次打开的中位数为 30.54 ms、2.42 MB；后续打开约 0.38–1.37 ms、0.70–0.88 MB。首次执行全选后的下一次菜单包含 TextKit 的延迟工作，进程净堆为 2.48 MB。两版均显示 67 个可见视图，各菜单动作未移动阅读视口。逐对数值依 native.json 中 fields 的顺序读。

复测命令为 python3 -B tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py --bridge "$BRIDGE" --output artifacts/ai-citation --citation --before ab1e4bb --pairs 7。浏览器复测运行 prototypes/ai-chat-v02/sent-citation-context-browser.test.cjs。AppKit 测试使用独立命名剪贴板。

Windows 在隔离窗口保存了带提问和仅引文的两个标签，分别冷重开并调用原版定位入口。 [原版标签持久化与回源](windows-2235abb.json) [原版折行与右键事件](../macos-ai-footer-context-20261205/windows-2235abb.json)
