# 对齐书签排序菜单尺寸并解除空结果裁切

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 388。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

KUMA 菜单为 120 × 53.92，AppKit 子窗口为 120 × 54，内部行实测 118 × 25.96。原型空列表时检查第二项底边命中。过滤配对增加 0.745 ms，翻页减少 0.050 ms，控件数相同。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 322.293 | 323.047 | 7.863  |
| restNetHeap | 7789952 | 7785120 | -4432  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.539 | 10.736 | 0.113  |
| openSettledMs | 74.831 | 75.07 | 0.221  |
| openSettledHeap | 1526688 | 1529248 | 1424  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.45 | 10.893 | -0.467  |
| filterSettledMs | 73.948 | 75.639 | 0.745  |
| filterHeap | 526096 | 517968 | 4544  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.606 | 0.695 | 0.011  |
| pageSettledMs | 64.668 | 64.653 | -0.05  |
| pageHeap | 214736 | 213824 | 8736  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.229 | 0.233 | 0.0  |
| tableCommitSettledMs | 40.294 | 40.281 | -0.013  |
| tableCommitNetHeap | -318272 | -308544 | 6160  |
