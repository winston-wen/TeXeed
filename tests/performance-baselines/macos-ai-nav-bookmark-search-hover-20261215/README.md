# 对齐搜索框悬停和书签翻页后的行边界

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 380。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

深浅两套 BOOKMARK_CAPTURE 对照均通过。旧版第 5 行宽 319.68，高 39.5，滚轮后第 4 行高 39。两处现均为 318 × 39.29。同步布局使四次翻页配对增加 0.451 ms，含延迟增加 0.842 ms，未增加可见控件。查找栏浏览器回归通过。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 327.102 | 327.361 | -2.188  |
| restNetHeap | 7771712 | 7783824 | 19536  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 11.013 | 10.811 | -0.14  |
| openSettledMs | 72.343 | 72.581 | -0.51  |
| openSettledHeap | 1559040 | 1531664 | -22192  |
| panelControls | 31 | 31 | 0  |
| filterMs | 9.926 | 11.046 | 0.6  |
| filterSettledMs | 72.17 | 74.625 | -0.228  |
| filterHeap | 495024 | 518304 | 14624  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.021 | 0.473 | 0.451 ↑ |
| pageSettledMs | 62.932 | 63.521 | 0.842  |
| pageHeap | 442000 | 393376 | 91488  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.237 | 0.23 | -0.01  |
| tableCommitSettledMs | 45.327 | 45.284 | -0.042  |
| tableCommitNetHeap | -314736 | -313056 | -9264  |
