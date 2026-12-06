# 源码编辑器的键盘右键菜单

当源码取得键盘焦点时，Shift+F10 在光标或选区活动端打开与鼠标相同的 13 项 TeXeed 菜单。保留选区和视口；光标暂时不在可见范围时，在视口边缘打开菜单。命令使用编辑器的剪贴板、撤销和批注规则。右键及 Control 点按仍在按下时按命中位置确定选区、松手时打开菜单。Windows 原版 `2235abb` 的源码菜单附着于 `LatexEditor`，鼠标按下的选区处理单独挂载，不参与由 WPF 焦点触发的键盘菜单。

原生夹具使用五行 UTF-8 `main.tex`，与[源码行号菜单](../macos-source-gutter-context-20261206/)相同。正向和反向的两个端点为 45、68，单光标位置为 65。实际按键在聚焦的源码编辑器中分发，检查菜单跟踪时的选择、实际 AppKit 菜单锚点、正向和反向复制、无选区整行复制、反选批注和启动区域批注。另核对只读文档、空剪贴板、焦点在无关输入框及右键、Control 点按。选区、视口、未保存草稿和磁盘字节保持。

```sh
python3 tests/TeXeed.Mac.Tests/source_clipboard_native/run.py \
  --keyboard-context --baseline e753bfb --measure 7 \
  --bridge /绝对路径/TeXeed.Mac.Bridge
```

构建 106 与候选共用相同的优化 AppKit 夹具，应用禁止激活，窗口完全透明且不与显示器相交。预热一对后顺序交错采七对。两版均用临时命名剪贴板。打开菜单时记录从输入分发至 `NSMenu.didBeginTrackingNotification` 的耗时，记录输入返回后等待 45 ms 再布局的耗时。夹具在菜单跟踪开始后等待约 22 ms，再关闭菜单并调用指定命令。菜单未打开时没有可比较的打开耗时，记录为 `null`。净在用堆用 `malloc_zone_statistics` 与动作前的读数相减，包含 AppKit 的菜单和夹具开销；控件计数区分菜单的命令和留在正文的视图。 [逐次样本](appkit.json)
