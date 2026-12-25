# AI 混排标题：段距、基线与焦点

macOS 0.6.21 构建 142，对照 [KUMA Windows 0.6.20（2235abb6）](kuma.json)。合成会话中六轮折叠，第七轮依次为带公式的一级标题、含另一公式及编号引用的正文、带公式的二级标题；之后另有提问。以面板左边缘为横坐标原点，纵向比较相邻文字实际基线，不以整窗顶部为原点。

| 有字形的元素、位置 | Windows DIP | Mac 142 DIP |
| --- | ---: | ---: |
| 一级标题号码 / 中文首字 x | 56 / 103.270 | 56 / 103.268 |
| 二级标题号码 / 中文首字 x | 56 / 118.967 | 56 / 118.964 |
| 标题内公式 `x^2` / `y_1` x | 161.517 / 177.213 | 161.516 / 177.212 |
| 正文首字 / 公式引用 `(1)` x | 56 / 217.980 | 56 / 217.983 |
| 两级号码基线相对中文 | −0.630 / −0.577 | −0.630 / −0.576 |
| 一级标题→正文、正文→二级标题基线距 | 38.123 / 38.123 | 38.125 / 38.125 |
| 二级灰色折叠提示 x / 基线差 | 236.360 / 0 | 236.360 / 0 |

[两档面板、深浅主题实测](theme-width-matrix.json)分别记录基线、字色和实际响应者。

一条正文行是 28.125 DIP，两个段落之间另有 10 DIP；以前双换行在 Mac 当成空正文行，两处基线距均为 56.25。该处只改变文本容器为原分隔行分配的高度，不改源文字和源坐标。在标题与同一行 TeX 的实际基线中计入附件的绘制原点，行内公式、正文、公式引用的基线相同。标题折叠提示用正文的同一基线，独立以 12.8 DIP 及阅读灰色绘制。正文和公式在浅色主题使用 `#1F2328`，灰色提示用 `#656D76`；不改主编辑框的颜色。

- 单击标题文字或该标题里的普通行内 TeX 都折叠、保留视口，并把焦点留在标题链接。焦点不另外显示一个按钮或焦点框；标题一直由文字引擎排版。没有一标题一控件，整个阅读区只创建一个可重复利用的文字链接/状态焦点目标。
- 标题焦点的 Enter 切换，Space 什么都不改。普通答复文本或其标题后的 Tab 跳过标题及公式引用，到本轮答复时间，再到下一轮提问。标题焦点 Shift+Tab 到本轮答复阅读区，再到本轮发送时间。实际窗口第一响应者和角色均可由探针检查。
- 父标题折叠保留下级状态；原文回源只展开必要祖先，后台草稿、其他标题和未知数据照常保留。Windows 原版若把公式引用链接放进标题的 Hyperlink 内，会触发嵌套链接错误；夹具使用标题内普通公式、正文内公式引用，不以崩溃为对齐项。
- 已测的 Tab 序列为普通回答，含练习、整理工作区等输入控件时保留其既有遍历路径。显式轮次回源链接焦点和阅读视口的跨重开保存另行验证。

## 同机对照

Apple M6，macOS 27.2.1。构建 141（`f03ccf30`）与新布局使用同一合成会话、字体、876 DIP 深色面板；七对交错，另有一对热身。两版本先做相同的子标题鼠标开合，再输入同一组浏览键、等待 110 ms。后半段的焦点和状态在旧版不等价，所以只将前半段作为两端行为相同的开合成本。下表净堆为整个进程的前后在用差，不是累计分配。

| 指标 | 141 中位数 | 142 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 首次同步加载 | 309.785 ms | 309.796 ms | −4.782 ms |
| 子标题同动作鼠标开合 | 12.145 ms | 13.173 ms | +1.451 ms |
| 混合键鼠流程同步 | 30.406 ms | 11.791 ms | −18.373 ms |
| 混合流程含后续布局 | 148.897 ms | 126.286 ms | −20.541 ms |
| 混合流程净在用堆 | 7,323,088 B | 6,700,096 B | −627,856 B |
| 可见原生控件 | 30 | 30 | 0 |

鼠标开合的差值范围 −4.074～+8.661 ms。标题获得链接焦点需要当前行一次定位并更新同一响应者，不为历史标题创建控件或定时器。[原生交错样本](native.json)

Chromium 159.0.8154.6 同样两次鼠标操作含两帧后续布局，七对同步、结算、CPU 配对差分别 +0.900、+1.000、+0.464 ms，V8 采样差 +37,708 B，可见目标 4→4。[原型交错样本](browser.json)保留各对数值。原型和原生回源、段落编辑与草稿验证使用独立的会话实例。

段距处理与独占单行练习共用分隔行样式；复测练习框前后基线、表格、缩栏及编辑焦点。一次窗已排序试跑的全进程净堆差达 2.12 MB，另用不排序窗的七对隔离诊断：首次布局同步 −0.068 ms、结算 −0.558 ms、净在用堆 +10,976 B，聚焦后净堆差 +208 B。[练习相邻段距诊断](practice-neighbors.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_heading_fold_native/run.py --bridge "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_heading_fold_native/run.py --bridge "$bridge" --mixed --parity --width 520 --light
python3 tests/TeXeed.Mac.Tests/ai_heading_fold_native/run.py --bridge "$bridge" --mixed --parity --baseline f03ccf30 --measure 7
node --test prototypes/ai-chat-v02/{heading-source-fold,turn-fold,branching-return-fold,reading-lanes,turn-revision,composer-grid}-browser.test.cjs

mkdir -p artifacts/heading-before
git archive f03ccf30 prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts | tar -x -C artifacts/heading-before
node prototypes/ai-chat-v02/heading-fold-performance.cjs \
  artifacts/heading-before/prototypes/ai-chat-v02/index.html artifacts/heading-browser.json
```
