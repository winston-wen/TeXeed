# Markdown 菜单与编译区

同一台 Apple M6 上使用 1150 × 760 点窗口及 Windows 原版的 UTF-8 BOM、CRLF Markdown 夹具。构建 29（8e997e9）与候选各预热一次，交错采七次。进程启动后打开文稿，等待排版稳定，刷新「文件」「编辑」「视图」菜单，再用实际菜单命令切到源码。

第一次计时覆盖三份 AppKit 菜单的验证和标题更新。第二次从派发模式切换开始，分别记录同步返回和等待 65 ms 后的耗时。堆数据为进程默认分配区的净在用字节变化，可见控件按窗口中的 NSControl 统计。

[逐次原生性能样本](native.json) · [Windows 原版菜单事件](windows-2235abb.json) · [语义及持久化复测](../../TeXeed.Mac.Tests/markdown_live_native/run.py)
