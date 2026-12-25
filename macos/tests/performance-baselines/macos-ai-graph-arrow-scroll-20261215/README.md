# 会话关系图的横向按键滚动

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

窄栏 0 → 16 → 0，随后上下键依次揭示至 22、64、106。耗时中位增加 0.046 ms，净堆增加 26640 字节。新增逻辑只在方向键路径运行，复用测量不触发它，保留关系图和可见控件数量未变。

| 指标 | 历史参照 | build 390 | build 391 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.5532 | 3.5992 |
| heapBytesAtSettling | 41632 | 4784 | 31424 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
