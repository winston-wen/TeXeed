# AI 会话回源与行间公式编号

WPF 将行间公式和编号放在同一行容器，追问按钮是之后的行内控件。回源用来自选区首字符的起点定位。KUMA 用 Windows 0.6.26 测得回源后只展开第 7 轮，相邻第 6、8 轮仍折叠，引文行中点在视口中心下方 11.70 DIP，选区为空，焦点在主窗口。Mac 用同一定位规则处理正文、表格和公式。Mac 和 Chromium 的测试用合成会话核对本机读数，不以绝对滚动值换算 Windows 坐标。 [WPF 公式容器](https://github.com/winston-wen/TeXeed/blob/79715ef163317cb412f1e24521a37b02db3ae06b/src/TeXeed.App/Controls/MarkdownView.Math.cs) · [WPF 引文坐标](https://github.com/winston-wen/TeXeed/blob/79715ef163317cb412f1e24521a37b02db3ae06b/src/TeXeed.App/Controls/MarkdownView.Bookmarks.cs)

- AppKit 正文和表格覆盖 876／450 点、深浅主题及两种追问标题长度。16 组回源均将引文首行起点置于视口中央，保持两边未发草稿、来源正文选区及编辑框选区，键盘焦点在项目窗口。失焦选区不着色。
- 长公式在 970 → 620 → 970 点逐档横滚。右键实际编号新开追问，返回后公式仍可独立横滚，公式和编号同一行显示。用构建 190 复测七次，七次均把编号排到下一行。构建 191 七次均同行，并将横滚视区从 705 恢复到 729 点，右边界未移动。两版回源均保留空选区、窗口焦点和未发草稿，且公式位于预期纵向位置。
- Chromium 验证上述回源、已有旧公式记录、同会话轮次跳转、折叠祖先和横滚。额外回归中，宽表首个单元格被图片挡住、表格拷贝多出相邻内容、锁定整理菜单未出现，这三处在构建 190 的原型上均可独立复现。

Mac 在同机对构建 190 和 191 各预热一次，之后交错七对。AppKit 净在用堆含窗口和文本布局的分配与释放。公式读数包含返回后的 150 ms 等待及可能迟到的公式解析。浏览器净堆是两动画帧后的活对象估计。

| 候选减构建 190 的配对中位差 | 正文 | 表格 | 长公式 |
| --- | ---: | ---: | ---: |
| AppKit 回源派发／含后续布局 | −0.046／−2.894 ms | +0.019／−0.123 ms | −0.239／−0.243 ms |
| AppKit 回源净在用堆 | −7,648 B | −1,273,232 B | −33,744 B |
| Chromium 回源派发／含两帧 | +0.4／+1.1 ms | +0.4／−1.3 ms | — |
| Chromium 回源净在用堆 | +72 B | −60 B | — |
| 可见控件数变化 | 0 | 0 | 0 |

AppKit 长公式的含等待差值从 −33 到 +256 ms，慢样本发生在公式解析等待，派发中位差小于 0.25 ms。浏览器净堆差在两种来源均跨零。新增的排版工作是取引文首行坐标和让链接随正文另起一行。旧公式记录只在保存过完整行间公式而缺少对象位置时查询公式来源，普通正文和表格不进行该查询。 [正文与表格原生样本](appkit-cross-branch.json) · [长公式原生样本](appkit-wide-formula.json) · [Chromium 样本](chromium.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_cross_branch_link_native/run.py \
  --bridge "$bridge" --baseline 1d80454d --output artifacts/macos/ai-branch-return
python3 tests/TeXeed.Mac.Tests/ai_display_formula_native/run.py \
  --bridge "$bridge" --before 1d80454d --wide --compare-return --pairs 7
node --test prototypes/ai-chat-v02/{branching-return-fold,cross-branch-link,draft-origin-formula,display-formula-row,display-formula-resize,table-origin,turn-link-focus}-browser.test.cjs
```
