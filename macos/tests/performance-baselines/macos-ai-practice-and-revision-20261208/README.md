# 纯选项行与整理模式的锁定表格

## 等待确认页脚的位置

KUMA 在 Windows 0.6.29 的 876 × 727 DIP 会话栏，自阅读区顶端记录问题、发送时间、实线、表格、单选和复选行及确认页脚。表格底距选项容器顶 16 DIP，纯选项行高 23.4 DIP，复选框底边与页脚顶边重合。WPF 的 `MarkdownView.Paragraph` 在遇到表单控件时按内容度量行高。 [KUMA 的容器、控件和字形坐标](kuma-layout.json)

在同一合成会话中，AppKit 重开会复用先前保存的 8 点纵向偏移。将 Mac 读数换算到 KUMA 的零滚动位置，构建 197 的页脚顶为 305.875 点，超出 4.662 点。构建 198 让只含单选／复选控件的段落使用其中控件的自然行高。复选控件与表格间隔为 16.025 点，控件下边缘距页脚为 0.025 点；页脚顶为 301.200 点，与 KUMA 相差 0.013 点。程序中止的页脚顶随之从 438.375 移到 433.700 点。诊断中的表格顶部与 KUMA 相差 0.067 点，两端阅读裁剪口的顶边相差 0.210 点。原型的同轮单选题在一行容得下时共用 22.4 px 的选项行，宽度不足时换行。正文和混合题面由原有段落排版。 [AppKit 读数，含保存的滚动偏移](appkit-layout.json)

构建 201 的 876 点宽栏换算到零滚动时，等待、程序中止的页脚顶为 301.150、433.650 点。479 点窄栏的等待、用户中止读数为 301.150、354.150 点。KUMA 0.6.29 的对应读数为 301.213、433.713、354.213 DIP。300 点栏宽另外检查了选项和两种页脚换行。 [构建 201 坐标、焦点和按键](appkit-201.json)

Apple M6、macOS 27.2.1，同宽 AppKit 夹具、同一桥接，构建 197 `7d1a6026` 与候选热身两对后交替七对。测从双击确认到回环收到请求及继续等待 40 ms 的布局。同步派发配对中位差 +0.0008 ms，稳定时刻 +5.729 ms（−18.790 至 +44.081 ms），净在用堆 −17,152 B（−181,920 至 +4,992 B）。可见控件保持 5，外层阅读偏移不变。Chromium 159 在 479 × 795 px 测确认与中止，停止同步中位差 +0.100 ms，主线程 −0.142 ms，两帧后 +5.700 ms，V8 采样量 +15,032 B（−36,168 至 +27,012 B）。两版均显示同一重试命令，新版增加一个选项行容器并带入圆形控件样式。 [AppKit 配对](appkit-performance.json) · [Chromium 配对](chromium-choices.json)

## 整理模式的表格菜单

构建 197 的原型在锁定表格的单元格按右键时，普通阅读表格的处理程序占用鼠标释放，整理区的剪切、复制、粘贴菜单未打开。同稿锁定公式仍能打开菜单。构建 198 在锁定表格按下时保留对象选区，释放时由整理区显示菜单，三个命令中仅启用复制。表格自身的横轨和普通阅读表格沿用各自的原有菜单。AppKit 复测了相同菜单的三个命令、父子菜单及锁定公式，包含原生鼠标按下和释放。 [KUMA 原生菜单对照](../macos-ai-revision-menus-20261207/)

Chromium 使用 876 × 795 px 的同稿及真实鼠标输入，热身两对后交替七对，在松手后等两帧。锁定公式两端均显示 3 个菜单命令，主线程配对中位差 +0.554 ms，两帧墙钟差 −0.200 ms。锁定表格从 0 个命令增为 3，主线程配对中位差 +1.532 ms，V8 分配采样差 +8,452 B（−8,824 至 +17,328 B）。表格路径包含新菜单的创建、命令绑定和定位，旧版没有菜单就绪时间可比。 [Chromium 菜单样本](chromium-menus.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
runner=tests/TeXeed.Mac.Tests/ai_practice_native/run.py
python3 "$runner" "$bridge" --layout-evidence --record-retry
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --menus
node --test prototypes/ai-chat-v02/{turn-revision,table-context,context-parity}-browser.test.cjs
node prototypes/ai-chat-v02/continuation-retry-performance.cjs /path/to/build197/index.html artifacts/chromium-choices.json 1
node prototypes/ai-chat-v02/revision-context-performance.cjs /path/to/build197/index.html artifacts/chromium-menus.json
```
