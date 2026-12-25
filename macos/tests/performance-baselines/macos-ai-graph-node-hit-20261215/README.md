# 校准关系节点透明角命中和指针退出

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

圆角节点按完整矩形命中。离开画布清空提示并释放手形指针。核对四角、左侧界外一点和重新悬停。复用原有指针跟踪区域。

| 指标 | 历史参照 | build 396 | build 397 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.2776 | 3.5433 |
| heapBytesAtSettling | 41632 | 7744 | 31504 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
