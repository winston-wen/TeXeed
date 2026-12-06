# macOS 展开侧栏时的键盘焦点

Windows `2235abb` 在图标条持有键盘焦点时，通过 `ToggleWorkspace` 将展开后的焦点移入侧栏首个可操作控件。收起时，若焦点在栏目内，则尝试移回可见的源码编辑器。本轮对照使用 Windows 源码。 [原版工作区命令](../../../src/TeXeed.App/MainWindow.Navigation.cs)

在 Apple M6、macOS 27.2.1 的离屏 AppKit 窗口打开 ResearchNote，侧栏宽设为 374 点。将键盘焦点依次放在大纲和全文搜索图标，再通过应用菜单发出真实 ⌘B 键事件。构建 94 两次均将焦点留在图标条，候选分别将焦点移入大纲栏目和全文搜索输入框。另验证从搜索框内收起后焦点回到源码、从源码展开时继续保留焦点，以及恢复原侧栏宽度。

两版使用同一签名桥接运行时，预热一对并交错启动七对独立进程。每次进程记录七次展开。计时从发出键事件到同步菜单分发和布局，之后等待 60 ms 并读取净在用堆。同步耗时配对中位差为 −0.33 ms，各对为 −3.22 至 +3.01 ms。含等待为 −1.54 ms，净在用堆为 −15,456 B，各对为 −25,296 至 −9,776 B。可见控件均为 40。 [逐次样本](native.json)

```sh
before="$(mktemp -d)"
git archive 23dedca src/TeXeed.Mac/Sources/TeXeedMac | tar -xf - -C "$before"
probe=tests/TeXeed.Mac.Tests/workspace_native/run.py
python3 "$probe" --sidebar-focus before --sources "$before/src/TeXeed.Mac/Sources/TeXeedMac"
python3 "$probe" --sidebar-focus check
```
