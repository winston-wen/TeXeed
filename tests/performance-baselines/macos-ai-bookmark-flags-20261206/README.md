# AI 阅读区书签旗

[原生复测](../../TeXeed.Mac.Tests/ai_bookmark_flags_native/run.py) 以两轮会话为夹具。第一轮保存八条标签，涵盖提问首行和次行、同一行的两个回答选区、行间公式、表格格和另一节。第二轮含三十段短文本，供滚出视口。未发送主草稿为「保留主输入草稿」。

Windows 的书签旗绘制在 Markdown 阅读视图左侧。原版源码将路径原点放在视图起点前 16 DIP，提问首行前 32 DIP。正文相对视图起点内缩 5 DIP。原版补查实际字形与旗的位置后，普通旗的路径原点相对来源文字左上角为 (−21, +2) DIP，提问首行为 (−37, +16) DIP。旗为 1.25 DIP 的空心路径，相邻旗纵坐标相差不足 8 DIP 时合并。 [原版追加读数](windows-2235abb.json) · [原版旗绘制](../../../src/TeXeed.App/Controls/AiBookmarkMarkerLayer.cs)

Win11HyperV 原版 `2235abb` 在 820 和 620 DIP 宽均得到两枚提问旗和四枚回答旗。折叠首章后留一枚回答旗，删除 Alpha 后同一行的 Gamma 标签及该行旗保留。Windows 两种截图途径均得到纯色图，实际数量从 WPF 绘制层读取，图形笔宽及定位公式来自源文件。 [原版运行记录](windows-2235abb.json)

Mac 用一层现有的阅读区绘制轮号、分隔线和书签旗。测试用真实 TextKit 字形矩形作为位置基准，在 820 和 620 点核对六枚旗与像素。普通旗路径原点为 x=35，提问首行为 x=19，完整描边在视口内。横向空间比偏移更窄时，将原点限制在视口左边界。另核对同一行去重、关闭和展开标题、滚动出视口、普通指针命中、选区和主草稿。截图和临时日志随测试写入 `artifacts/`。 [Mac 像素与几何读数](native.json)

兼容样本将公式条目换成旧原版保存格式，使用实测引文 `$$a+b\tag{1}$$`、原始回答的 SHA-256 和示例 TextPointer 偏移。其余条目沿用 Mac 保存格式。两份样本绘制六枚旗，位置一致。 [旧公式标签复测](legacy-formula.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_bookmark_flags_native/run.py --bridge /path/to/TeXeed.Mac.Bridge --compare 9d00eda --diagnose
```

性能比较在同一 Apple M6、macOS 27.2.1，Release 原生优化编译，样本来自横向位置校准前。两边读取同一份已保存标签的会话，等待行间公式完成渲染，从相同位置跳到最后一页，再返回并从 820 点缩到 620 点。读取交互刚结束及等待 50 ms 后的结果，计时扣除固定等待。进程在用堆读数包含阅读区布局及 AppKit 缓存。基线保留书签数据，画面无旗。预热一对后交错采七对。`--diagnose` 每对再用同候选关闭旗的定位和绘制，保留会话和书签条目。 [完整量测](performance.json) · [等公式排版前的早期样本](early.json)
