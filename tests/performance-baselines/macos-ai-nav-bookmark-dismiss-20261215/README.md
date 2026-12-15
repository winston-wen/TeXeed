# 修复点击导航栏时书签弹层的关闭顺序

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 386。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

原生应用事件分发和原型均核对顶部空白处点击。打开配对增加 1.655 ms，过滤减少 1.893 ms，不新增监听器及可见控件。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 327.849 | 323.431 | -1.877  |
| restNetHeap | 7782656 | 7785184 | 7760  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.533 | 10.828 | 0.161  |
| openSettledMs | 74.279 | 75.395 | 1.655  |
| openSettledHeap | 1535056 | 1528560 | -12752  |
| panelControls | 31 | 31 | 0  |
| filterMs | 10.664 | 10.494 | 0.075  |
| filterSettledMs | 73.527 | 71.71 | -1.893  |
| filterHeap | 532800 | 532800 | 512  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.409 | 0.396 | 0.003  |
| pageSettledMs | 64.47 | 64.459 | -0.822  |
| pageHeap | 584224 | 230448 | -150736  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.239 | 0.239 | 0.003  |
| tableCommitSettledMs | 45.314 | 45.325 | 0.333  |
| tableCommitNetHeap | -315360 | -313408 | -672  |
