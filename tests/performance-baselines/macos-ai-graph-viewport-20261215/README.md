# 对齐关系图空白处方向键滚动

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

KUMA 0.6.42 的外层滚动区从 (80,160) 按四个方向键分别移动 16 DIP，选择索引保持 12。原生逐键检查两轴位移和选择，原型复核左右键。复用原裁剪视图。

| 指标 | 历史参照 | build 397 | build 398 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.5433 | 3.5284 |
| heapBytesAtSettling | 41632 | 31504 | 31440 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
