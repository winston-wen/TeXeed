# 合并关系图共线线段并回归预览阅读位置和重试按键

KUMA Windows 0.6.42。Mac Apple M6，ai_relations_native，Swift 探针无 -O，1280 × 795，预热两次后记录七次复用打开。堆为 500 ms 后净在用字节，无法代表累计分配。历史列取 [早期同类夹具](../macos-ai-relations-20261205/)逐次运行中位数中的最小值，系统和控件版本有变化。另测原生 --verify-geometry 和原型 branch-navigation-browser。

按 KUMA 0.6.42 的绘制结果合并相交的同列竖线，保留每条有向边的水平段和箭头。三条分支验证两条竖线，x=74 的线段从 51 到 285。按图结构变化计算，重绘复用。独立复测 399 和 400 的打开中位为 3.166 和 3.173 ms，500 ms 净堆分别为 36288 和 31168 字节，可见控件均为 31。重开项目核对前后台 PDF 和状态栏、跨栏改名与草稿。14 页 PDF 在 1.8 倍缩放下快速切换 12 次保持第 11 页。中止和 HTTP 400 后核对重试单按、重复和松开空格，保留点击与 Enter。

| 指标 | 历史参照 | build 399 | build 400 |
|---|---:|---:|---:|
| synchronousMilliseconds | 3.0531 | 3.2509 | 3.1992 |
| heapBytesAtSettling | 41632 | 31680 | 31552 |
| visibleControls | 32 | 31 | 31 |
| visibleViews | 108 | 106 | 106 |
| retainedGraphs | 1 | 1 | 1 |
