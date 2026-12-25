# 按会话字体和主题绘制书签排序选项

KUMA Windows 0.6.42。Apple M6、ai_bookmark_shelf_native 八条书签夹具，优化编译，使用同一桥接，双方开启键盘回归，预热一对后交替七对。旧版为 build 389。Settled 列含 60 ms 等待，确认含 40 ms。Heap 是在用字节差，不是累计分配。对照 [build 289](../macos-ai-bookmark-rows-20261213/) 首次打开 9.196 ms，含延迟 73.535 ms。另跑原型 bookmarks.test.cjs 和 hierarchical-bookmarks.test.cjs。

深浅主题 PDF 检查 12 DIP 文字、原点和矢量输出。预热前台切换打断两次，重新预热并完成七对。此前另有焦点、正文位置断言偶发失败，保留原断言。正式测量打开配对增加 0.056 ms，翻页增加 1.188 ms，控件数量相同。

| 指标 | 旧版中位 | 本版中位 | 配对差中位 |
|---|---:|---:|---:|
| openMs | 325.642 | 329.906 | 6.496  |
| restNetHeap | 7747664 | 7750800 | 3136  |
| restControls | 20 | 20 | 0  |
| openPanelMs | 10.645 | 10.693 | 0.073  |
| openSettledMs | 75.014 | 75.045 | 0.056  |
| openSettledHeap | 1578864 | 1573312 | 5216  |
| panelControls | 31 | 31 | 0  |
| filterMs | 11.211 | 11.256 | 0.059  |
| filterSettledMs | 74.691 | 74.311 | -2.387  |
| filterHeap | 486512 | 476096 | 1664  |
| emptyControls | 23 | 23 | 0  |
| pageMs | 0.645 | 0.688 | 0.04  |
| pageSettledMs | 62.779 | 64.044 | 1.188  |
| pageHeap | 200336 | 203616 | 5696  |
| pageControls | 34 | 34 | 0  |
| tableCommitMs | 0.239 | 0.235 | -0.003  |
| tableCommitSettledMs | 39.502 | 40.301 | 0.768  |
| tableCommitNetHeap | -84592 | -71248 | 3024  |
