# 项目全文搜索跨平台复验

三份夹具均为合成资料。Windows TeXeed 0.6.20 `2235abb` 与 Mac 使用相同的 `main.tex`、`other.tex` 和 `extras/unlisted.tex`。`manifest.json` 记录文件摘要。Windows 在隔离窗口向原生控件发送鼠标和键盘消息，记录查询、结果行位置、已加载文件范围、未保存编辑和跳转目标。Mac 从 AppKit 原生搜索框和结果列表复现这些操作，并切换项目检查延迟结果的归属。

```sh
fixture=tests/performance-baselines/macos-project-search-20261205
python3 tests/TeXeed.Mac.Tests/project_search_native/run.py --fixture "$fixture" --bridge "$BRIDGE"
python3 tests/TeXeed.Mac.Tests/project_search_native/run.py --fixture "$fixture" --bridge "$BRIDGE" --measure
```

性能以 Mac 构建 33（a72f007）为基准。同一台 Apple M6、macOS 27.2.1，以独立进程打开相同项目。在原生搜索框输入 `cat` 并等待两条结果完成布局。两版交替运行一轮预热与七对采样。同步时间覆盖输入事件和回调，稳定时间包含桥接、延迟调度和 AppKit 布局。净在用堆只统计应用进程，可见控件取侧栏当时显示的控件。
