# 限定书签浮球的圆形命中区域

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 385。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

核对圆周四端、5 和 5.5 DIP 对角线位置，原型同步圆形裁剪与深浅色。控件数不变，展开及翻页配对分别增加 0.639 和 2.452 ms。原生圆形光标区按每个背衬像素行登记，2× 屏幕最多 72 行。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 322.051 | 323.937 | 0.46  |
| restNetHeap | 7779712 | 7781856 | -2048  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.758 | 10.518 | 0.04  |
| openSettledMs | 74.559 | 75.043 | 0.639  |
| openSettledHeap | 1536576 | 1533056 | -8880  |
| panelControls | 31 | 31 | 0  |
| filterMs | 10.747 | 10.966 | 0.573  |
| filterSettledMs | 73.643 | 80.419 | 2.697  |
| filterHeap | 512624 | 524080 | 21936  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.42 | 0.407 | -0.013  |
| pageSettledMs | 64.473 | 65.482 | 2.452  |
| pageHeap | 397824 | 387424 | 9152  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.239 | 0.234 | -0.0  |
| tableCommitSettledMs | 45.321 | 45.315 | -0.013  |
| tableCommitNetHeap | -314416 | -311632 | 5392  |
