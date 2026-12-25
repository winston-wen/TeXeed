# AI 阅读滚动轨及局部输入

macOS 0.6.21 构建 127。[KUMA 原版几何、实际颜色与输入路径](../windows-ai-composer-2235abb6/scroll-rails.md)。AppKit 阅读轨用原生滚动视图和矢量边界绘制滑块，不加载图片。正文竖轨 14 点始终留出，未溢出时不绘制滑块；公式、表格和公式浮窗的横轨有溢出才出现，高 12 点。滑块铺满轨宽／高，圆角 2 点，最短 24 点。点空轨移动一个视口，按住 500 ms 后约每 46 ms 重发，松手停止。普通滚轮走外层，正文嵌套公式和表格的非精准横向滚轮一步 48 点；Mac 精准设备沿用实际距离。公式浮窗不响应滚轮，拖动或单击自己的轨道不移动底下正文或公式号。

每个轨只跟踪自己的滚动方向，末次移动后 500 ms 回到静止。在同一 AppKit 滑块上分别采深／浅主题，读到如下中心 sRGB（窗口合成时末位取整与 KUMA 最多相差 1–2）；点一次实际移动 517.5 点，等于该 Mac 夹具视口，长按连续共 5,175 点，375 ms 时仍处于滚动态、550 ms 时恢复。鼠标指针的箭头、长按、拖动和批注范围另外核对。原型 Chromium 用可见的轨截图、实际点击、长按和 Shift+滚轮验证，短会话仍保留 14 像素槽、无滑块；保持输入稿。公式预览用真实拖动、两种滚轮事件，导出的矢量 PDF 没有图像对象。

| 主题 | 轨道 | 静止 | 悬停 | 滚动 |
| --- | --- | --- | --- | --- |
| 暗 | `#312A2A` | `#776241` | `#A18D6B` | `#C7A45C` |
| 亮 | `#F5F7F8` | `#3383E0` | `#4D82C4` | `#6CA5E6` |

## 同机对照

Apple M6、macOS 27.2.1；构建 126（`8e50fd2f`）与 127 同一三表格读区，预热一对、交错七对。分配项是净在用堆。范围内可见视图 13，NSControl 3，两版相同。

| 阶段 | 126 中位 | 127 中位 | 配对差中位 |
| --- | ---: | ---: | ---: |
| 读取并布局 | 326.89 ms | 318.57 ms | −8.39 ms |
| 表格选区同步 | 3.58 ms | 3.68 ms | +0.13 ms |
| 含延迟的重复定位、选择、提示开合 | 2326.52 ms | 2331.80 ms | +16.45 ms |
| 净在用堆 | 9,892,256 B | 9,842,496 B | −59,024 B |

最后一项时间差的单对范围 −26.47 至 +30.33 ms，含多处固定等候及排队调度。滚动状态只有可见且发生位移时等待一次恢复，不增加常驻计时器或控件。不能仅用这批数据断言相同的累计分配或绘制成本。

冷读区另按同一 11 轮夹具复测 72 个 AppKit 输入，七对停手后位移均为 0；同步累计配对差 +0.38 ms（约每次 +5 µs），含排队差 +18.28 ms（单对 −13.07 至 +27.19 ms），净在用堆差 −236,736 B，可见控件均为 1。同步变动包含按真实位移更新轨道状态、安排恢复及标记绘制的成本；延迟包含运行循环定时器及其调度波动，不把两者误当成同一指标。 [冷读滚动配对](native-wheel-paired.json)

[AppKit 颜色及翻页样本](native-paint.json) · [原型颜色及翻页样本](browser-paint.json) · [公式悬浮预览](native-equation-preview.json) · [阅读交互配对](native-paired.json)

```bash
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py --bridge "$bridge" --rail-paint
python3 tests/TeXeed.Mac.Tests/ai_history_equation_native/run.py --bridge "$bridge"
node prototypes/ai-chat-v02/reading-rail-browser.test.cjs
```
