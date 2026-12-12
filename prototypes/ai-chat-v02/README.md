# AI 对话原型

原型以单栏演示[会话标签](../../docs/ai-workspace.md#连接与会话)。当前会话仍为空白且符合复用条件时，点击新建直接聚焦输入框。输入草稿后再新建，原草稿留在原会话。运行 `node ai-recent-menu-browser.test.cjs` 检查深浅主题的最近会话、历史回源和输入焦点。跨栏行为由原生程序验证。

需要现代浏览器。重建页面还需 Python 3、XeLaTeX（xeCJK、Microsoft YaHei 字体）和 dvisvgm；运行回归需要 Node.js。

阅读区使用随原型提供的 IBM Plex Sans。冬青黑体简体中文 W3 不随项目分发；可将自行取得的 `Hiragino_Sans_GB.ttc` 放在 `fonts/local/`，或使用系统已安装的对应字体。未提供时浏览器使用后备字体。`fonts/local/` 由 Git 忽略，不会随源码提交。

macOS 上的行内追问气泡使用系统 Apple Color Emoji。其他平台的行内追问气泡取自项目的 [Noto Emoji 图集](../../src/TeXeed.App/Assets/Emoji/ATTRIBUTION.txt)，按 [Apache 2.0 许可证](../../src/TeXeed.App/Assets/Emoji/LICENSE-APACHE-2.0.txt) 使用。

在项目根目录重建：

```powershell
python prototypes/ai-chat-v02/build.py
```

直接打开 `index.html`，或在此目录启动本地服务器：

```powershell
python -m http.server 8766 --directory prototypes/ai-chat-v02
```

打开 http://127.0.0.1:8766/ 。`?test=1` 使用独立的测试存储。按 Ctrl+Alt+T 打开试验台，选择成功、校对或失败回放。

视觉预览打开 http://127.0.0.1:8766/?preview=visual 。`visual-preview.json` 提供纸飞机试飞手记和阅读清单，展示折叠轮次、过程详情、公式、表格和编辑草稿。常规入口与视觉预览分别保存会话和草稿。

打开 http://127.0.0.1:8766/?preview=pdf-pins 可对照两个 PDF 预览里的待发送批注。点击页内编号续写，Ctrl+Enter 保存此条批注，右边的主草稿继续保留。两页共用示例内容，各自保留不同的 PDF 指纹、位置及缩放，演示数据单独保存。

在 `index.html?preview=source-pins` 中，切换 `main.tex` 和 `parts/other.tex` 查看源码批注编号。两份源码都有相同的示例文字，编号只显示在原文件。可点击编号续写并用 Ctrl+Enter 保存，或在其前插入一行观察编号移动。此演示有独立的存储。

在 `index.html` 中，右击正文并选「整理这一段」即可就地改写正文和标题。回车拆段，段首 Backspace 与段尾 Delete 合段。Esc 预览当前段，Ctrl+S 完成整理并回到正文。整理区右键菜单可以调整标题层级、批量删除段落或取消整理。行内公式可在段落源码中编辑。未完成的整理和主输入框草稿分别保存。阅读时右键选「编辑历史」可查看原答及各次修订的作者。「请 AI 改这一轮」用本地模拟演示指定替换和澄清。下游会话保留创建时的引文，返回原文时定位当前整理稿中的追问链接。

查看编辑历史时，从最新保存稿切换到用户稿、原答再返回最新稿，原位显示各版保留的相对路径插图。原型图片相对 `index.html` 读取，原生程序相对打开的项目目录读取。 [原型浏览器复测](revision-history-image-browser.test.cjs)

编辑历史可在旧稿的跨轮公式引用旁就地预览保存的编号和公式。切换版本后关闭上一版的预览。 [历史公式浏览器复测](revision-history-equation-browser.test.cjs)

主原型按 Windows 的编辑区和底栏排列引用、附件、模型与发送。引导和排队使用预设答复回放；附件列表只记选中文件的演示名称和大小，不读取文件内容。`branching.html` 另演示上传和文件、文件夹引用、以及 `@` 的固定项目路径。浏览器不能持续读取本机绝对路径，也无法引用空文件夹。原生程序可读取所选路径，见 [AI 工作区](../../docs/ai-workspace.md)。

从 `@` 候选把示例项目文件拖到编辑框，普通拖动保存快照，按 Shift 保存路径引用。浏览器从系统接到的普通文件保留快照。 [拖放与分组复测](branching-references-browser.test.cjs)

提问正文和已送引文用专用右键菜单复制、全选或添加标签。等待答复时，带引用提问的「全选」包含问题和已送引文。纯文字提问保存后即可添加标签，带引用的提问在本轮结束后可添加。 [浏览器复测](live-question-menu-browser.test.cjs)

阅读区的光标或选区在回答正文、表格或已送引文时，按 Shift+F10 可打开该处菜单，继续保留选区和草稿。 [回答及表格](answer-menu-browser.test.cjs) · [已送引文](sent-citation-context-browser.test.cjs)

回答编辑与评论的演示可直接打开 `review-demo.html`。示例与常规入口使用独立存储，包含原件、修改稿和评论回复；回答与历史修改稿只读，可为同段选区添加评论。公式、代码、标题、列表和跨段编辑暂不支持。可逐轮选择不携带、长期携带或下一次发送时临时携带；新末轮默认长期携带，用户可更改。来源不可用时需恢复或取消后才能发送。Ctrl+G 搜索当前会话修改稿，增强搜索仅为本地模拟。若页面提示字体未生效，请检查浏览器网页字体设置。

共同文稿导师演示直接打开 `mentor.html`：点击「填入示例问题」并发送初稿，续问可使用「检查前提」或「请补充归纳法证明」。这是本地固定示例，未连接 AI，版本为本地快照而非 Git 仓库。正文采用 LaTeX 子集，支持普通段落、部分标题、公式与代码；正文及源码只读；其他语法不保证正确显示。

运行离线回归：

```powershell
Get-ChildItem prototypes/ai-chat-v02/*.test.cjs | ForEach-Object { node $_.FullName }
```

交互约定见 [AI 圈点与对话](../../docs/ai-annotations.md)，性能检查见 [排版与性能](../../docs/ui-layout-and-performance.md)。

试验台的「正文内等待答案」与「询问任务方向」是两种回放。后者使用与改稿审批同样的窗口结构但不显示拟稿；选项、自写意见、关闭和中止分别验证，不会覆盖未提交草稿。

「询问执行命令」可试用命令全文、其他意见和会话内相同命令的授权回放。原型不启动 Shell 或访问项目文件。
