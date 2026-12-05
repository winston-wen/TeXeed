# macOS 源码查找和替换

`main.tex` 和 `other.tex` 是 Windows TeXeed 0.6.20 `2235abb` 和 Mac 共用的夹具。`manifest.json` 记录文件摘要及用于数字和命名捕获组的表达式。`windows-2235abb.json` 记录 WPF 原版的原生菜单、键盘和鼠标事件，以及 800 和 300 DIP 下的编辑区尺寸。Windows 的 `--find-only --offscreen` 专项与隔离窗口操作均通过。

```sh
fixture=tests/performance-baselines/macos-source-find-replace-20261205
python3 tests/TeXeed.Mac.Tests/source_search_bridge/run.py --fixture "$fixture" --bridge "$BRIDGE"
python3 tests/TeXeed.Mac.Tests/source_find_native/run.py --fixture "$fixture" --bridge "$BRIDGE"
python3 "$fixture/measure.py" --bridge "$BRIDGE"
```

性能测试在同一台 Apple M6、macOS 27.2.1 主机上使用实际 AppKit 控件。进程打开 800 × 600 点的隔离窗口，选中 `cat` 后打开替换栏。预热一组，按顺序交替采七对独立进程。统计同步创建及排版，再等 175 ms 让高亮和异步布局完成。堆读数取 AppKit 进程净在用字节，包括系统缓存。旧版原生查找栏在该操作后没有预填选区，也没有高亮夹具中的五个匹配。
