# 项目文件树的方向键

Windows `2235abb` 使用 WPF `TreeView`。原版在选中一个文件树项目时打开相应文件。WPF 的树行处理方向键，向右先展开分支，再进入首个子项，向左收起或回父分支。Windows 对照来自原版与框架源码。 [原版文件树选择处理](../../../src/TeXeed.App/MainWindow.xaml.cs) · [WPF TreeViewItem 键盘处理](https://github.com/dotnet/wpf/blob/v10.0.0/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Controls/TreeViewItem.cs#L512)

Mac 原生用 ResearchNote 和离屏 AppKit，选中文件树里收起的 `sections`。构建 95 的向右键未打开文件夹。展开后向下键高亮 `introduction.tex`，源编辑器仍显示 `main.tex`。候选从 `sections` 展开后，向下依次打开 `introduction.tex` 和 `method.tex`。向左回目录并收起，已打开的源码和文件树焦点保留。返回 `main.tex` 时可继续编辑先前的未保存草稿，原文件字节一致。

Apple M6、macOS 27.2.1，同一签名运行时、优化 AppKit 进程，预热后交错测七对。同步向右键由 1.29 → 1.65 ms，配对中位差 +0.30 ms。60 ms 后净在用堆配对中位差 +168,000 B，可见控件由 45 → 49。候选走既有目录刷新，填入两个子文件行。向下从展开的文件夹选中第一项由 2.17 → 6.74 ms，配对中位差 +4.69 ms。构建 95 只选行，候选联动现有源码打开流程。 [逐次样本](native.json)

```sh
before="$(mktemp -d)"
git archive 5444fd2 src/TeXeed.Mac/Sources/TeXeedMac | tar -xf - -C "$before"
probe=tests/TeXeed.Mac.Tests/workspace_native/run.py
python3 "$probe" --file-tree-keyboard before --sources "$before/src/TeXeed.Mac/Sources/TeXeedMac"
python3 "$probe" --file-tree-keyboard check
```
