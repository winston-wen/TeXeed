# 源码文末的可滚动范围

Windows 原版 `2235abb` 允许滚过源码文末。原版 `ExistingFollowTests.cs` 在真实源码滚动到最大值后核对最后一物理行在视口顶部四分之一内、视口跟随指向该行且光标不动。Mac 只对打开的原始源码增加此滚动范围；Markdown 原位编辑保持本来的内容范围。不为单个不折行的短行新增滚动条。

AppKit 原生用随仓库分发的浅色 `ResearchNote/main.tex`，保留 UTF-8 LF、末尾换行和原先的选区。分别使用 625×650 及 320×300 点的传统滚动轨、625×650 点的叠加滚动轨。向实际源码第一响应者发 AppKit 的 `scrollToEndOfDocument:` 命令，检查最后空物理行、源码视口来源行、真实 NSScroller 布局、启用、滑块归一化值、选区及文件字节。夹具另外核对窄窗恢复导航位置、显式查找的居中、关折行时的横轨、单行及 Markdown 原位到源码再还原。没有用物理设备拖滚动块。

```sh
python3 tests/TeXeed.Mac.Tests/source_end_scroll_native/run.py \
  --project examples/ResearchNote --baseline e753bfb --pairs 7
```

两版窗口禁止激活且不在任何显示器上。开始计时前等待初次实际布局，原生命令返回后等待 45 ms 并完成挂起布局。统计同步耗时、稳定时间、净堆在用量及可见原生视图和控件。AppKit 的滚动条属于文档几何；新增的滚动区域没有独立的按钮或交互状态。

[逐次样本](appkit.json)
