# 矮窗口中按键盘焦点滚动书签弹层

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 387。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

380 × 220 面板中第二行和返回搜索框时外层偏移分别为 29.03 和 27.95 DIP。四次翻页增加可见性判断，同步配对增加 0.233 ms，含延迟增加 0.132 ms。控件数相同。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 323.23 | 323.528 | 0.238  |
| restNetHeap | 7784320 | 7788720 | 7552  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.677 | 10.716 | -0.237  |
| openSettledMs | 73.467 | 74.871 | 0.522  |
| openSettledHeap | 1535504 | 1529216 | -10000  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.002 | 11.046 | 0.127  |
| filterSettledMs | 77.316 | 74.771 | 2.219  |
| filterHeap | 507776 | 528464 | 19088  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.429 | 0.644 | 0.233 ↑ |
| pageSettledMs | 66.263 | 64.998 | 0.132  |
| pageHeap | 392592 | 395792 | -12544  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.242 | 0.246 | -0.01  |
| tableCommitSettledMs | 45.34 | 45.325 | -0.025  |
| tableCommitNetHeap | -302448 | -310912 | -5248  |
