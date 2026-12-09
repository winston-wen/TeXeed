# AI 追问回到宽表单元格

从第六列选中文字后开追问，首发前用「返回原文」，回复可靠保存后用「上游会话」。回源以引文的首字符定位到原表格。字符在表格视区之外时，横向滚动把该字符放到距离左缘 20 点处，受横轨末端限制。字符已经可见时保留横向坐标。外层阅读区继续负责纵向定位。

KUMA 用 Windows 0.6.29 原生主窗口、两档宽度及本地回环复测。把源表停在左端后，两种返回方式都显示第六列同一引文。876 DIP 下从 x0 滚到 x1247.74，450 DIP 下滚到 x1673.74。长图覆盖表格和前一段正文时，在相同屏幕点右键，加载前命中文本，加载后按下与松开均命中图像，追问选区使用图像的替代文字。 [KUMA 坐标和原始日志索引](kuma.json)

使用六列原生夹具和回环 Responses 验证两条返回路径。从宽 520 点的面板回到原回答时，表格视区为 407 点。构建 238 的横滚停在 1222.5，来源首字相对表格视区在 x309。构建 239 把横轨滚到末端 x1475，首字在 x56.5。两次返回前都从左端重新定位，原会话的草稿保留。原生窗口在表格与图像重叠的坐标右键时，命中图像并选择该图的来源。浏览器原型通过首发前和落盘后回源，以及图像覆盖正文时的真实点击。 [原生回源及右键坐标](native.json)

0.6.27 缩去纵向滚动轨外侧的 22 DIP 后，宽 876 与 520 点时，追问出处自身的表格视区为 808 与 452 点。先点一次右轨再缩栏，横滚保留 808；再点右轨到 1260。外层视区保持原位。

## 同机性能

Apple M6，macOS 27.2.1。构建 238 与 239 交错运行七对，另两对预热。计时从点击「返回原文」开始，直到父会话、草稿和目标表格就位。回源稳定前额外等待 150 ms。回源同步阶段配对中位差 +0.533 ms，稳定后的配对中位差 +2.214 ms，净在用堆 +14,976 B，可见控件均为 26。净堆包括原生表格完成横移和延迟布局所用的内存。没有新增可见控件。 [完整配对数据](native-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_branch_media_native/run.py --bridge "$bridge" --output artifacts/ai-branch-origin
python3 tests/TeXeed.Mac.Tests/ai_branch_media_native/run.py --bridge "$bridge" --output artifacts/ai-branch-origin-paired --baseline 6a43fed8 --measure-table-return --pairs 7
node --test prototypes/ai-chat-v02/branch-media-browser.test.cjs prototypes/ai-chat-v02/draft-origin-formula-browser.test.cjs prototypes/ai-chat-v02/table-origin-browser.test.cjs
```
