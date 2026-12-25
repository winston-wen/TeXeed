# 激活关系图时按最新标题和分支刷新

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

浏览中暂存新关系，重新激活时比较节点和边。有变化才切回当前节点并归零视口。复用时沿用原画布，原生和原型分别核对改名及未变化的路径。

| 指标 | 历史参照 | build 395 | build 396 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.4764 | 3.2776 |
| heapBytesAtSettling | 41632 | 31296 | 7744 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
