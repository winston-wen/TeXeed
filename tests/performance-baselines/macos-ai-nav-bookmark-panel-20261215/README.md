# 按浮球逻辑位置停靠书签面板

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 374。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

八条书签夹具使用 build 374 已验证的探针作基线。原生检查左侧停靠与拖动重开，原型测左下角贴底、横坐标 44。首次打开含等待配对 -0.659 ms，翻页 +3.566 ms，未持续增加。历史首次打开更快，当前可见控件数相对基线不变。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 324.835 | 325.359 | -1.178  |
| restNetHeap | 7777872 | 7780288 | 5152  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.695 | 11.631 | -0.111  |
| openSettledMs | 74.128 | 74.725 | -0.659  |
| openSettledHeap | 1495344 | 1501456 | 48  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.225 | 10.362 | -0.261  |
| filterSettledMs | 73.663 | 73.841 | 1.677  |
| filterHeap | 526272 | 545728 | 20368  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.022 | 0.021 | 0.0  |
| pageSettledMs | 64.087 | 64.159 | 3.566  |
| pageHeap | 270736 | 445920 | -7936  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.236 | 0.23 | -0.007  |
| tableCommitSettledMs | 45.29 | 45.302 | -0.009  |
| tableCommitNetHeap | -315424 | -306352 | 9072  |
