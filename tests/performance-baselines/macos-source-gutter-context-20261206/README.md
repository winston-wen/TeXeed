# 源码行号栏的右键菜单

Windows `2235abb` 在整个 AvalonEdit 编辑器接收右按，正文外的按下收起反向选区并保留活动端。实际用 UTF-8 `main.tex` 验证正文五行由 LF 分隔，文件末尾无换行。第 4 行第 9 列向前选到第 3 行第 5 列，右按第 4 行的数字后，23 个 UTF-16 单元的选区收起于偏移 45，复制 `First source line.\r\n`。光标单独停在第 4 行第 6 列时，右按第 3 行数字，仍在偏移 65，复制 `Second source line.\r\n`。两个步骤均保留文稿和原文件字节。 [Windows 原版复测](https://github.com/winston-wen/TeXeed/actions/runs/47616078843/job/145976385827)

Mac 用同一 `main.tex`、端点和行号位置，分别从真实 `NSRulerView` 送出右按和 Control 点按。探针记录鼠标按下返回时的选区，在松手前核对活动端，并从 `NSMenu.didBeginTrackingNotification` 读取实际菜单出现阶段、顺序和使能状态。执行已打开菜单中的「复制」，将系统通用剪贴板替换为本进程私有的 AppKit 剪贴板。另验证按下行号后松手于正文及未保存稿。普通正文的阳性对照在选区外开菜单，开始跟踪时反向选区已收起于偏移 45。

在仓库根目录运行 `python3 tests/TeXeed.Mac.Tests/source_clipboard_native/run.py --gutter-context --baseline a6620d6 --measure 7 --bridge /绝对路径/TeXeed.Mac.Bridge`。桌面窗口透明离屏，应用禁止激活。两版同一 Swift 优化设置，预热一对后交错采集七对。记录按下返回、菜单开始跟踪、两条鼠标输入返回和菜单关闭后等待 45 ms 的结果，随同净在用堆、可见编辑器视图及 AppKit `NSControl`。 [逐次样本](native.json)

## 源码正文右键的打开时机

用同一行号夹具，把按下位置移到正文第 4 行反向选区之外。Windows 和 Mac 都在按下时清空 23 字的反选并保留活动端 45，松手打开菜单，复制 `First source line.\r\n`。Mac 的 Control 点按也走相同的阶段。构建 103 在按下时就打开正文菜单。 [Windows 原生事件](https://github.com/winston-wen/TeXeed/actions/runs/47616674115/job/145978263403) · [Mac 配对样本](source-body.json)
