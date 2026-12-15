# 矮窗口中允许滚动整个书签面板

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 376。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

高度 176.71 时外层可见 150.71，宽 14 的滚动条可移至 67.45 的底部。原型验证小高度和正常搜索尺寸。一次旧版夹具启动超时，使用同一对程序重新完整测量。首开含延迟 -0.93 ms，净堆增加约 7 KB，新增两层裁切与内容容器，常规可见控件数未变。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 322.036 | 323.146 | 2.816  |
| restNetHeap | 7777376 | 7781776 | 3056  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.439 | 10.445 | 0.17  |
| openSettledMs | 74.557 | 73.665 | -0.93  |
| openSettledHeap | 1525840 | 1526992 | 7296  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.009 | 11.146 | 0.212  |
| filterSettledMs | 74.809 | 80.075 | 1.237  |
| filterHeap | 498992 | 521328 | 22160  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.021 | 0.022 | 0.001  |
| pageSettledMs | 62.467 | 64.1 | 2.371  |
| pageHeap | 447760 | 283360 | -30272  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.226 | 0.229 | -0.003  |
| tableCommitSettledMs | 45.305 | 45.319 | 0.02  |
| tableCommitNetHeap | -313376 | -315504 | 2448  |
