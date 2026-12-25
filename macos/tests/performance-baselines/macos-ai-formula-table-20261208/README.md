# AI 表格公式与重复框选

同一份[系数数组 Markdown](../../TeXeed.Mac.Tests/ai_formula_table_native/fixture.md)在 KUMA 正式 Windows 版 0.6.23 和 Mac 原生阅读区对照。WPF 外窗宽 480 和 880 DIP，系统外框扣除 13 DIP，故 AppKit 独立 AI 面板用 467 和 867 点。比较相同的 332 和 732 点表格视区。[Windows 实测](kuma.json)

WPF 测量列宽时，一个行内公式盒在单元格文本范围中贡献一个空格，另加该盒的实际排版宽度。两端三列宽度、横轨边界和滑块大小逐项核对。窄窗滚到最右后四条短公式完整可见。Mac 浅色和深色的实际墨迹对照 KUMA，使用 2× 像素截图；断行测试另核对公式盒的逻辑位置。首行和末行由单元格文字基线约束，两个边界之间的纯 TeX 行使用 TeX 自己的基线。18 项和式分三行，36 项和式在第 8、15、22、29 项后换行。窄窗口最右端由横向视区边界裁掉长式行首，回滚 22 点后五行可见。加括号的不可拆公式超过 360 点时，单元格仍给它完整的排版宽度。

AppKit 探针先将焦点置于主输入框，模拟从表头到末行的原生拖选，再从已有选区内拖出「数数」，两次拖选后焦点留在表格，横纵滚动偏移不变。首次复制包含四行及末行的公式源码，旧会话和发送草稿逐项核对。构建 175 的探针在相同鼠标事件序列中等到 22 秒超时，未返回选区。原型通过 Chromium 鼠标输入复测跨行拖选与后继编辑。Mac 探针运行在锁屏下的隔离 AppKit 窗口。

```sh
python3 tests/TeXeed.Mac.Tests/ai_formula_table_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge --output artifacts/ai-formula-tables \
  --baseline e8572eb8 --pairs 7
node prototypes/ai-chat-v02/two-tables-viewport-browser.test.cjs
node tests/performance-baselines/macos-ai-formula-table-20261208/measure-browser.cjs
```

## 同机性能

Apple Silicon、macOS 27.2.1，以相同的 TeX Live、原生桥和两档面板宽度在修改前后各预热一次、交错七对。重新排版两个宽度的同步耗时配对中位差为 +0.079 ms，冷开表至 TeX 排版就绪 −2.529 ms，包含异步布局和轨道闲置的整段 −1.398 ms，净活堆 −5,328 B，可见视图 68→67、可见控件 23→22。净活堆包含框架缓存。旧版无法完成本夹具的连续拖选，七对选用两版都能完成的冷开表、变宽与滚到最右对照。[同机原生数据](native-paired.json) · [回归坐标与选区](native-geometry.json)

同一份表在本机 Chromium 上也测七对。同步渲染的配对中位差 +1.00 ms，两帧内渲染 +5.00 ms，窄窗横向滚动两帧 +0.90 ms，可见控件均为 22。同步增加来自测量已排版的公式片段再写列宽。V8 采样估计的配对中位差为 +5,496 B，七对跨越 −22,096 到 +40,664 B，包含回收对象和驱动范围内的其他操作。[浏览器样本](browser-paired.json)

[混合练习表回归](../../TeXeed.Mac.Tests/ai_reader_interactions_native/)在模拟滚动前发送 AppKit 的滚动开始通知后能加载第二张表，两版普通单元格选字均无位移。它在构建 175 和 176 均停于第一张混合表的横向滚动条断言；该混合表的后续练习解锁流程未由此脚本覆盖。公式矢量专项重跑，通过独立 PDF 渲染及绘图命令检查。
