# AI 轮次折叠与收纳：行、分隔线及焦点

macOS 0.6.21 构建 141。对照 [KUMA Windows 0.6.20 原版（2235abb6）](kuma-fold.json)。合成夹具在 192 DPI、876／520 DIP、深色与浅色实测，Windows 不用其他机器。

- 折叠行从面板 x8 起，876／520 DIP 下宽 828／472，行高 28.125。正常行号的可见排版 x23.788，收纳两轮或三轮的组合号从 x8 起；两端均使用正文 18 DIP 字体。实际绘制轴为行顶加 20.8125。
- 分隔线高 1 DIP，在行内居中，顶为 13.5625，深色 `#443A36`、浅色 `#8C959F`。普通行从 x56 到面板右边距 40 的辅助线。首尾的「收纳」或收纳行的「展开」前面恰有 72 DIP 实线，之后为延伸到同一右边距的实线。命令的左右外边距各 3、内边距各 8、按钮宽 41.6、高 28.125；文字基线局部 18.8625，字号 12.8。组合号变宽时增加前列，不将提示压到原来的 x。原生探针分别读取真实命中框、字形原点和被绘制出来的水平线。
- 折叠行和组命令各自是原生可聚焦目标。普通行或发送时间单击只将焦点给阅读视口，不改变状态、不滚动；单击组命令不抢焦。双击才以该位置为锚展开、收起或切换成逐条折叠。键盘 Tab 从折叠行转往阅读正文，同一行 Enter 打开后聚焦发送时间；发送时间用空格折叠后聚焦新行；在「收纳」上按键后继续聚焦「展开」。已存在的鼠标和轮次回源流程分别验证。
- 回源只打开目标轮，把组内邻轮退回逐条折叠；仍保留独立草稿和已有组状态。真实桥的冷重开回归验证了存储。尚未核对所有显式回源入口的实际焦点是否匹配 KUMA 的触发链接；也未对齐 KUMA 冷开折叠行时从半裁切变为行顶的具体滚动行为。
- 标题标记沿用正文颜色和 0.5 em 的标题间隔；灰色折叠短语不承接层级标号的独立基线补偿。KUMA 原版在标题内直接使用公式引用时复现 WPF 嵌套 Hyperlink 错误并退出，故标题混排验证改用行内公式并把引用放正文；Mac 不复现崩溃。标题控件的键盘焦点另行验证。

## 同机性能

Apple M6、macOS 27.2.1。构建 140（`ea74a8b5`）与 141 在同一个 AppKit 面板按单行、逐条、两轮收纳和三轮收纳的相同顺序渲染，到 520 DIP 窄栏再等待 60 ms，一对热身、七对交错。实际 AppKit 响应者使用独立焦点探针核对。净堆为整个进程的前后在用差，不等于累计分配；测试窗口在屏幕外，不测系统前台启动时延。

| 指标 | 140 中位数 | 141 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 四种状态布局同步 | 29.804 ms | 34.732 ms | +3.417 ms |
| 含后续布局 | 91.526 ms | 94.995 ms | +2.985 ms |
| 净在用堆 | 2,744,480 B | 2,879,728 B | +126,576 B |
| 可见控件 | 23 | 29 | +6 |

七对净堆增量范围 +28,672～+174,080 B。全版本对比有真实行、组命令和时间焦点目标，新版只为可见区域创建，离开视口回收并复用，保留至多一个仍有焦点的目标。诊断版保持折叠绘制，仅不创建已展开轮的发送时间焦点。另一批同环境三组结果相对 140：诊断版可见 +2／净堆 +96,608 B，全量版 +6／+132,480 B。说明时间目标贡献一部分成本，不能将全部增量归于它。诊断版缺少需要交付的键盘目标，不作为产品。参见 [原生交错样本](native.json) 和[控件诊断](fold-surfaces-diagnostic.json)。

Chromium 159.0.8154.6 同一 30 轮夹具双击收纳，按 Enter 展开。七对同步、含两帧校正和 CPU 配对差分别 −0.70、+0.20、−0.959 ms；V8 采样差 −31,364 B，后续可见目标 6→6。[原型配对](browser.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_fold_geometry_native/run.py --baseline ea74a8b5 --pairs 7
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_turn_fold_native/run.py --bridge "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_heading_fold_native/run.py --bridge "$bridge"
node --test prototypes/ai-chat-v02/{turn-fold,heading-source-fold,reading-lanes,branching-return-fold,turn-revision,composer-grid}-browser.test.cjs

mkdir -p artifacts/fold-before
git archive ea74a8b5 prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts | tar -x -C artifacts/fold-before
node prototypes/ai-chat-v02/turn-fold-performance.cjs \
  artifacts/fold-before/prototypes/ai-chat-v02/index.html artifacts/fold-browser.json
```
