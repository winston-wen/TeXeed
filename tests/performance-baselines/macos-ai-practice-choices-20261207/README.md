# AI 练习单选与复选

macOS 0.6.21 构建 139。对照 [KUMA Windows 原版 0.6.20（2235abb6）](kuma-choice.json)，192 DPI、Ristretto、876×727 DIP 的合成练习。未在 Windows 使用其他主机。

- 选项是同一答复行内的输入控件。自身命中框之前留 3 DIP、之后留 10 DIP。三字单选框为 73×22.4 DIP，三字复选框为 74×23.4 DIP。Mac 第一、第二单选 x135.248／225.496，第一、第二复选 x135.248／226.496，与 KUMA 的 135.247／225.493、135.247／226.493 对应。文字以 18 DIP 冬青黑体简体 W3 和 IBM Plex Sans 排版，单选标签起点 x19、基线 y17.45，复选 x20、y18.45。实际首墨的 Mac 测量分别为 (19.875,2.125)、(20.500,3.375)，KUMA 为 (19.936,2.168)、(20.576,3.474)。
- 单选圆环局部 (1,1,12,12)，实点局部 (4,4,6,6)；复选方框局部 (0,4.7,14,14)，勾用原版的三点路径。没有截图资源或系统默认点阵控件。由实际 AppKit 绘制捕获确认正常、悬停、键盘焦点、选中及禁用的颜色。健全样本为深色：Windows 浅色和按住未释放时的模板色未实测。
- 实测范围内，方向键在同一行的同类选项间移动焦点而不选择；Tab 依序进入下一个输入控件；从空格释放时才选中或切换。两个单选互斥，复选相互独立。锁定后，鼠标点击选项只聚焦阅读区，不更改答案也不主动打开提示。用键盘聚焦锁定外层后，方向键不移动；空格或 Tab 可以进入解锁命令，但不直接解锁。
- 反馈标记仍在第二列，选项自己的宽高不变；从选项实框右边缘到标记是末尾 10 DIP 加反馈列的 5 DIP。原型同样使用矢量形状及真实键盘输入，保留旧值和草稿。

原生探针向真实 AppKit 第一响应者发送完整键下／键上，记录焦点、已勾选值和编辑事件并捕获实际绘制。锁定测试使用辅助窗的实际命令 responder。这些测试不计系统主窗激活时延；KUMA 对照使用原版原生流程。

## 同机性能

Apple M6、macOS 27.2.1，同样的素材、控件、字体、手势序列和 60 ms 等待。历史构建 138（`fd37238d`）与 139 一对热身、七对交错。旧版的同一序列会得到不同的最终状态，不能把每次动作视为完全同一功能。内存为进程净在用堆，不是累计分配。

| 指标 | 138 中位数 | 139 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 放入练习：同步布局 | 25.029 ms | 17.626 ms | −5.691 ms |
| 放入练习：含后续布局 | 86.671 ms | 78.296 ms | −6.157 ms |
| 放入练习：净在用堆 | 3,561,120 B | 2,238,384 B | −1,315,056 B |
| 焦点与选中手势：同步 | 68.343 ms | 66.096 ms | −2.307 ms |
| 焦点与选中手势：含延迟布局 | 130.801 ms | 127.950 ms | −4.081 ms |
| 手势期间净在用堆 | 122,688 B | 3,808 B | −117,120 B |
| 可见控件 | 27 | 27 | 0 |

每个选项直接放入其反馈容器；不使用带默认度量的按钮皮肤或另一层自动布局容器，标记仍按需创建。焦点移动不会重做整份回答。以上不是长历史遍历成本。

Chromium 159.0.8154.6 的九个真实键手势中，七对的同步差 +0.800 ms、CPU +0.838 ms（+0.638～+1.428），含两帧时间差 −1.800 ms；V8 采样分配差 −5,328 B，相关可见控件 4→4。额外 CPU 包含显式的焦点遍历与矢量状态布局；旧版的方向键直接改选，Tab 路由不同。见 [AppKit](native.json) 和 [Chromium](browser.json)。

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_choice_native/run.py --baseline fd37238d --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_practice_grade_mark_native/run.py
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue,composer-grid,branch-media,turn-revision}-browser.test.cjs

mkdir -p artifacts/practice-choice-before
git archive fd37238d prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf | tar -x -C artifacts/practice-choice-before
node prototypes/ai-chat-v02/practice-choice-performance.cjs \
  artifacts/practice-choice-before/prototypes/ai-chat-v02/branching.html artifacts/practice-choice-browser.json
```
