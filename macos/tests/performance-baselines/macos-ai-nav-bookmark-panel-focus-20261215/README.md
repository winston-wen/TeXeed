# 补齐书签弹层无匹配时的焦点顺序

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 377。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

原生重开后按 Tab 经过搜索和排序，原型核对阅读区落点。一次前台变化后单独完整复测，首开、过滤配对 -1.437、-0.147 ms，翻页 +1.633 ms，控件数不变。两版夹具均报告约束常量超限警告，尚未定位来源。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 320.155 | 319.727 | -1.904  |
| restNetHeap | 7775392 | 7781584 | 5712  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.492 | 10.441 | 0.054  |
| openSettledMs | 73.461 | 71.609 | -1.437  |
| openSettledHeap | 1547296 | 1536960 | -6272  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.043 | 10.734 | -0.427  |
| filterSettledMs | 73.953 | 76.633 | -0.147  |
| filterHeap | 510416 | 518432 | -9824  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.021 | 0.021 | -0.0  |
| pageSettledMs | 63.136 | 64.642 | 1.633  |
| pageHeap | 461408 | 456592 | 132944  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.228 | 0.224 | -0.003  |
| tableCommitSettledMs | 45.308 | 45.306 | 0.001  |
| tableCommitNetHeap | -309280 | -313728 | -7520  |
