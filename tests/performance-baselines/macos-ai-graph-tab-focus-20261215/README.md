# 接通关系图到标签和分隔条的键盘路径

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

Shift+Tab 聚焦所在分栏的关系标签，Tab 进入侧栏分隔条，侧栏隐藏时选择可见的预览分隔条。原型仅有标签入口。仅在按键时查找现有控件。

| 指标 | 历史参照 | build 393 | build 394 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.1301 | 3.3996 |
| heapBytesAtSettling | 41632 | 31504 | 31488 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
