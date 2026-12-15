# 对齐书签移除键和操作后焦点

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 379。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

原生清空选择后聚焦 ×，用 Enter 移除，重开核对只少目标书签。原型选择后从 × 按 Enter 只跳转，再对临时书签按空格核对数量和焦点。首开与翻页配对 +0.09、+0.975 ms，过滤 -3.513 ms，控件数不变。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 324.745 | 325.642 | 0.481  |
| restNetHeap | 7765056 | 7777328 | 4928  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 11.226 | 10.86 | -0.291  |
| openSettledMs | 75.077 | 74.678 | 0.09  |
| openSettledHeap | 1559104 | 1540160 | -11520  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.142 | 11.388 | -0.201  |
| filterSettledMs | 77.163 | 73.224 | -3.513  |
| filterHeap | 505328 | 529984 | 36448  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.023 | 0.021 | -0.002  |
| pageSettledMs | 61.734 | 63.514 | 0.975  |
| pageHeap | 279184 | 270448 | -16672  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.232 | 0.229 | -0.011  |
| tableCommitSettledMs | 43.73 | 36.482 | -5.857  |
| tableCommitNetHeap | -309008 | -306832 | -4336  |
