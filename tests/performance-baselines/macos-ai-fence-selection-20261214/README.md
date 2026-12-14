# 围栏代码的选区与复制

用[围栏夹具](../../TeXeed.Mac.Tests/ai_fenced_code_native/fixture.md)提问「验证围栏」。KUMA 运行 WPF 0.6.39（300c159f），面板 876 × 727，偏移 0。[选区矩形](kuma.json)从 CaretElement 的矢量路径分解得到，记录相对阅读口的左、上、宽、高，单位为 DIP。[复制内容](copies.json)按 CopyForClipboard 输出记录。七次选择的顺序如下。

1. Python 首字至末字，不含末尾换行。
2. 从 result 的首字到 return 末字，跨过一个空行。
3. 第二行开头的四个空格。
4. 第三行的换行符。
5. 从乙段的「在」选至「丙段」结束，经过 Python 块。
6. 第一块 TeX 全文，不含末尾换行。
7. 末块前 160 字符，跨过软折行，不选中换行符。

[原生测试](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py)使用 --mode fence-selection，记录选区绘制前的实际路径并通过独立粘贴板复制。与 80cb3eba 使用同一探针，--measure 7、--baseline-executable 指向旧探针，预热一对再交错测七对。首对实测见 [313](baseline.json) 和 [314](candidate.json)。[配对数据](metrics.json)依次记录七次同步选择和绘制毫秒、含复制和每次等待 30 毫秒的总毫秒、净在用堆字节、可见视图数和控件数。

[原型测试](../../../prototypes/ai-chat-v02/fenced-selection-browser.test.cjs)对每组范围分别做正反选择，等待两帧，读取矢量裁切路径及内存复制结果。[性能样本](browser.json)预热一对，交替测七对。依次为总毫秒、主线程毫秒、回收前后 JS 堆净变化字节、可见可聚焦元素和 Nodes。堆变化包含样式缓存与测试读数，无法由此推算累计分配量。

[450 × 727 的 KUMA 矩形](kuma-450.json)使用相同选区和复制结果，记录相对文档开头的位置。原生 --mode fence-narrow 在最后一组选区前向下滚动 160 点，使五行都可见。两档宽度下的末块第一行分别折成 89＋71 和 37＋37＋37＋37＋12 字符。Mac 使用 23 点行距，WPF 为 22.9967 点，至窄栏末行的纵坐标相差约 0.037 点。原生两档矩形分量误差分别限制在 0.03 和 0.04 点以内。
