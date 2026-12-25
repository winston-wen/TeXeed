# AI 阅读区横向容器和公式尾号

此处记录的是滚动条贴边前的布局。现行位置见 [0.6.27 滚动条贴边实测](../macos-ai-reader-edge-20261208/)。

macOS 0.6.21 构建 125。阅读区左右留 8／14 点；其中历史滚动控件右侧再留 8 点；最内层竖轨占 14 点，视口实宽为面板宽减 44。这些宽度在滚动与搜索开合前后不改变。普通正文、问题、已发送引文、表格仍以面板左侧 x=56 为首字或内容起点，分别用自己的右边距限制排版。行间公式内容从 x=128 开始，号码槽固定在面板右端以内 101 点，不与公式一起横滚。原型使用同样的横向容器。 [KUMA 原版坐标](../windows-ai-composer-2235abb6/reading-shell.md)

同一份 11 轮夹具，首轮已保存整理稿和移除该历史的原答在四档轮流缩放时，实际字形横向数据相同。使用 AppKit 的冬青黑体简体中文 W3、18 点，所得首「先」墨迹 [56.864,73.010]，与 KUMA 一致。以下是普通和整理后首行的实测正文行盒及实际字形：

| AI 栏宽 | 阅读外层 x／宽 | 历史 x／宽 | 视口 x／宽 | 竖轨 x／宽 | 正文行盒宽 | 首行字数 | 末字墨迹 x |
| ---: | --- | --- | --- | --- | ---: | ---: | --- |
| 520 | 8／498 | 8／490 | 8／476 | 484／14 | 385 | 21 | 417.530–432.758 |
| 860 | 8／838 | 8／830 | 8／816 | 824／14 | 725 | 40 | 758.810–775.676 |
| 876 | 8／854 | 8／846 | 8／832 | 840／14 | 741 | 41 | 776.666–793.298 |
| 970 | 8／948 | 8／940 | 8／926 | 934／14 | 835 | 46 | 867.530–882.758 |

公式在 970 点时实测 x=128、号码槽右端 x=869；620 点缩窄时为 x=128／519，恢复在原 x。横滚到末端，号码及相邻正文不动。原生宽公式实际核对了拖选、完整复制、批注、开分支与回源；原型核对了同样的横滚区域和标号。保留构建 111 以后窄栏完整的按钮文字。

只改变阅读高度时，不先用 AppKit 默认 17 点轨计算再覆盖成 14 点。旧的双重计算会在关临时状态行时短暂缩窄 3 点，TextKit 会跨行重新定位；现在只提交一次固定宽度。冷启动反滚、搜索、状态行关闭、流式增量和落盘时的原阅读位置均重新核对。当前 Mac 导航下的竖轨 y=38 点，KUMA 为 39.29 DIP；轨道墨迹状态与顶部控件垂直位置另验。Windows 在 520 DIP 的长轮暂时超宽时回复线裁剪到 x=484，该路径不计入 Mac 普通回复线右端 x=480 的吻合结果。

## 复测

```bash
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_cold_reader_native/run.py --bridge "$bridge" --mode geometry
python3 tests/TeXeed.Mac.Tests/ai_cold_reader_native/run.py --bridge "$bridge" --mode geometry --ordinary-first-turn
python3 tests/TeXeed.Mac.Tests/ai_reading_lanes_native/run.py --baseline 84d0be9c --pairs 7 --output artifacts/macos/reading-lanes
python3 tests/TeXeed.Mac.Tests/ai_display_formula_native/run.py --bridge "$bridge" --wide
node prototypes/ai-chat-v02/reading-lanes-browser.test.cjs
node prototypes/ai-chat-v02/display-formula-resize-browser.test.cjs
```

## 性能

Apple M6、macOS 27.2.1 的 Release 探针。固定隐藏 AppKit 容器、同一会话；两版先预热一对，再交错七对。每次先测 620 点，再测 430 点。测量包含 135 ms 后的实际布局及绘制，不把固定等待计入结果。另复测不画阅读覆盖层的分支，以区分绘制波动和布局成本。主要比较同环境构建 124；较早的 [历史最佳夹具样本](../macos-ai-reading-lanes-20261205/native-performance.json) 使用相同宽度和夹具，保留用于长期比较，其可见控件数量和当前不同。

| 宽度 | 124／125 初次布局中位 | 同步差中位 | 124／125 含延迟中位 | 延迟差中位 | 净在用堆配对差中位 | 可见控件 |
| ---: | --- | ---: | --- | ---: | ---: | --- |
| 620 | 8.04／7.72 ms | -0.33 ms | 11.98／12.68 ms | +0.25 ms | +5,216 B | 25 → 25 |
| 430 | 2.24／2.26 ms | -0.08 ms | 5.22／6.15 ms | -0.06 ms | -9,184 B | 25 → 25 |

关闭覆盖层绘制时，620／430 点的延迟配对差为 +0.15／−0.11 ms；未重现首次测量中的 620 点延迟抬升。620 点的布局路径净在用堆小幅增加，新增的是一层阅读容器及固定边距约束，未增加常驻工作或可见控件。窄栏净堆变化不稳定，数据不等同于累计分配。

[原生交错样本](native-paired.json) · [原生几何与实际字形](native-geometry.json) · [原型容器几何](browser-geometry.json)
