# 区分关系图空白处与节点的焦点

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

先完成分栏布局并核对测试点在视口中，再测悬停、单击、键盘和重新打开。复用耗时中位减少 0.347 ms，净堆多 1072 字节，沿用同一个滚动区，未新增控件。

| 指标 | 历史参照 | build 391 | build 392 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.5992 | 3.2523 |
| heapBytesAtSettling | 41632 | 31424 | 32496 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
