# AI 表格右键与横轨菜单

KUMA 正式 Windows 版 0.6.23 和 Mac 使用同一份[系数数组表](../../TeXeed.Mac.Tests/ai_formula_table_native/fixture.md)及 332 点表格视区。普通单元格在按下时取得焦点，按下旧选区内保留选区，按到旧选区外先收起。无选区时在普通单元格松开则选中全表，横向滚到末端。公式在按下时就选中公式组。普通格或公式先压右键再压左键时，已有的选区随双键手势保留，任一键先松都不会打开菜单。

右键从表格拖出时在落点所在的回答正文或主输入框显示菜单。横轨有独立菜单，初始焦点在外层回答，松手选中全表且横向偏移保持原值。菜单初现后，移入有效菜单项再按 Esc 可关闭，并恢复原焦点与选区。KUMA 使用隔离桌面上的定向 Win32 消息，先移入菜单才进入 WPF 菜单模式。前台物理鼠标右击后不动指针就按 Esc 的路径未实测。Mac 在锁屏下用 AppKit 窗口和本地事件监视器投入原生指针事件，未测前台物理鼠标。[KUMA 参考](kuma.json)

横轨菜单的布局尺寸为 118 × 291.875 DIP，2× 原生窗口对齐后为 236 × 584 像素。七行命令依次显示，三条分隔线从弹窗左缘 35 点起。三档偏移下用鼠标执行全部七条命令，实际位移按点按位置、16 点步长或一个视区计算。普通复制把单元格串成多行，保留公式源码。全表追问仍得到原始 Markdown 分隔符、表头和公式。

```sh
python3 tests/TeXeed.Mac.Tests/ai_table_context_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge --output artifacts/ai-table-context \
  --before f6bc9a7d --pairs 7
node prototypes/ai-chat-v02/table-context-browser.test.cjs
node tests/performance-baselines/macos-ai-table-context-20261208/measure-browser.cjs
```

## 同机性能

Apple Silicon、macOS 27.2.1，两版各预热一次并交错七对。相同的 12 条输入序列，原生同步派发的配对中位差为 +13.772 ms，含延迟处理与横轨恢复的整段 +10.325 ms，净在用堆 +231,120 B。旧版在拖出表格时没有弹出落点菜单，并使用回答菜单代替横轨菜单。取双方均能打开回答菜单的前五项，配对中位差为 +4.271 ms 和 +106,576 B。这五项中新版有两次在右键释放时把宽表滚到末端，TextKit 会重新定位可见列。两版结束时可见视图均为 68、控件均为 23，菜单复用同一弹窗及可见行，按下时不用为表格构建菜单。堆样本包含 AppKit 和 TextKit 缓存，未把各调用栈单独拆分。[原生样本](native-paired.json) · [事件与滚动命令](native-events.json)

同机 Chromium 在相同表格上各执行四种右键交互，交错七对。含输入派发和两帧等待，配对中位差为 +0.069 ms，可见命令均为 8。V8 采样分配的配对中位差为 +1,336 B，样本有重叠，包含已回收对象和测试调度。[浏览器样本](browser-paired.json)

[混合练习表回归](../../TeXeed.Mac.Tests/ai_reader_interactions_native/)使用本机桥为对应 TeX 源码生成 SVG。旧夹具给三个短公式预置了宽 130.748 DIP 的同一图样。KUMA 用旧资源也测到第一、第三张表各溢出 7.594 DIP；真实公式下，两端仅第二张表有横轨。Mac 复测还验证了切换状态提示、搜索、表内公式预览、练习答案可靠提交与原位解锁。锁定状态下输入框仍可聚焦和选字，处于只读。提交与解锁按当前可见表格核对。[KUMA 混合表坐标](kuma-mixed.json)

另一个浏览器回答菜单专项在构建 176 与 177 均停于同一标题的指针样式断言，本次表格右键专项及两张表的框选、拖动与滚动回归通过。
