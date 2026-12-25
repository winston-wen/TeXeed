# 按关系图滚动位置选择左键焦点

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

双栏右侧的关系图在顶部按左键进入预览分隔条，水平偏移保持 16。滚动到纵向 96 后左键从 32 回到 16，仍聚焦图形。仅按键时查找所属分栏。

| 指标 | 历史参照 | build 394 | build 395 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.3996 | 3.4764 |
| heapBytesAtSettling | 41632 | 31488 | 31296 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
