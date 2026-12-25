# 对齐书签行和移除按钮的键盘遍历

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 378。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

原生和原型逐步断言正向与反向目标，空列表继续直接进入阅读区。首开与过滤含延迟配对 -0.617、-4.66 ms，翻页 +0.011 ms，可见控件未增加。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 323.041 | 331.54 | 4.136  |
| restNetHeap | 7776736 | 7779408 | -960  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.613 | 10.699 | 0.278  |
| openSettledMs | 73.643 | 72.115 | -0.617  |
| openSettledHeap | 1550848 | 1528864 | -16624  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.661 | 10.654 | -0.646  |
| filterSettledMs | 81.717 | 76.805 | -4.66  |
| filterHeap | 513472 | 515104 | 11536  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.022 | 0.022 | 0.0  |
| pageSettledMs | 64.075 | 64.084 | 0.011  |
| pageHeap | 478304 | 278256 | 3552  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.238 | 0.241 | 0.013  |
| tableCommitSettledMs | 45.342 | 45.32 | -0.033  |
| tableCommitNetHeap | -308160 | -304064 | 2704  |
