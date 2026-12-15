# 对齐关系图的鼠标滚轮步长

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

普通滚轮每格纵移 48 DIP，Shift 滚轮仍纵移，触控板保留连续滚动。固定横向偏移 32，纵向依次为 48、96、48、96。滚动复用原裁剪视图。

| 指标 | 历史参照 | build 392 | build 393 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.2523 | 3.1301 |
| heapBytesAtSettling | 41632 | 32496 | 31504 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
