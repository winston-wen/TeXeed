# 追问出处：宽表格、混合选区与图片

macOS 0.6.21 构建 132。用 [KUMA 正式版的操作](../windows-ai-composer-2235abb6/branch-origin-media.md) 对照原生工作区和主浏览器原型。五条追问分别来自整表、同一单元格内的混合选区、单独公式、表内图和独立图。夹具走实际桥接协议和回环 Responses，核对请求、独立主草稿、待发条目和已保存轮次。

表格位于出处正文内，左缘 x32，宽窗口视口 786 点，窄窗口 430 点，内容宽 1776.744 点。[原生坐标](native-geometry.json) 宽表的列从常规字重、18 点纯字测量，每列增加 18 点，在 80 至 360 点内夹取；内嵌对象按 WPF 文本范围的单个占位空格参与测量，实际公式和图片由各自的图层排版。滚动轨按当时的视口宽度翻页；缩宽前后留在 x786，第二次点轨到 x1216，不移动外层正文。原生图片在表内保持 120×56 点。单独公式在出处为编号 `(1)` 的行间公式；文字中选择的公式仍沿用文字基线。

独立图片预览对话框由当前工作区拥有，不作为工作区的附着表单，1000×720 点（屏幕工作区较小时受可用尺寸限制）。关闭返回读区及之前的图片对象。引用浮窗内只排版独立公式；其他引文保持纯文字，包括图像描述和原始公式定界符。首轮保存前来源可选、不可移除；首轮保存后其待发送入口退场，原条目、出处和发送时的快照留存。「返回原文」和「上游会话」都切回已存在的原会话，其他会话和草稿不变。此夹具未断言最右列的水平回源位置；整表与本地混合选区语义、轨道翻页和焦点分别验收。

## 同机性能

Apple M6 / macOS 27.2.1。宽 876、高 727 点的合成项目上，将构建 131（`10b20bcb`）和候选版本向同一个桥发出同一场景，交错两对热身及七对测量。开页计时截止草稿、出处按钮及 AppKit 布局就位；取堆前都等待 150 ms，窄化与恢复分别布局并等待 90 ms 以包含延迟校正。测量时不截图、不点击水平轨；单独验收样本才操作轨道。数值为净在用堆而非累计分配，可见计数包括控件及文本视图。

| 指标 | 131 中位 | 132 中位 | 配对差中位 |
| --- | ---: | ---: | ---: |
| 打开并布局 | 273.266 ms | 275.301 ms | +3.803 ms |
| 窄化布局 | 2.035 ms | 1.879 ms | −0.137 ms |
| 恢复宽度布局 | 1.358 ms | 1.133 ms | −0.220 ms |
| 打开后净在用堆 | 212,800 B | 943,408 B | +732,016 B |
| 双次改宽后净在用堆 | 130,816 B | 825,440 B | +697,312 B |
| 可见控件及文本视图 | 24 | 26 | +2 |

131 只有外层阅读中的纯文字，未创建子表格、公式对象或预览图。132 多出的两个可见控件是子表格的文本视图和横向滚动轨。堆增量在每对样本中均为正，主要对应真实子文档、字形、公式／图像布局缓存和图片解码；未单独测量各类开销。已打开的表格复用独立容器、布局和横滚位置，改宽不重复读图和解析源文；打开时间的配对差范围为 −24.552～+61.766 ms，不能据此认定打开速度有稳定变化。详见[完整样本](paired.json)。

```bash
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_branch_media_native/run.py --bridge "$bridge" --output artifacts/macos/branch-origin-media
python3 tests/TeXeed.Mac.Tests/ai_branch_media_native/run.py --bridge "$bridge" --output artifacts/macos/branch-origin-paired --baseline 10b20bcb --pairs 7
node --test prototypes/ai-chat-v02/branch-media-browser.test.cjs prototypes/ai-chat-v02/draft-origin-formula-browser.test.cjs prototypes/ai-chat-v02/table-origin-browser.test.cjs
```
