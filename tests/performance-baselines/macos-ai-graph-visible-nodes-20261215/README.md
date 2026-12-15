# 按重绘范围定位关系节点并保留箭头边缘

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

用 54 DIP 节点高度和 78 DIP 行距确定需绘制的行，计入焦点框外缘及箭头两翼。覆盖上缘只有半点的重绘和画布外空范围，不新建节点视图。

| 指标 | 历史参照 | build 398 | build 399 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.5284 | 3.2509 |
| heapBytesAtSettling | 41632 | 31440 | 31680 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
