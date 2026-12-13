# TeXeed macOS

macOS 版使用 AppKit、PDFKit 和 WebKit，编译、项目依赖、编码、索引、格式化和 SyncTeX 沿用 `TeXeed.Core`。应用内置 .NET 10 运行时，并使用与 Windows 同版的 PDFium 分析 PDF 的裁边和空白区。TeX 引擎由系统提供。构建使用 macOS 命令行开发工具与 .NET 10 SDK。Windows 版可继续使用原有解决方案和发布脚本。

## 构建

```sh
scripts/build-macos.sh
```

脚本在当前处理器架构上构建，并生成 `artifacts/macos/TeXeed.app`。可用 `DOTNET=/绝对路径/dotnet` 指定 SDK。Apple Silicon 上的构建已验证。未配置固定签名的环境使用临时签名；配置后，应用及内部程序均使用同一份本机签名身份。

TeX 自动检测覆盖 MacTeX 的 `/Library/TeX/texbin`、常见 TeX Live 目录和 Homebrew。设置中可指定引擎或 SyncTeX 的绝对路径。随包提供 ResearchNote，首次打开时复制到个人应用支持目录。

### 本机正式发布

```sh
# 每台本地发布机只做一次；已有身份不会被替换
/usr/bin/python3 scripts/macos_signing.py initialize
scripts/publish-macos.sh
# 已经构建和验证时，安装同一个已签名的包
scripts/publish-macos.sh --app artifacts/macos/TeXeed.app
```

正式发布更新固定安装路径 `~/Applications/TeXeed.app`，保留旧版应用，并注册同一应用身份 `TeXeed.Desktop`。若程序坞已经固定 TeXeed，发布脚本刷新原固定项的路径和书签，不改变位置或其他项目，也不会新建固定项。程序坞有变化时会短暂重载；单独验证可用 `/usr/bin/python3 scripts/update-macos-dock.py --app "$HOME/Applications/TeXeed.app" --check`。如果旧版仍在运行，先保存并正常退出，再从程序坞打开新版；发布脚本不会强行关闭编辑器。

固定身份仅用于本机发布。外层签名由应用标识与固定证书共同校验；它不同于每版都变的临时签名，不需要把证书加入系统信任。密钥保存在当前用户的独立签名钥匙串中。构建只在签名期间解锁，之后重新锁定。发布前核对新旧应用身份，避免误装临时签名版本而重置授权。签名库与解锁凭据不提交到 Git，也不随应用分发；勿把已配置的固定身份随意删除或替换。

从旧临时签名版切到固定签名的第一回，原先保存在「登录」钥匙串里的 ChatGPT 授权或 API 密钥可能仍需要确认；这是对新身份的一次迁移，每个旧项目的许可由 macOS 分开管辖。认准是自己安装的 TeXeed，再选择「始终允许」。不删除或迁移原有令牌，不关闭钥匙串保护，也不把该系统对话框强制换成 Touch ID。以后同身份升级无需因版本变化反复确认，单独锁住钥匙串或撤销许可不在此限。

原生复测使用独立钥匙串和合成凭据。两次构建有不同的 CDHash，第二版在禁止交互的情况下仍可读取首版创建的项目；同应用标识的临时签名副本被拒绝，发布检查也拒绝它覆盖固定签名安装。本次没有访问真实的 AI 连接凭据。复跑：

```sh
PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 tests/TeXeed.Mac.Tests/macos_stable_signing_native/run.py
```

预发布、CI 和不需要修改系统入口的构建用 `scripts/build-macos.sh`。只跳过程序坞更新可用 `--skip-dock`；使用 `--install-dir` 指向临时目录可验证安装而不变更当前用户的系统入口。

## 对照验证

用 **Ctrl+Tab** 切到当前分栏的下一个标签，**Ctrl+Shift+Tab** 切到上一个，首尾循环。这两项也在「视图」菜单中。切到源码时焦点进入编辑区，切到 PDF 或 AI 时焦点停在标签标题。长按一次只切换一次。从保存的 AI 标签冷开项目后，第一次切回源码也可以直接输入。 [冷开焦点实测](../tests/performance-baselines/macos-ai-reader-edge-20261208/#冷开后的同栏焦点)

TeXeed 窗口在前台时，三指向左／右横滑，在抬指后切换当前分栏的下一／上一标签，不用把指针移到标题上。每次只切一项，手势到首尾不循环。标签条上的双指横滑仍可切换；正文的双指横滚不变。如果系统已把三指横滑分配给切换桌面，TeXeed 不覆盖该系统手势。

在 16 英寸及以下的显示器上，打开新内容时在当前分栏中新建并选中标签。Apple 标称 16 英寸的 MacBook Pro 内建屏也适用。已开标签在原处激活，主动拖出分栏及项目保存的布局照常保留。所有工作区标签在 30 个可见字符内完整显示，再长显示前 29 个和省略号；悬停可看全名。空间不够时滚动标签条。 [原生工作区和窄栏验证](../tests/performance-baselines/macos-compact-grid-20261206/)

Windows 基准为 TeXeed 0.6.20（`2235abb`），在 Hyper-V 中执行，使用 Windows App 观察原版。两端各自复制仓库中的 ResearchNote，原始样例保持干净。文档编译的早期 Windows 基线使用 Tectonic 0.17.0。其后虚拟机安装了 TeX Live 2026，完成了本轮 Windows AI 公式专项。Mac 使用本机 TeX Live 的 latexmk、LaTeX、XeLaTeX 和 dvisvgm。PDF 采用同一源文件和验证文字，页数及内容位置可比较，字体栅格和字节大小受引擎与渲染器影响。

### Windows 原版的对齐和吸附基准

Windows 开发会话逐项复核了 `2235abb` 的源码和实测记录。后续移植遇到新的排版或手势差异，先向对应的 Windows 开发会话核对参照对象、触发条件和已有验收，再在两端用同一夹具复测实际位置。

| 部件 | Windows 原版的参照和验收 |
| --- | --- |
| AI 输入区 | 行号取逻辑行首的实际字符矩形，并沿用输入文字的字体、字重和字号。空白从最后的输入位置按 20 DIP 继续排，折行续段不编号。滚动 20 DIP 时实测文字和行号都移动 20 DIP。 [行号源码](../src/TeXeed.App/Controls/TextBoxLineNumbers.cs) |
| AI 底栏 | 对比权限、用量、模型和推理强度当前值的实际字形中线，0.6.20 实测组内差 0.28 DIP。加号和发送箭头的矢量路径分别是 16×16 和 14×14，居中放在 24 DIP 的控件内。验收图标时一起量有描边的实际图形。 [底栏源码](../src/TeXeed.App/Controls/AiPanel.xaml) |
| 行内公式和气泡 | 公式各段按 TeX 盒的 SVG 指标恢复基线，并与所在文字行对齐。Windows 原版实测容差小于 0.5 DIP。追问气泡则对齐相邻正文字形的可见中线，原测试容差 1.25 DIP。 [公式指标](../src/TeXeed.App/Controls/ChatSvg.cs) [气泡定位](../src/TeXeed.App/Controls/MarkdownView.BranchLinks.cs) |
| 侧栏和标签 | 侧栏折叠为 42 DIP 并收起分隔线，恢复时取折叠前的实际宽度。拖动标签按可见标签的中点提示插入位置，松手时换位。溢出时进入边缘 30 DIP 停留区，每 50 ms 滚动 24 DIP。目标栏正文四边的分栏热区各占对应宽度或高度的 24%，角落按占比最近的边判断，占比相同时取上边或下边。 [侧栏源码](../src/TeXeed.App/MainWindow.Navigation.cs) [标签排序](../src/TeXeed.App/Controls/EditorTabStrip.xaml.cs) [分栏落点](../src/TeXeed.App/MainWindow.Tabs.cs) |
| PDF 视口 | 缩放前保存指针下的页内坐标，窗口重排前保存阅读中心对应的页内坐标。重排后用文档点的屏幕位移补偿滚动，页间空隙吸附最近的页边。核对同一内容点的屏幕位置。 [PDF 锚点源码](../src/TeXeed.App/Controls/PdfPreview.cs) |

| 场景 | Windows | macOS |
| --- | --- | --- |
| 打开 `main.tex` | 识别 5 个项目文件并生成 2 页 PDF | 识别相同依赖并生成 2 页 PDF |
| 从文件目录打开 `sections/method.tex` | 打开源码标签，继续预览 `main.tex` | 同一项目保留源码标签与编译入口 |
| 在第 6 行插入 `Windows comparison checkpoint 0620.` 后保存编译 | 文字出现在第 2 页 | 文字出现在第 2 页 |
| 源码定位 PDF | Ctrl+J 跳到第 2 页 | ⌘J 跳到第 2 页 |
| 从 PDF 返回源码 | PDF 右键定位到 `method.tex` 的验证段落附近 | ⌘单击落在 `method.tex:6:1` |
| 重开项目 | 最近记录中保留副本，恢复标签、光标和预览 | 恢复两个源码标签、活动文件和光标，保存的文字仍在 |

Mac 单次实测从发出打开请求到首次两页预览用时 1.75 秒，编辑后保存并取得新预览用时 0.75 秒。Windows 单次测试报告排版本身用时 0.9 秒和 0.8 秒。计时边界和引擎不同，数字用于复现各自测试。Mac PDFKit 独立测试还覆盖了页码、缩放、页面阅读位置恢复和保留最后可读 PDF。双主文件实测了四向停靠、每个入口独立的 SyncTeX、关闭分栏及重开恢复两份 PDF 的页码和缩放。

共享 Core 在 macOS 和 Hyper-V 的 Windows 上均通过完整测试，Windows 也通过 WPF 的预览恢复与工作区恢复专项。Core 回归覆盖编译、缓存、编码、文献和定位。实测发现手动编译与实时预览队列可能重叠，latexmk 也可能从旧 XDV 重建 PDF 时跳过 SyncTeX。macOS 状态合并手动与待触发请求，Core 的 XeLaTeX 路径确保重新生成对应映射。

## 移植范围

- 源码编辑采用 AppKit 文本系统，支持 LaTeX 高亮、重用格式化器、窗口内查找替换、注释、缩进、补全、多光标、矩形选区、多文件标签及项目搜索。
- PDF 支持裁边、深色配色、独立预览分栏、原始 PDF 导出、打印拼版与预览，以及双向 SyncTeX。鼠标操作使用 ⌘单击。
- Markdown 在同一标签中支持源码和原位排版，可在排版结果编辑表格、段落、标题、强调文字和公式。公式使用随包提供的离线 KaTeX。
- AI 支持本机连接列表、Responses API、Magpie、每项目会话、逐会话模型与推理强度、草稿及流式回复。AI 密钥由 macOS 钥匙串保存。附件、引用与批注、选区追问、手动整理和 AI 改稿复用 Windows 会话数据。Mac 阅读区渲染 LaTeX 公式和原生表格，支持练习控件、ChatGPT OAuth 授权和在当前项目内编辑及保存源码。
- [Antigravity CLI (agy)](ai-workspace.md#antigravity-cli-agy) 通过本机 ACP 接入文字讨论。CLI 单独授权，TeXeed 不读取或管理其登录凭据。切换连接不会重建会话。

### 源码查找和替换

在源码面板按 ⌘F 查找，按 ⌥⌘H 展开替换。选中的单行文字可作为查找词。Return、⌘G 或 F3 跳到下一个匹配，加 Shift 跳到上一个。Esc 关闭查找栏并回到当前源码选区。正则模式支持 `$1` 和 `${name}` 等捕获组。替换只修改当前文件的编辑缓冲区，一次 ⌘Z 可撤销整次操作并恢复选区。 [两端原生复测](../tests/performance-baselines/macos-source-find-replace-20261205/README.md)

侧栏「全文搜索」逐行匹配已载入的项目文件，包含未保存内容及关闭标签后仍留在项目中的文件。匹配忽略大小写，保留输入的空格。「标签与引用」和「全文搜索」共用搜索文字。单击结果把光标放到相应行的开头。附近的行保持视口位置，较远的行放到视口中央。 [项目全文搜索的跨平台复测](../tests/performance-baselines/macos-project-search-20261205/README.md)

## AI 会话跨平台实测

[批注与排队](ai-annotations.md#批注生命周期)使用同一份发送快照。KUMA 上的 Windows 0.6.39（`300c159`）与 AppKit 均以本地回环服务验证仅发送标注原文。运行 `tests/TeXeed.Mac.Tests/ai_queue_native/run.py` 时传入桥接程序路径和 `--annotation-only`，在回复尚未放行时检查待发计数归零，再核对请求只有一份原文和重读的轮次快照。普通附件单独发送、排队及交接另由 `ai_follow_up_queue_bridge.py` 复测。

完整会话面板的阅读区与搜索栏尺寸在 KUMA 上用正式版主窗口复测。Mac 的临时状态提示沿用 [AI 工作区的共用行为](ai-workspace.md#连接与会话)，以 11 点字绘制。安装匹配的 Windows UI 字体时，提示使用 Segoe UI 和微软雅黑 UI，字体缺失时使用系统后备。 [两端坐标与性能样本](../tests/performance-baselines/macos-ai-viewport-layout-20261208/)

练习和跨轮 Tab 顺序在完整面板中复测。AppKit 用同一个键盘目标代表当前整条答复时间区域，覆盖时间文字、下方留白和分隔线。焦点进入时只滚到足以显示该区域的位置。锁定表格输入框的辅助窗用原生独立面板显示，几何核对按可见边框计算。 [KUMA 与 Mac 实测](../tests/performance-baselines/macos-ai-practice-full-20261208/)

普通练习首轮保持视口在顶端，分别记录问题、发送时间、表格、多行框、后续正文和答复时间。多行框之后的源码空行保留为普通段落分隔，问题正文按桥接程序提供的显示文本排版。 [各层矩形和段间距样本](../tests/performance-baselines/macos-ai-practice-vertical-20261208/)

阅读区的轮次外边距和问题顶边距分别为 30 点和 8 点。分隔线、时间与练习控件按各自容器排版。验证使用连续两轮的相同练习内容，核对布局框、墨迹、焦点和折叠后回源。 [KUMA 与 Mac 双轮读数](../tests/performance-baselines/macos-ai-turn-geometry-20261208/)

下表记录早期的 Mac AppKit 与 Windows WPF 测试，Windows 当时运行于 Hyper-V。两端使用隔离项目与本地模拟 Responses 服务，重开进程检查会话保存。Mac 的附件打开面板验证了原生菜单和文件选择限制，夹具通过文件选择回调输入。

| 功能 | 同场景实测 |
| --- | --- |
| 附件 | 从加号添加 `snap.txt`、`ref.txt` 和 `reference-folder/`。移除文件引用后磁盘文件仍在，重开后保留另两项。Mac 随后重加引用、修改源文件再发送。服务收到上传时的 `SNAPSHOT_ALPHA_0620`、文件当前内容和目录清单。 |
| 批注 | 选择回答中的 `First`，打开批注即输入「为什么？」并完成，主草稿保留。另对源码 `First sentence.` 和 PDF 的 `Preview selection` 建立区域批注。重开后文字引用和 PDF 区域仍在。 |
| 追问分支 | 从 `Original selected phrase.` 创建会话，首次发送前可见固定引用。服务收到上游 `ROOT_0620`、引文及 `CHILD_0620`。点击行内链接可打开分支，跳回后定位来源，重开时保留双向链接和父会话草稿。 |
| 整理与 AI 改稿 | 原生段落输入后保存，Windows 用 Ctrl+S，Mac 用 ⌘S。输入要求先澄清的改稿指令，回答问题后原轮更新为「新说明保留 `$x$`。」。历史保留原答、用户整理和 AI 修订。Mac 另覆盖澄清中重开、取消、无改动和权限复核。 |
| 排队发送 | AI 正在响应时，将两条普通消息分别排队，在「待处理消息」内调整次序和改字。新轮次进入正文时对应条目消失。中止后「继续排队」发送余下的修改稿，编辑区中后来写的草稿保留。旧版交接记录若没有唯一的已保存轮次，显示「结果未知」，须显式重试。 |

AI 写回原轮后会复核同一会话里沿用被改公式、定义或结论的轮次。相关轮先读取最新版，必要时分别写回，并在各自的编辑历史中留下记录。执行前询问时，每个要写回的轮次分别确认。已有整理稿先校验并保存为用户修订。拒绝后续写入时，已写入的轮次依然可从历史查看。下游追问保留发起时的引文，回源选中原轮最新稿。 [关联改稿与追问回源复测](../tests/performance-baselines/macos-ai-related-revision-20261206/)

批注保存等单次请求通过临时文件接收桥接程序的输出。进程退出后再读取完整结果，取消时也等待子进程结束再清理文件。逐行接收的模型回复继续通过管道传输。运行 `python3 tests/TeXeed.Mac.Tests/bridge_exit_native/run.py` 检查分段输出、错误信息、取消和并发请求。[批注保存计时](ui-layout-and-performance.md#macos-批注保存与桥接程序退出)

向主编辑框一次拖入、粘贴或上传多个文件时，有效项仍按原顺序加入同一批附件。状态区列出跳过的空文件或无法读取的文件。全部无法读取时会显示原因。重开会话可继续使用已保存的附件快照和草稿。 [夹具与复测](../tests/performance-baselines/macos-ai-mixed-attachment-batch-20261206/)

等待提交的回答批注在原文行右侧显示编号，超出阅读区边界的部分随视口裁切。点击编号可直接重开已有批注，光标停在原有批注文字末尾。用 ⌘Return、Ctrl+Enter 或「✓ 完成」保存并关闭浮窗，主输入框草稿继续保留。完成后可立即点击另一条批注继续编辑。两端用同一份两段回答实测了点击各自编号、立即续写、保存，以及缩窄窗口和滚回原文后的编号。保存后批注仍是原来的两个条目，原文和主草稿逐字保留。 [Windows 实测与坐标](../tests/performance-baselines/macos-answer-annotation-pins-20261206/windows.json) · [Mac 实测与坐标](../tests/performance-baselines/macos-answer-annotation-pins-20261206/native.json) · [底边裁切复测](../tests/performance-baselines/macos-answer-annotation-pins-20261206/viewport-clip.json)

主输入框的「引用」和「附件」各自打开列表，弹层左边对齐入口，底边贴近按钮顶边。宽度为会话面板宽减 24 点，限制在 230～480 点。打开时焦点留在入口。「引用与批注」标题与条目内的「查看上下文」使用同一条折线，展开时顺时针旋转 90°。标题四周的 1 点边界不参与点击。点击后焦点进入标题，空格松开时切换展开状态，展开后 Tab 进入列表。按 Esc 保持弹层、焦点和展开状态。收起时保留各条批注和主草稿。[几何与性能复测](ui-layout-and-performance.md#macos-引用与批注列表)

展开「查看上下文」后，依次显示回答选区、源码、PDF 区块和状态。源码按文件名和只读原文成对排列，保留 TeX、Markdown 源码和换行，单框最高 140 点。滚动到边缘后继续同向滚动会带动外层列表。每个 PDF 区块都先显示页码，再将该次圈选的截图等比例居中，最高 140 点。同页不同区块各自显示。追问的「返回原文」位于阅读区。

单击 PDF 圈选截图可打开原图。按下时焦点进入列表，松开后预览窗口接收键盘输入，初始焦点在「关闭」。按 Esc 回到原截图，保留列表位置和展开状态。截图获得焦点后可按空格再次打开。手动缩放回原倍率时，图片若仍超出滚动条之间的可用区域，滚动条继续显示。点击「适应」按完整视口重新计算。[预览与焦点复测](ui-layout-and-performance.md#macos-引用中的-pdf-截图预览)

展开后从标题按 Tab，焦点依次经过回答容器、源码列表、每个只读原文框、PDF 列表、批注输入框。空容器也占一个 Tab 位置。在批注框中按 Tab 插入制表符。关闭并重开同一会话的引用列表可继续查看展开的源码，切换会话时清除展开状态。

引用列表里的批注输入框使用 13 点等距更纱黑体 SC，深色优先 Light，浅色用 Regular。每行 16.25 点，边框 1 点，左右各留 8 点、上下各留 6 点。按回车或自动折行都会增高，第八行起限高 140 点。溢出时隐藏内滚动条，滚动到顶或到底后继续同向滚动会移动外层列表。

在批注输入框中用 ⌘V 或 Ctrl+V 粘贴图片。单张 PNG 限 8 MiB，合计约 12 MiB，按编码大小核对。图片纵排，逐张在上方留 6 点、左对齐、等比缩放到可用宽度和 140 点限高以内。点击批注图片聚焦列表。点右上角「×」只移除该图，浮层保持打开，键盘焦点离开批注框。图片按操作顺序与文字一起保存，删除时核对位置和内容。旧条目同时含独立图片附件时，粘贴的新图片归批注，原附件保持自己的勾选状态。[批注图片复测](ui-layout-and-performance.md#macos-引用列表的批注图片)

打开多个会话后，批注菜单先列当前目标，其余按标签顺序排列。菜单直接列出前三个目标，其余在「批注到会话」子菜单。标题取前五个完整字符，重名加全角括号及序号，悬停可看完整标题。回答菜单按最长命令计算宽度，子菜单单独计算。正文选区和编号保留在来源会话，批注写入目标会话，两个输入草稿各自保留。源码和 PDF 选区发给后台会话时，原会话标签仍可见，来源文稿上的编号和下次文稿批注菜单首项切到接收方。文稿批注与接收会话一起保存。圈选期间目标已关闭时，状态栏提示「批注目标会话已关闭。」，继续保留圈选模式，不转投其他会话。 [宽度与跨栏验证](ui-layout-and-performance.md#macos-批注目标菜单)

源码、PDF 和回答批注都在编号下方打开编辑浮窗，正文和选区留在原处。浮窗宽度取所在区域宽度减 24 点，限制在 220～340 点之间。回答批注按来源分栏的 MarkdownView 外框计算，包含右侧 34 点和正文两侧各 5 点的留白。拖动分隔线时浮窗随来源分栏调整，保留正在输入的批注。输入框使用 15 点等距更纱黑体，行高 20 点，四边留 8 点，随内容从 72 点增高到 200 点。源码浮窗标题和完成按钮沿用源码编辑字体，标题按宽度折行。先进入批注模式再选源码时标题带起始行号，直接批注已有选区时只列文件名和用途。Esc 保持浮窗和插入点。完成后空说明仍保留引用，主草稿不变。只有回答批注可以拖动标题栏。移动主窗口、改变窗口尺寸或滚动来源文稿时，源码和 PDF 批注浮窗关闭。调整来源 PDF 倍率也会关闭它。在旁栏滚动另一份 PDF 时，当前批注保留。重新点编号可继续编辑。

回答批注打开时，插入点位于已有内容末尾。Tab 和 Shift+Tab 都写入制表符。Ctrl+Tab 移到删除按钮，随后 Tab 移到「完成」，再按一次回到输入框。按钮上的 Shift+Tab 反向移动。删除按钮不可用时跳过它。

注意焦点所在位置。**在批注输入框内**按 Ctrl+Enter 保存并关闭。单击垃圾桶后焦点停在删除按钮，Esc 保留确认提示。此时按 Ctrl+Enter 等同于再次激活删除按钮，将删除该批注。回到输入框修改内容或移出浮窗可撤销这次删除确认。 [两端尺寸及操作复测](ui-layout-and-performance.md#macos-文稿批注浮窗)

回答批注的垃圾桶首次激活显示「再点一下删除」。续写、调整图片或移出浮窗会取消确认。源码和 PDF 批注沿用双击删除，也可在垃圾桶有焦点时连续按两次回车或空格。受保护的追问出处显示停用的垃圾桶。 [批注删除和确认复测](../tests/performance-baselines/macos-annotation-delete-scope-20261206/)

同夹具七对 Mac 样本中，首次重开到编辑框获得焦点的中位数由从「引用」列表打开的 323 ms 降至点击原文编号的 208 ms。重开第二条由 339 ms 降至 327 ms。首条的配对净存活内存增量中位数减少约 2.07 MB。阅读区新增两枚编号按钮，每枚包含一个 AppKit 文本子控件。 [原始样本与控件核对](../tests/performance-baselines/macos-answer-annotation-pins-20261206/)

已保存且待发送的源码批注在原文行右端显示编号，切换文件标签时只显示当前文件的标记。冷开项目时先读取轻量批注索引，点击编号才载入对应的 AI 会话。浮窗从原批注末尾接收输入，确认后保存同一条批注。编辑前文时编号随锚点移动。旧批注按原版版本和 UTF-16 位置定位，版本变化时在唯一匹配的原文处重现。找不到原文或匹配不唯一时，引用继续保留在会话中。

Win 和 Mac 使用同一份双文件 TeX 夹具，两个文件都有 `First sentence.`。批注仅在 `main.tex` 的相应标签可用。回到原标签并编辑时，光标在「原批注甲」后，写入「乙」并按 Ctrl+Enter 保留原 ID 和主草稿。在前面插入一行，编号在各自视口中下移 18.75 点，源码锚点从 45 变为 57。 [Windows 原生实测](../tests/performance-baselines/macos-source-annotation-pins-20261206/windows-2235abb.json) · [Mac 原生实测](../tests/performance-baselines/macos-source-annotation-pins-20261206/native.json)

同夹具七对 Mac 样本中，从重开批注到浮窗获得焦点的用时中位数由「引用」列表的 317 ms 降至原位入口的 204 ms，配对净存活内存增量的中位数减少约 2.59 MB。显示一枚源码编号时，源码区可见 AppKit 控件由 0 枚增至 2 枚。 [样本、口径与复测条件](../tests/performance-baselines/macos-source-annotation-pins-20261206/paired.json)

此前的 Mac 版本另实测了 PDFKit 选中文字后直接批注、回答批注模式和包含复合 emoji 的选区。以下构建使用本地模拟模型复测公式、练习与源码工具。

Mac 队列与正文使用同一次文档保存交接消息。两端以本地模拟响应验证普通排队。Mac 另从桥接验证了引用、上传文件和源码引文快照、进程强制退出及原轮重试。 [AppKit 队列复测](../tests/TeXeed.Mac.Tests/ai_queue_native/run.py) [保存与中断复测](../tests/TeXeed.Mac.Tests/ai_follow_up_queue_bridge.py)

### 工作区、右键与设置标签

PDF 深色预览按当前倍率和屏幕像素密度绘制原始 PDF 的矢量文字与线条，在 PDFKit 的局部绘制中着色；原 PDF 的内嵌位图按原有像素显示。预览留出首尾页阅读空间时，滚动条轨道仍贴合视口边缘。 [Retina 清晰度和主题切换](../tests/performance-baselines/macos-pdf-native-paper-20261206/) · [原生滚动条拖动和尺寸对照](../tests/performance-baselines/macos-pdf-scrollbar-20261206/)

PDF 预览沿用[双键拖动](ui-chrome.md#pdf-阅读)，高倍率下可沿两个方向移动。抓手由 TeXeed 的矢量路径绘制。 [KUMA 与 AppKit 复测](../tests/performance-baselines/macos-pdf-reading-drag-20261208/)

AI 回答与过程记录沿用正文左边缘。过程标题保留灰字和单击展开。原生阅读区沿用 Windows 的 Markdown 解析规则处理强调、代码和表格，已保存的会话原文、引用位置及草稿不因显示格式而改写。 [深浅主题与实际字形对照](../tests/performance-baselines/macos-ai-process-ink-20261206/)

过程记录展开后把时间和可选的只读详情放在同一块底板上。详情使用 Cascadia Mono Light，汉字优先使用应用私有字体目录中的微软雅黑 UI Light。长详情在自己的视口内滚动，过宽的可见行滚出时收起横向滚动条。到达纵向边界后，继续同方向滚动会移动外层会话。 [KUMA 和 AppKit 对照及性能样本](../tests/performance-baselines/macos-ai-activity-detail-20261208/)

Tab 依正文顺序经过过程标题，Shift+Tab 反向返回。标题获得焦点时显示点线框。按下 Enter 即切换展开状态并留在标题，Space 和 Esc 保留当前状态。接下来按 Tab 可进入已展开的只读详情。 [KUMA 键位和 AppKit 焦点读数](../tests/performance-baselines/macos-ai-activity-keyboard-20261208/)

右键或 Control 点击主窗口标题栏，可在原处还原、移动、调整大小、最小化、最大化或关闭窗口。移动时方向键改变外框预览的位置。调整大小时，第一键选择边缘，后续方向键改变预览尺寸。Return 应用，Esc 取消。最大化保留普通外框，重开后也可以还原。 [Windows 与 AppKit 原生复测](../tests/performance-baselines/macos-caption-context-20261205/README.md)

各项目保存自己的主窗口普通外框和最大化状态。首次打开继承当前窗口。一个项目内切换编译入口时保持当前外框，通过「作为独立项目打开」或最近项目显式切换时恢复目标项目的记录，同一目录也适用。窗口最小化期间保存普通外框，重开时显示正常窗口。更换显示器时，有交集的外框以完整虚拟桌面为边界校正，完全离屏的外框保留当前普通位置并应用已保存的最大化状态。项目也保存原生全屏状态。重开时先恢复普通外框和最大化状态，再按记录进入全屏。在全屏中切换已知项目时，等待原生退出后应用目标项目的窗口状态；快速切换只执行最新项目尚待应用的状态。Mac 已用独立进程实测原生全屏冷启动、手动恢复普通外框和切换项目自动退出全屏。 [普通窗口复测](../tests/performance-baselines/macos-project-window-frame-20261205/) [原生全屏状态复测](../tests/performance-baselines/macos-project-native-fullscreen-20261205/)

Mac 全屏沿用屏幕顶部的系统菜单栏，显示方式取决于 macOS 设置。按 Control+F2 或 Fn+Control+F2 可将焦点移到菜单栏。按 ⌥B 可直接打开「排版」的原生菜单。此前已用有刘海的 Mac 从屏幕顶边进入「排版 → 设置…」，取消后仍留在全屏。 [Apple 键盘快捷键](https://support.apple.com/102650) · [系统顶边实测](../tests/performance-baselines/macos-fullscreen-menu-20261205/)

主窗口最小外框为 280 × 320 点。欢迎页窄到放不下一行时，将「打开示例」换到下一行，打开文档、新建文档、AI 设置和教程翻页仍可操作。项目窗口窄于各栏总宽时沿边缘裁切，折起左侧栏可露出更多源码，拉宽窗口可恢复对预览的访问。 [最小窗口复测](../tests/performance-baselines/macos-window-minimum-20261205/)

已展开的栏目标记再次点按会折叠左栏，保留 42 点图标条。点其他栏目、双击图标条空白或执行「视图 → 工作区」可恢复此前宽度。ResearchNote 中拖宽分隔线 80 点，列表裁剪区由 235 点增至 315 点，大纲行文字区由 217 点增至 297 点。键盘焦点在搜索栏时收起左栏，如果两边都显示源码，焦点回到最近使用的编辑器。如果只有一边显示源码，焦点回到该编辑器，保留文字选区。只有 PDF 标签时收起会释放隐藏搜索框的键盘焦点。排版设置从「排版 → 设置」打开，欢迎页和项目中均可使用。 [ResearchNote 原生复测](../tests/TeXeed.Mac.Tests/workspace_native/run.py) · [分栏焦点复测](../tests/performance-baselines/macos-sidebar-visible-source-20261206/)

打开 TeX 项目后，可在「排版 → 设置 → 项目名称」输入名称，或用「使用 `\title`」填入项目主文件的标题，包括未保存的标题修改。留空后恢复目录名。同一项目的各编译入口共享名称，窗口、项目文件栏和「导出 PDF」的默认文件名随之更新。名称保存在项目设置中，主文稿仍按原有方式保存。 [项目命名复测](../tests/performance-baselines/macos-typesetting-project-name-20261206/)

图标条有键盘焦点时，按 ⌘B 展开左栏并将焦点移入当前栏目。大纲定位到首个可操作按钮，全文搜索定位到搜索框。源码有焦点时，切换左栏仍可继续输入。 [原生焦点复测](../tests/performance-baselines/macos-sidebar-reopen-focus-20261206/)

左栏和源码／预览之间的分隔线宽 2 点，可从两侧各 3 点内抓住，拖动时保留原抓取点。点击分隔线后可用左右箭头每次调 10 点，拖动时按 Esc 可恢复。左栏展开时至少 242 点，两个主栏各至少 240 点，超出工作区的内容在边缘裁切。关闭再打开预览恢复原有比例，项目重开恢复已保存的栏宽。 [两端分隔线复测](../tests/performance-baselines/macos-workspace-dividers-20261205/)

右键、双指轻点或 Control 点按 PDF，菜单就地提供「跳转到源码」和「AI 圈点」。圈点期间仍用同一个手势打开菜单，用「结束 AI 圈点」或 Esc 退出。先框选再右键确认，或先进入圈点模式再框选，都在发起的预览中打开批注。项目、源码、对话与标签条各自处理右键。系统打开和保存对话框保留系统行为。 [AppKit 原生复测，使用 --marking-menu](../tests/TeXeed.Mac.Tests/pdf_annotation_pins_native/run.py)

在当前 PDF 上按下副键或 Control 点按时，先取消已经排队的源码跟随，再以按下的位置组织菜单；松手时才打开菜单。纸面外仍可进入圈点，但没有可回源的 PDF 位置。副键不改变源码焦点或选区，也不把一次菜单操作记作手动滚动。 [原生复测与历史对照](../tests/performance-baselines/macos-pdf-context-follow-20261206/)

在待确认范围内按下右键或 Control 点按，保留该范围。在范围外按下会立即清除旧框。编译期间右键菜单仍等目标预览可以切换后才打开。随后选中源码标签取消菜单时，已经清除的旧框仍保持清除。 [实际编译与原生鼠标复测](../tests/performance-baselines/macos-pdf-context-selection-20261206/)

框选 PDF 时，从形成有效选区开始，每 40 毫秒检查指针位置。距阅读视口上缘或下缘不足 32 点时，每步移动 24 个视口点，选区随之延伸。沿同一次拖动离开边缘再返回时，沿用已有的计时节奏。松开鼠标、窗口失焦、预览隐藏或卸载时结束自动滚动。跨页选区按原 PDF 的页码和坐标保存。 [原生框选复测](../tests/TeXeed.Mac.Tests/pdf_selection_edge_native/run.py)

Windows 与 Mac 用同一 60 页 PDF 验证了 24 点步幅、32 点触边阈值和松手后停止。完整页面下，距边缘 28 点停留约 420 ms，Windows 移动 192 点，Mac 移动 240 点。两端向上圈到第 19、20 页，向下圈到第 20、21 页。 [Windows 样本](../tests/performance-baselines/macos-pdf-selection-edge-20261206/windows-2235abb.json) · [Mac 样本](../tests/performance-baselines/macos-pdf-selection-edge-20261206/native.json)

多栏同时显示 PDF 时，点选、滚动或打开另一栏的右键菜单会退出上一栏的圈点。其他栏中待右键确认的框选可继续在原栏确认，已确认的截图仍归入发起的预览。 [多预览原生复测](../tests/TeXeed.Mac.Tests/tab_drag_native/run.py)

PDF 待发送批注在所选区域左上方附近显示编号。点击编号就地续写，按 Ctrl+Enter 或「✓ 完成」保存此条批注。编号随滚动和缩放移动，离开视口时裁切，回到原区域时恢复。重开项目，即使 AI 面板仍未打开，也可以直接点击原 PDF 上的编号。不同 PDF 按各自的文件指纹匹配。 [Windows 与 Mac 实测](../tests/performance-baselines/macos-pdf-annotation-pins-20261206/)

在可见的 PDF 栏中开始普通滚动，该栏成为文件菜单打印和导出的目标。首尾到限位时继续往外滚也可选中该栏。触控板手势的后续滚动和惯性留在起始栏。按住 Control 或 ⌘ 缩放鼠标所在栏，当前输出目标保持原样。编译期间另一栏可继续滚动，编译完成后切到仍可见的最近滚动目标。重新选择、关闭目标预览或切换项目会取消待处理的切换。 [同一份 TeX 两端复测](../tests/performance-baselines/macos-pdf-wheel-target-20261206/)

编译期间，在另一栏可见的 PDF 上 ⌘点按、右键或 Control 点按会等该次编译收尾，再切到所点的预览。⌘点按直接回到原纸面位置对应的源码，后两种点按在原处打开右键菜单。等待时文件菜单继续使用正在编译的 PDF。后续选择会取代等候中的操作。 [跨栏编译和回源码复测](../tests/performance-baselines/macos-pdf-busy-inverse-20261206/)

焦点在 PDF 正文时，Home 和 End 分别移到当前位置的最左、最右侧，Control+Home 和 Control+End 移到全文顶部、底部并保留横向位置。普通方向键移动 16 个视口点，Page Up 和 Page Down 移动一个实际视口高度，到边缘时停住。阅读键会取消排队的自动 SyncTeX，实际滚动后保存位置。左右箭头保留之前的人工阅读状态。没有独立导航键时，Fn+左右箭头对应 Home 和 End，Fn+上下箭头对应 Page Up 和 Page Down。 [Home／End 复测](../tests/performance-baselines/macos-pdf-keyboard-reading-20261206/) [方向与翻页复测](../tests/performance-baselines/macos-pdf-direction-steps-20261206/) [Apple 键盘快捷键](https://support.apple.com/102650)

基础分栏和独立分栏的 PDF 预览共用[页码输入框](ui-chrome.md#pdf-阅读)。滚动时按视口中心所在页更新，避免 PDFKit 的当前页通知延迟。横向溢出时，滚动条仍在 PDF 阅读区底边。切换到同栏的其他标签时，PDF 和它的状态一同隐藏。

[预览跟随](ui-chrome.md#pdf-阅读)的四种模式与 Windows 同名，原有选择不变。macOS 中，右键菜单、⌘单击显式跳转和圈点照常。自动定位不抢键盘焦点或切换标签，不触发编译。源码和 PDF 在同一分栏时，可用 Ctrl+Tab／Ctrl+Shift+Tab、三指横滑或在标签条双指横滑切回查看定位。 [实测与采样](../tests/performance-baselines/macos-bidirectional-follow-20261207/)

「排版 → 设置」中的缩放加减按钮保持阅读区中心对应的页内位置。按住 Control 或 ⌘ 滚动时，以指针下的原始页内位置缩放。指针位于两页之间时，保持最近的页边在缩放前的屏幕位置。窗口或预览分栏改宽时，保持重排前阅读中心所指的原文坐标。两端用同一份混合尺寸 PDF 实测 520、420 和 330 点宽的视口，包括手动倍率、自动宽度和自动裁边。Mac 实测锚点位移最大约 0.03 点。 [Mac 视口复测入口](../tests/TeXeed.Mac.Tests/pdf_context_native/run.py)

滚动到两端时，首末页的外边缘可到达视口中线附近，便于在同一位置继续缩放或定位。页面过宽时两侧各留 21 点，适合宽度时保持居中。使用裁边首次打开文档时，首张纸从视口顶边下方 13 点开始。此前已保存阅读位置的预览直接回到原文。 [滚动留边复测](../tests/performance-baselines/macos-pdf-scroll-gutters-20261205/)

「排版 → 设置」可选手动倍率或自动宽度。自动宽度按最宽的页面预留两侧各 21 点，并按当前显示器的物理尺寸应用厘米上限，默认 30 cm。手动百分比沿用 Windows 原版的缩放单位。调整时立即看到预览，取消恢复打开设置时的倍率、上限和阅读位置。同一份 PDF 在 520、420 和 330 点宽两端实测为 45.27%、35.8% 和 27.27%。两端还实测了设置里点一次放大从 65% 到 74.75%，以及上限从 1 cm 键入第二个数字到 10 cm 时保留输入焦点及阅读位置。1 cm 允许自动倍率低于手动倍率的 20% 下限。

「排版 → 设置」的「PDF 自动裁边」控制页面外边缘，「压缩纵向空白」进一步合并正文内部超过 36 点的空白，保留同一矢量图形、图像和表单内部的间距。关闭自动裁边时，压缩选项变灰并保留勾选状态。切换、取消、缩放和重新编译使用原版 PDF 的页坐标。压缩后，跨空白带的区域批注按原页中的各段分别保存，原始 PDF 文件继续用于高级打印和导出。

Win 0.6.20（`2235abb`）与 Mac 在 520 × 640 的阅读区打开 SHA-256 一致的 60 页 PDF。两端切换完整页面、仅裁边和压缩，显示宽均为 478 个逻辑单位，高分别为 717、992.21 和 267.97。两端跨页净间距分别为 18、8 和 8。以第 20 页原页页脚为锚点，Mac 验证了压缩后的反向定位和跨两段的区域批注。单一矢量路径内的两条线仍相距 160 个 PDF 点。 [原生尺寸、切换及批注复测](../tests/TeXeed.Mac.Tests/pdf_context_native/run.py) · [共用 PDF 夹具](../tests/performance-fixtures/pdf-crop.py)


在「文档大纲」和「书签」中，按住被省略标题所在行的鼠标右键，或按住 Control 和鼠标主键，标题会在原行内横向滚动。松开恢复省略状态，并保留原有选中项和展开状态。 [侧栏和相邻右键入口复测](../tests/TeXeed.Mac.Tests/sidebar_context_native/run.py)

单击大纲父标题可展开或收起其子标题。双击标题定位到对应位置，保留该标题原有的折叠状态。焦点在大纲时，可用方向键选择标题和折展分支，按 Return 定位所选标题。 [大纲鼠标与键盘复测](../tests/TeXeed.Mac.Tests/outline_navigation_native/run.py)

拖动左栏图标可按行重排，放到图标条下方的空白处会移到末尾。拖出图标条再松手或拖动时按 Esc 会恢复原顺序。成功放置后的顺序随项目保存，各主文件共享。 [图标拖动复测](../tests/TeXeed.Mac.Tests/sidebar_context_native/run.py)

项目树右键或 Control+点击文件行时，菜单命令作用于鼠标所在文件，原有选中项保持。TeX 文件提供「作为主文件打开」「重命名」「优先显示」。已置顶的文件可取消优先显示。单击文件夹可展开或收起，右键菜单只用于文件行。 [项目树原生复测](../tests/TeXeed.Mac.Tests/sidebar_context_native/run.py)

焦点在项目文件树时，Shift+F10 可在所选的可见文件行打开同一菜单。使用媒体键的键盘可加按 Fn。按 Esc 收起菜单，回到该文件行。 [键盘菜单复测](../tests/performance-baselines/macos-project-keyboard-context-20261206/)

项目文件树中，向右键展开文件夹，再按一次进入首个子项。向左键返回父文件夹或收起已展开的文件夹。上下移动到文件时在编辑区打开该文件，键盘焦点留在树中，可继续逐项查看。 [项目文件键盘复测](../tests/performance-baselines/macos-project-tree-keyboard-20261206/)

AI 请求运行时仍可从文件行打开「重命名」。名称无效时在对话框内显示原因，取消保留当时的状态。确认有效名称后返回工作区，状态栏提示「AI 正在工作，请完成或停止后再重命名文件。」。 [原生复测](../tests/performance-baselines/macos-project-rename-busy-20261206/README.md)

普通编译期间可确认重命名。应用等待已经开始的源文件保存，停止正在运行的编译，保留上一次预览。如果正在等待的保存失败，先显示真实错误并等待确认，再继续更名。重命名前排队的旧编译请求会清除，已请求的 Markdown 保存随文件的新路径继续。之后可对任一入口重新编译。 [TeX 与 Markdown 原生复测](../tests/performance-baselines/macos-project-rename-build-20261206/README.md)

「项目文件」按 Windows 的文件名规则忽略大小写，区分预组字符和组合字符序列，并展开命中文件的父目录。清空后恢复原目录展开状态，保留活动源码和光标位置。空项目目录显示「目录为空」。同一项目切换主文件时，当前筛选和目录展开状态随项目保留。 [文件名筛选复测](../tests/TeXeed.Mac.Tests/workspace_native/run.py)

同级目录排在文件前，各组按 Windows 的文件名字符顺序排列。例如 `chapter10.tex` 排在 `chapter2.tex` 前。筛选结果沿用同一顺序。 [项目树顺序复测](../tests/TeXeed.Mac.Tests/workspace_native/run.py)

TeX 项目树显示隐藏条目、空文件夹及指向文件夹的符号链接。展开链接只显示链接所在行。文件夹首次显示时收起。搜索期间打开命中文件的上级文件夹，清空搜索后恢复手动展开位置。 [目录与搜索原生复测](../tests/TeXeed.Mac.Tests/workspace_native/run.py)

在磁盘上新增、删除或重命名项目文件时，「项目文件」会合并短时间内的变化并刷新可见目录，保留展开位置和源码光标。折叠目录在下次展开时读取最新条目。只修改文件内容不会重建目录。 [Windows 与 Mac 原生目录复测](../tests/performance-baselines/macos-project-directory-refresh-20261206/)

TeX 的「项目文件」在后台读取完整目录。首次打开时显示「正在读取目录…」，读取期间可以继续编辑源码或输入筛选词。更新完成前保留已显示的树，完成后按当前筛选词和展开状态更新。切换项目时会取消旧项目的读取。两端用同一份 24 个文件夹、2,400 个文件的项目核对了宽筛选和精确查找。 [大目录跨端复测](../tests/performance-baselines/macos-project-directory-capacity-20261206/)

单击「项目文件」或「优先显示」中的 PDF 等资源时，状态栏显示「项目资源：」和相对路径，并保留当前源码和 PDF 阅读位置。项目树中的可编辑文本仍打开在工作区内，键盘焦点留在所点的文件行。PDF 资源的右键项为「重命名」和「优先显示」。 [同夹具跨端复测](../tests/performance-baselines/macos-project-resource-selection-20261206/)

在项目中打开「AI → AI 设置」会创建可关闭、可拖动的工作区标签。用标签的关闭按钮、文件菜单或 ⌘W 关闭后，重新打开可继续填写未保存的表单。返回欢迎页再打开项目也沿用同一设置。浏览器登录等待和收到的授权结果仍可在设置中查看。返回表单的上一步、点击取消登录或退出应用会结束对应的授权等待。连接总表独占激活，编辑或删除其他连接保留当前激活项，删除需确认。原生测试用回环服务和模拟授权检查了保存、取消、删除与钥匙串往返。 [设置标签原生复测](../tests/performance-baselines/macos-ai-settings-tab-lifecycle-20261206/)

在项目和欢迎页打开新建连接向导后，按空格可选择已聚焦的「ChatGPT OAuth」，继续填写连接名称。退回连接类型时仍可用空格进入原草稿。从类型页返回连接列表时，焦点落在新建按钮。 [向导键盘复测](../tests/performance-baselines/macos-ai-settings-wizard-focus-20261206/)

标签标题和标签内的留白均可起拖。单击留白会聚焦所在栏，保留该栏当前显示的标签。预览眼睛和关闭按钮各自响应点击。 [拖动起点复测](../tests/performance-baselines/macos-tab-padding-drag-20261206/)

源码、PDF 和会话标签拖到目标标题栏时按插入线排序，拖到另一栏正文中央时追加到末尾。拖到正文边缘时高亮目标栏的一半，松手后只拆分该栏。左右两栏分别向下拆可得到四格，侧栏保持原位。拖回最后一个标签时原网格收起。按住 Shift 拖动 PDF 到工作区外沿 7% 可拆出整行或整列。命中范围包含侧栏，不含主窗口标题栏。普通布局下，外侧 PDF 与原工作区扣除 4 点分隔线后平分空间，侧栏随原工作区移动。已经使用局部拆分时，整行或整列包住现有分栏，侧栏保留在外。

普通布局、四角布局或已有外侧整行整列时，把 PDF 拖到整个工作区的外角可直接放进相应格。横纵距离均须小于 12 点，左边从侧栏外沿起算。指针覆盖可排序标签时不触发四角快捷操作，按住 Shift 优先处理外沿，否则显示插入线。四角布局中，两列横向分隔线共同调整。移走右上基础格的最后一份 PDF 后可以向空格中央放回标签。单栏首次拖到右下时，左栏仍占整高，右上留空。[四角复测](ui-layout-and-performance.md#macos-pdf-四角落点)

独立预览可同时保留各自的 PDF、页和缩放。几页同时可见时，输入页码或点上一页、下一页，选择的页会被用于保存阅读位置。源文件移到另一基础网格后保留该文档的未保存内容和编辑会话。 [原生拖放目标复测](../tests/TeXeed.Mac.Tests/tab_drag_native/run.py)

原栏只剩一个标签时，拖到本栏正文边缘不拆分。工作区只剩一个 PDF 标签时，按住 Shift 拖到分栏区域外沿仍显示半区提示，松手留在原网格。恢复第二个标签后，在同一位置松手可以建立独立网格。 [单标签边缘拖放复测](../tests/performance-baselines/macos-dock-single-tab-20261206/)

基础栏所有标签关闭后，独立 PDF 网格占用整个可用工作区。只显示 PDF 网格之间仍需要的分隔线。重新打开源码后，原基础栏位置及分隔比例恢复。单独打开这一工作区也会恢复保存的 PDF 网格。

TeX 项目只剩独立 PDF 时，⌘S 仍保存项目并重新编译。新 PDF 在同一网格更新，基础栏保持收起。 [独立 PDF 布局与保存原生复测](../tests/performance-baselines/macos-dock-only-layout-20261206/)

拖入或点选独立 PDF 网格后，⌘W 关闭该网格的当前标签。同栏还有标签时，选中关闭位置的相邻标签；独立网格清空时，先返回左侧基础网格，再到右侧。再次点选 AI 设置后，⌘W 关闭设置标签。重新打开项目时恢复独立网格的焦点。 [原生焦点复测](../tests/performance-baselines/macos-dock-tab-focus-20261206/)

拖动时原生文字标签在指针右侧 14 点、下方 16 点处跟随，靠近边缘时限制在工作区内。标题栏内按标签中点选择插入位置，竖线宽 3 点，上下各留 4 点。仅在标题栏内松手时按该位置插入。同栏重排保留原活动页和焦点，拖离标题栏、按 Esc 或在窗口外取消均保留原顺序。拖到另一栏正文中央时合并到该组末尾。[原生拖放复测](../tests/TeXeed.Mac.Tests/tab_drag_native/run.py)

在标签范围内按下鼠标中键时，焦点移到该网格，该网格仍显示原活动标签。在同一标签上松手会关闭所点标签，后台标签也适用。按住中键拖离标签即取消关闭。标题、标签留白及图标共用该行为，基础栏和独立 PDF 网格一致。 [中键关闭原生复测](../tests/performance-baselines/macos-tab-middle-click-20261206/)

标签超出栏宽时，滚轮和栏边的双箭头可横向浏览。拖动标签并停在原栏边缘时，标签条继续滚动，插入线随滚动更新。移动到另一栏上方时先显示投放提示，松手后切换到目标栏。

在标签上按下右键或 Control 加主键时，所在栏取得焦点并保留当前显示的标签。松手打开菜单，提供「全部关闭」「关闭其他标签」「关闭左侧标签」和「关闭右侧标签」。键盘仍在源码时，菜单打开后 ⌘W 的目标回到该编辑器所在栏。菜单命令仍按被点标签的位置作用于原栏。当前标签在关闭范围内时，按它关闭前的序号选择余下标签，序号超出时选最后一项。关闭未保存的源码标签后，可从项目文件列表重新打开并继续编辑原草稿。 [两端标签右键与键盘焦点复测](../tests/performance-baselines/macos-tab-context-keyboard-focus-20261206/)

在已显示的 PDF 正文点按、右键或 Control 点击，会切换当前预览。取消菜单后，打印与导出仍取该预览，原有页码、倍率与文字选区保留。导出建议名使用项目显示名并追加 `.pdf`。「排版 → 显示项目主文件预览」恢复最初打开的项目主文件预览，包括从备用编译入口返回时。重新开启实时预览会等待设置的延迟，保存并编译当前入口。 [两端预览、打印来源和实时编译复测](../tests/performance-baselines/macos-workspace-command-targets-20261206/)

排版空闲时，在另一栏可见的 PDF 正文用 ⌘点按，或右键选择「跳转到源码」，会先切换当前预览，再定位到实际选中的源码。原 PDF 的页码、缩放和文字选区保留，随后打开打印仍使用该 PDF。 [同一 PDF 位置的 AppKit 复测](../tests/performance-baselines/macos-pdf-inverse-preview-20261206/)

### 独立会话标签与历史

「AI → AI 对话」复用符合新会话条件的空白标签。已有未发送草稿时另开标签。可将两个同名会话拖到左右栏同时阅读和编辑，关闭再打开项目会恢复选中的标签和各自草稿。窗口切到另一栏后，前一栏延迟写入的草稿仍保存到它自己的会话。 [原生会话分栏及重开复测](../tests/TeXeed.Mac.Tests/tab_drag_native/run.py)

双击会话标签打开「重命名 AI 对话」。原名全选，输入宽度随内容在下限与屏幕上限之间变化；空白不能确认。阅读区「添加标签」以选区前 40 个 Unicode 码位预填并全选，空白提交不关闭。AI 设置的「删除连接」默认焦点在「取消」，按 Enter 或 Esc 可取消。三处均为以所属窗口为中心的独立模态窗口。 [KUMA 尺寸及原生回归](../tests/performance-baselines/macos-ai-fixed-prompts-20261207/)

双击 AI 会话的标签标题或标签留白，即可在窗口的附属对话框内重命名所点会话。对话框自动选中完整标题，可用 Return 确定或 Esc 取消。标题最多 200 个 UTF-16 代码单元，空白不可确认。双击后台标签的留白时，同一栏继续显示原活动会话。重命名及重开项目均保留各会话的草稿。 [原生与浏览器复测](../tests/performance-baselines/macos-ai-tab-rename-20261206/)

各 AI 输入栏独立撤销和重做。⌘Z、⇧⌘Z 和「编辑」菜单作用于当前有焦点的输入栏，改动继续保存到该会话。草稿可靠提交后清除该次输入的撤销记录。重新打开会话可读取已保存的草稿。 [双栏原生复测](../tests/TeXeed.Mac.Tests/ai_composer_undo_native/run.py)

「AI → AI 历史」列出最近五条已发送会话。没有发送记录时显示不可选的「暂无发送记录」。 最近记录按最后发送而不是按最后更新排序；标题超过 15 个文本元素才追加省略号，组合 emoji 不拆开，菜单标题的 emoji 使用随应用提供的矢量字形。提示显示完整标题及最后发送时间。原生系统菜单打开时保留本次列表和键盘位置，更新后的数据在下次打开时显示；选中最近会话后焦点留在主窗口，不跳进编辑框。历史管理打开独立工作区标签，可按标题、问题或回答查找，双击标题改名。打开中的标签受删除保护。全选只选中可删除项，「取消选择」清除勾选，「删除所选」执行删除并刷新列表。Windows 0.6.20 `2235abb` 与 macOS 分别从原生菜单和控件执行，对照了双栏重开、最近顺序、打开项保护和删除后的存盘结果。 [原生历史与持久化复测](../tests/TeXeed.Mac.Tests/ai_history_bridge.py)

历史管理区使用 18 点四周边距，搜索、批量按钮、说明、列表和分页自上而下排列。列表每行 36 点，复选框占固定 28 点，只有已打开的行在右侧显示状态。进入页面先聚焦搜索；按 Tab 依次经过批量按钮、列表及可用行控件。改名在原行进行，Esc 取消、Enter 提交；点击编辑框外只提交当前改名，不执行所点位置的命令。删除只处理已勾选且未打开的会话，不会新开对话框。改名和删除后回到主窗口焦点。 [KUMA 与 Mac 的控件坐标、焦点和原型复测](../tests/performance-baselines/macos-ai-history-workspace-20261207/)


「↑ 上游会话」打开来源轮次，等待读取提示收起，再将来源文字定位到阅读视口中央。已有选区保留，键盘焦点回到主窗口。「↓ 下游会话」列出该会话的追问，即使只有一项也先显示菜单。会话关系图以工作区标签打开，双击节点可进入对应会话。项目重开恢复关系标签所在栏和各栏活动内容，PDF 与关系图同栏切换时只显示活动页面的正文和状态。历史改名后，已打开的关系图显示最新标题。 [原生会话关系复测](../tests/TeXeed.Mac.Tests/ai_relations_native/run.py)

会话关系的标题和说明位于顶部，图在下面的独立视口内滚动。节点各宽 260 点、高 54 点，长标题单行省略，鼠标移入节点时显示手形指针及完整标题提示。点节点获得图的键盘焦点，方向键取最小滚动量揭示目标，Return 打开选中的会话。点回原关系标签时，焦点在标签按钮，图保留选中的节点及滚动位置。 [KUMA 和 AppKit 坐标及矢量复测](../tests/performance-baselines/macos-ai-conversation-graph-20261208/)

AI 输入区默认预留三行并显示行号。行号区宽 33 点，与输入框同高。默认高 81 点，上下各留 12、9 点，文字在中间 60 点内滚动。最上方 4 点是调高把手。单击行号保留原焦点，单击编辑框内边距只取得焦点，保留插入位置。滚动条沿编辑框右侧占满高度，点击轨道翻页保留键盘焦点。[KUMA 与 AppKit 单击复测](ui-layout-and-performance.md#主输入框内边距)

长行自动折行时只标记逻辑行的起始位置。滚动到末尾时，结尾换行所在的空行也保留行号。文字和行号共用 15 点等距更纱黑体 SC，深色优先 Light，浅色用 Regular。已导入匹配字面时优先使用 TeXeed 私有字库，否则使用系统可用的同族字体，也可读取 `~/Library/Fonts/Sarasa-SuperTTC.ttc`。缺少 Sarasa 时使用可用的 Cascadia Code、Consolas 或系统等宽字体。行号沿用输入文字的实际基线。 [原生输入区复测](../tests/TeXeed.Mac.Tests/AIComposerNative.swift)

[字体导入脚本](../scripts/import-macos-ai-fonts.py) 会复核 KUMA 字体原文件的 SHA-256，保存在 `~/Library/Application Support/TeXeed/Fonts/AIParity`。输入框和练习使用其中的等距更纱黑体 1.0.40，回答中的中文 TeX 使用思源宋体 1.001 的简体 Regular；不注册或替换系统字体。不存在该目录时沿用原有字体选择。 [字形和 TeX 盒对照](../tests/performance-baselines/macos-ai-reading-lexical-20261207/)

AI 阅读区的代码与源码链接使用随应用和原型打包的 Cascadia Mono 2407.024，过程详情使用同一字体的 Light 实例。行内代码底色按折行绘制，两侧间距不加入源码链接的点击范围，也不进入复制内容。 [打包字体许可](../prototypes/ai-chat-v02/fonts/LICENSE-Cascadia.txt)

点击代码样式的项目源码链接，在独立的「当前项目源码」窗只读查看当前内容，包含已打开文件的未保存编辑。可以多开，也可返回项目继续编辑。带起止行号的链接只选中起始逻辑行；无行号时从顶部打开。焦点先在窗体，Tab 或点击正文才进入源码，Esc 不关窗。关闭当前预览后回到仍打开的预览或原链接。源码以 14 点等距更纱黑体 SC Regular、17.5 点行距排版；长行只在该窗内折行，行号不重复。 [KUMA 几何、相同文件折行与原生复测](../tests/performance-baselines/macos-ai-source-window-20261207/)

文字从编辑区左缘后 2 点起笔，右侧留 12 点。正文高过视口时再留 14 点给原生滚动条。拉宽到内容能显示完整，或清空草稿，都会释放额外留白。 [数字折行复测，使用 --numeric-wrap](../tests/TeXeed.Mac.Tests/AIComposerNative.swift)

滚动条只在输入内容超出视口时出现。滑块静止时也可见，滚动后保持活动色至最后一次移动后的 500 毫秒。可直接拖住滑块，或按住轨道翻页。窗口为键盘激活状态时，输入栏的任一子控件获得焦点都会使顶部边框显色。 [原生拖动、配色和焦点复测](../tests/performance-baselines/macos-ai-composer-scroll-focus-20261206/)

默认 81 点高度中，上下留白分别为 12 点和 9 点，中间 60 点同时裁剪文字和行号。滚动只在中间视口进行。 [视口原生复测](../tests/TeXeed.Mac.Tests/AIComposerNative.swift)

拖动输入区顶边可将高度调整为一行至会话栏高度的 65%。重开恢复三行默认高度和原有草稿。两端使用同一份 637 字符草稿验证长行折行、行号滚动、调整高度及保留末尾换行。空白会话说明圈点和批注入口，首轮进入处理后显示实际会话内容。

### 模型、推理强度与权限

主输入框按 Enter 或 Shift+Enter 换行，Ctrl+Enter 或 ⌘Return 发送。没有激活连接时，空白新会话的模型框为空，点开只显示上下边线；推理强度只有「服务端默认」。Esc 收起列表并回到选择框。点击发送时焦点落到发送按钮；快捷键提交时焦点和插入点留在输入框。空白提交提示输入问题或选择标注。已有草稿时提示激活连接，保留草稿和先前的对话。[KUMA 与 AppKit 复测](ui-layout-and-performance.md#未激活连接的会话)

输入区的模型、推理强度和权限各自通过主键打开。两端使用同一个 A/B 模型目录，核对菜单顺序、切换到不兼容模型时恢复服务端默认、可兼容强度继续沿用，以及两栏各自的选择和草稿。实发给回环服务的默认强度请求省略了 `reasoning`。模型下线时已保存的值标为「当前不可用」，提交保留草稿；目录恢复后重新显示原来的模型与强度。连接尚无可用默认模型时，从返回的目录选首项给后续新会话，已有会话保留原选择。 [AppKit 复测](../tests/TeXeed.Mac.Tests/ai_composer_models_native/run.py)

F4、Option+↑ 或 Option+↓ 可从已聚焦的控件打开列表。列表独立处理焦点、高亮及已保存值；Tab 移动行焦点，方向键同时移动高亮，Enter 提交高亮，Esc 保留选值。鼠标打开后点编辑栏，第一击只关闭列表；键盘打开后同一击也会放置编辑光标。列表左缘跟随按钮，需要时翻到上方；列表行高 27.29 点、文字左右各留 8 点，长列表只装入可见行和焦点行。Mac 控件使用系统字体，未把 Windows 选择器字体的字宽当作 Mac 的固定列宽。 [KUMA 实测](../tests/performance-baselines/windows-ai-composer-2235abb6/composer-selectors.md) · [原型复测](../prototypes/ai-chat-v02/composer-choices-browser.test.cjs)

输入区显示当前激活的连接名和该会话最近一次模型请求的上下文用量。两端以同一份 100 个输入 token、5 个输出 token 和 1,000 token 窗口的回环响应实测 10.5%。服务端缺少窗口大小时显示「—」。切换会话后仍按各自的模型和最近用量显示。380 点宽窗口中，连接、模型、推理强度与发送移入第二行，权限仍可从首行打开。

加号、发送和停止使用 24 点见方的控件。加号和箭头的图形分别为 16 点和 14 点，在各自控件内居中。深浅主题下使用实际显示的底栏文字和图标复核宽栏与窄栏的墨迹中线。 [底栏原生复测](../tests/TeXeed.Mac.Tests/ai_composer_footer_native/run.py)

键盘焦点依次经过启用的加号、权限、引用、附件、模型、推理强度、发送和会话导航，再到书签。Shift+Tab 沿相反方向，从加号可回主编辑框。附件文字被所在列裁切时，按钮仍参加遍历。 [两端键盘和弹层复测](../tests/performance-baselines/macos-ai-keyboard-order-20261209/README.md)

会话已加载且空闲时，发送箭头即使在空草稿中也可点。没有可提交的消息、条目或练习答案时，只显示输入提示，不建立轮次、不启动请求。

### 加号与附件选取

「+」以独立命令列表显示三个附件入口、三项圈点操作、刷新模型和 AI 设置。菜单行保留 20 点图标列及两条分隔线。Shift+F10、主键或副键可打开；移入一行后，方向键和 Tab 移动高亮，Enter 执行、Esc 回到「+」。点编辑栏可直接放置插入点；从「+」切换到相邻列表时，先点一次转移焦点，再点一次打开。 [KUMA 事件和逐行尺寸](../tests/performance-baselines/windows-ai-composer-2235abb6/add-menu-and-pickers.md)

上传文件添加内容快照，引用文件和文件夹只保存路径。文件可多选，目录只选一个，空目录也有效。使用原生 AppKit 的所属窗口选取器；取消回到「+」，保留草稿，成功添加后选中附件并聚焦编辑栏。浏览器原型仅模拟路径项，不能获得操作系统绝对路径或持久化本机文件授权。 [Mac 选取器复测](../tests/TeXeed.Mac.Tests/ai_composer_attachment_picker_native/Probe.swift) · [原型复测](../prototypes/ai-chat-v02/composer-attachment-options-browser.test.cjs)

### 排队发送与轮次收纳

「待处理消息」停靠在主输入框上方，增减条目不移动编辑框和底栏。标题在左，「继续排队」停靠右侧。每条消息的命令从右向左停靠；编辑在原行换成输入框并立即聚焦，保存后回到列表。发送中的引导不可删除。引导沿原轮继续并保留阅读位置；自动派发或点击「继续排队」产生的新一轮会在响应到达前进入视口。待处理消息不会替换独立的未发送草稿；交接和中断行为见[共同说明](ai-workspace.md)。 [KUMA 布局与操作](../tests/performance-baselines/windows-ai-composer-2235abb6/queue-operations.md) · [原生和原型复测](../tests/performance-baselines/macos-ai-queue-dock-20261207/)

双击已保存轮次的时间或分隔线可折叠或展开该轮。连续折叠的首尾显示「收纳」。双击后合为一行，双击「展开」恢复逐条折叠。重开保留两种状态，回源只打开目标轮次。Windows 和 Mac 均实测了折叠行距、组后间距和操作时的位置。 [原生轮次复测](../tests/TeXeed.Mac.Tests/ai_turn_fold_native/run.py)

AI 阅读区的纵向滚动条宽 14 点，贴齐分栏右边缘。视口左缘距栏边 8 点，首次溢出前后预留相同的滚动条宽度。正文左缘不动，正文、问题和分隔线随阅读视口向右延伸。 [KUMA 和 AppKit 贴边实测](../tests/performance-baselines/macos-ai-reader-edge-20261208/)

拖动 AI 分栏改宽时，正文按现有滚动坐标重新排版。按住分隔器时不会滚动阅读区，松手后恢复滚轮输入。底栏按模型、权限和连接名所需宽度决定何时分行，引用与附件按所在栏的可用宽度裁切。在 520 点宽的复测夹具中，底栏保持 39 点高。 [两端改宽、裁切和阅读位置](../tests/performance-baselines/macos-ai-reader-width-20261209/README.md)

HTTP 会话最后一个中止轮在时间旁提供原位的「↻ 重试」。新轮定位到阅读区后，键盘焦点仍在旧轮的页脚；独立草稿和暂停队列不变。其发送和保存行为见[共同说明](ai-workspace.md)。[KUMA 页脚与落盘对照](../tests/performance-baselines/windows-ai-composer-2235abb6/manual-retry.md) · [原生回环复测](../tests/TeXeed.Mac.Tests/ai_manual_retry_native/run.py)

追问的图片预览是当前窗口拥有的独立模态对话框；关闭后焦点回到读取区的图片。完整表格的横向滚动位置随当前追问保留，调整分栏不改变列的固有宽度。来源的发送和保存见[共同说明](ai-workspace.md)。[KUMA 对照、原生坐标和配对复测](../tests/performance-baselines/macos-ai-branch-origin-media-20261207/)

展开的轮号悬挂在提问左侧，对齐提问或纯引文的首行字形。提问、回复时间和分隔线与回答正文共用左边缘。回复时间右侧的空白和页脚下沿可直接打开本轮的整理、AI 改稿和编辑历史菜单。 [原生布局、命中范围与 Windows 页脚读数](../tests/performance-baselines/macos-ai-turn-alignment-20261206/)

回答进行中，可点「引导当前任务」，也可把已排队的下一条消息转为引导。引导在当前模型流或正在执行的项目工具结束后随原轮继续，保留已有正文、已完成工具、独立草稿以及发送时的引用和附件。进程中断且交接结果不明时，保留消息等待显式重试。两端以回环服务对照原轮继续、排队转换和窄窗操作。 [原生引导复测](../tests/TeXeed.Mac.Tests/ai_queue_native/run.py) [交接与中断复测](../tests/TeXeed.Mac.Tests/ai_steering_bridge.py)

双击回答标题可折叠或展开该节。追问回源和公式引用跳转只展开目标正文必需的上级标题，保留相邻章节和独立轮次的折叠。重开后恢复标题状态。Mac 原生复测检查回源居中、重开及改稿前后的定位，Windows 原版专项检查标题折叠、回源和书签。 [标题及回源复测](../tests/TeXeed.Mac.Tests/ai_heading_fold_native/run.py)

从追问返回改过的行间公式时，源链接所在行的顶边对齐阅读视口中线。追问仍保留发起时的公式快照。 [KUMA 与 AppKit 坐标及复测](../tests/performance-baselines/macos-ai-revised-formula-return-20261208/)

打开或新建会话、保存主草稿和更换模型时，AppKit 只接收目标会话的正文。其他会话的 ID、标题及父会话 ID 用于更新标签和关系图。发送、改稿等操作仍可返回完整快照。

打开标签、查询关系图与保存阅读位置时，桥接读取项目 JSON，按需还原目标会话、恢复日志或引用实际涉及的轮次列表。其余会话保留原始数组，写回整本笔记之前先还原全部会话。若某个关闭的标签包含无法解析的轮次字段，仍可阅读无关标签，整本写入会中止并保留原文件。

阅读区停滚后单独写入本会话的 .position 文件，文件名由项目笔记路径和会话 ID 的 SHA-256 摘要组成。位置文件缺失、损坏或目标轮次已删除时沿用笔记中的位置。删除会话成功后清理对应位置。桥接仍读取项目 JSON 校验轮次，滚动不触发整本重写。

全展开长会话中，轮号、分隔线、折叠行及对应焦点控件按可见文字范围定位。纯文字不扫描公式及图片附件。[百轮双向滚动验证](ui-layout-and-performance.md#全展开百轮会话)

在同一份 11 轮会话中，两端从底部向上经过长首轮和折叠区，再显式跳到第 10 轮。Mac 在公式延迟排版、停手和反向滚动时保留同一行的屏幕位置。回答进行中滚回前文，后续增量和整轮的保存更新都保持当前阅读位置。原来在底部时，新答复跟随底部，手势可随时取消跟随。 [原生冷开和长会话复测](../tests/TeXeed.Mac.Tests/ai_cold_reader_native/run.py)

Markdown 自定义分栏沿用[共用的宽窄布局和复制规则](ai-workspace.md#连接与会话)。宽版各列属于同一 TextKit 文本容器，同一侧改宽不重建会话，空列保留列边界。窄版列内标题可折叠，宽版列内标题显示编号，不显示折叠入口。收窄时恢复已保存的折叠状态。 [KUMA 布局与 AppKit 复测](../tests/performance-baselines/macos-ai-reading-columns-20261207/)

Windows 会话的分栏书签与批注可在 Mac 宽窄布局中恢复到原段落、公式或混合引文。宽版未显示的列间直接子段不显示标记，回到窄版可再次定位。不能唯一确定来源时不跳到其他段落；既有锚点和草稿不重写。

### 书签与跳转

正文和表格中的「🗨️ [轮次号]」跳到同一会话的目标轮顶部。按下时焦点留在来源按钮，松开才跳转；拖出按钮再松手不跳。移开指针时去掉悬停背景，但不移走键盘焦点。来源有焦点时可按 Enter，或按下并松开空格重跳；Tab 到来源轮的答复状态，不逐个经过相邻按钮。 [KUMA、原生和原型复测](../tests/performance-baselines/macos-ai-inline-button-state-20261207/)

「🗨️ 子会话标题」是一个完整的行内按钮，较长的标题只在按钮内部折行，不占用表格的源文字列宽。按下取焦点，松开才打开子会话，焦点留在项目窗口，输入框不抢焦点。从「追问出处」按「返回原文」时，原引文回到视口中央，保留原会话的正文选区、输入框选区和未发送草稿。正文选区在重新聚焦前不显示高亮。 [KUMA、AppKit 和原型复测](../tests/performance-baselines/macos-ai-cross-branch-link-20261207/)

等待答复时，提问右键提供「为所选内容添加标签」「复制」「全选」。提问可靠保存后，可以立即为纯文字提问添加书签，标记和搜索结果随即出现。带引用的实时提问「全选」同时选中问题和已送引文。提问正在保存或本轮带有引用时，添加标签项显示原因，复制与全选继续可用。答复结束后，带引用的提问恢复添加标签。 [Windows 原版实测](../tests/performance-baselines/macos-ai-live-question-menu-20261206/windows-2235abb.json) · [Mac 原生复测](../tests/TeXeed.Mac.Tests/ai_live_question_native/run.py)

会话内用 ⌘G 或 Ctrl+G 打开书签栏，焦点、排序和跳转沿用[书签与跳转](ai-workspace.md#书签与跳转)的规则。排序和浮球位置随会话保存，也可独立删除某条标签。同行的多条书签共用一枚左侧旗。折叠时只显示当前正文位置已有的标签。 [书签栏键盘和控件坐标](../tests/performance-baselines/macos-ai-bookmark-keyboard-20261209/) · [阅读区旗标](../tests/performance-baselines/macos-ai-bookmark-flags-20261206/)

### 公式与表格


AI 回答中的普通表格与正文同左边缘，各列自然宽度限制在 80–360 点，空间充足时按比例填满，溢出时由表格自己的 12 点横滚轨处理。各单元格使用 25 点行框、左右各 9 点、上下各 6 点，段后 10 点和 1 点底线由所属单元格计算。表头为正文字重；与原版阅读区一致，Markdown 对齐标记不改变阅读区左对齐。单击内表后 Tab 跳到该轮答复时间。普通 Markdown 文档表格的编辑不受影响。[两端实测与复验](../tests/performance-baselines/macos-ai-ordinary-table-20261207/)

两端以同一份请求夹具生成行内公式 `$x^2$`、带编号（1）的行间分式、两列表格中含公式的单元格和公式引用。Win 用 WPF 0.6.20 `2235abb`，Mac 用 AppKit，均由本机 LaTeX 和 dvisvgm 生成公式图形。Mac 使用 TeX 图形的实际基线对齐正文。

行间公式右侧编号、公式引用浮窗和历史公式预览使用同一款 13 点 Times New Roman。正文中的行内公式引用维持 18 点。 [编号字形与操作复测](../tests/performance-baselines/macos-ai-display-number-font-20261206/)

1. 右键选中分式，写入「为什么？」并发送批注。
2. 从同一个分式新开追问，核对上游问题与整条公式进入请求，再经正文链接和追问来源往返。
3. 在原轮手动将 `x^2` 改成 `x^3` 并保存，再用 AI 将分式右侧的 `c` 改成 `d`、表格「比例」改成「比值」。
4. 重开后核对编号和公式引用仍指向同一道式子。旧批注和追问保留原来的 `c`，回源定位最新版 `d`。历史作者与两种修订对应。

Windows 的完整公式批注专项及同夹具流程均通过。另两项扩展 UI 专项分别停在 Twemoji 绘制和光标像素取样。Mac 测试通过实际渲染核对三个 TeX 图形、表格的原生行列和改稿后的公式变化。

旧 Mac 版 `2a092ed` 与本版分别冷启动七次，按版本交错，均使用同一 AppKit 夹具和本地模型。首次正文中位数由 559.17 ms 变为 554.29 ms。到旧版源文完整显示或新版公式、表格渲染完成的时间分别为 559.28 和 1,023.98 ms。默认 malloc 区净在用字节从 3,296,976 增至 4,326,768，两个版本均有 16 个可见原生控件。这是进程净在用量，未测累计或桥接进程分配。[原始样本](../tests/performance-baselines/macos-ai-rich-20261205/)

Mac 的行内和行间公式、公式引用预览直接按主题色绘制 TeX 轮廓，不使用位图保存公式外观。原生 2× 窗口预热后，录制的 4× 和 8× 矢量样本没有图片对象，重复换色不改变公式尺寸、分片或长式滚动位置。相同夹具的七对复测中，预热后行内三片的配对中位重绘成本增加 0.416 ms，长式横滚和引用预览无退化，可见控件数仍为 9。进程初次扩充缓冲约多保留 0.59 MB，预热后逐次重绘的活跃堆无稳定增量。 [原生复测](../tests/TeXeed.Mac.Tests/ai_formula_vector_native/run.py) · [样本和测量条件](../tests/performance-baselines/macos-ai-formula-vector-20261206/)

#### AI 回答的围栏代码

代码块沿用正文的选择器和阅读滚动容器，不另建输入框、行号或横滚区。用 Cascadia Mono Regular 14 点、23 点行框，保留源码缩进和空行；长逻辑行在当前栏内折行。代码底色距文字上下左右各 14 点，正文到块的间隔为 10 点，块到正文为 14 点。右键「复制所在段落」复制整个围栏内的源码，选择局部再复制则保留该选择内的实际换行和缩进，不加入视觉折行或围栏标记。[KUMA 原版位置、原生和原型复测](../tests/performance-baselines/macos-ai-fenced-code-20261207/)

回答普通换行和显式硬换行均另起一行。转义文字和 Markdown 引用定义沿用 Windows 的显示及复制规则；合法引用显示标签，定义留在原文而不占阅读行。行间公式前后的同行文字各自排成正文段。显示和复制不改动已保存的 Markdown。 [深浅主题与折行复测](../tests/performance-baselines/macos-ai-reading-lexical-20261207/)

#### AI 回答的引用段

引用段沿用阅读区的选择和滚动。每层左侧为 3 点主题色线和 14 点内边距，嵌套引用再缩进一层；结束后正文回到原来的左缘。段内和跨层复制不包含 Markdown 引用标记，转义写入的字面 `>` 保留。「复制所在段落」只复制所点的段，不复制整个引用容器。[KUMA、AppKit 与原型复测](../tests/performance-baselines/macos-ai-reading-quotes-20261207/)

有序、无序列表的标记悬挂在正文列左侧，折行继续从正文列开始；有序列表以末项位数确定整列缩进。复制列表文字不含编号和圆点。[布局与复制实测](../tests/performance-baselines/macos-ai-reading-lists-20261207/) 同一项的手工续行和多段内容沿用所属文字列。列表与引用互相嵌套时，缩进由外至内叠加，引用色线从所属父容器的正文列起。[续行与混合嵌套实测](../tests/performance-baselines/macos-ai-reading-list-edges-20261207/)

Markdown 分隔线沿用所属正文、列表或引用的左右边界。复制分隔线两侧的文字时不带上标记。紧跟文字行的 Setext 下划线仍用于生成标题，不另画横线。[实测](../tests/performance-baselines/macos-ai-reading-thematic-20261207/)

行内标记的斜体、强调色和删除线保持正文的字号与基线；复制选区不带格式定界符。[行内排版与复制实测](../tests/performance-baselines/macos-ai-reading-inline-markup-20261207/)

#### 长行内公式折行

两端加载同一份中文会话，由本机 TeX Live 排版环公式、长求和式、下标、分式和带幂括号。缩窗时，公式先使用当前正文行的剩余宽度，再从正文左边继续。各分片在本行与正文对齐，下标、分式以及括号内部保持完整。可用断点沿用 Windows 的 TeX 运算符规则，并核对断点两侧的实际字形边界。 [共用会话](../tests/TeXeed.Mac.Tests/ai_resize_native/conversation.md)

扣除阅读区内边距后，在 510 和 282 点的有效宽度下，环公式在两端都是首行两片、续行一片。长加法式分别为首行九片、续行一片和首行四片、续行六片。续行从正文左边缘开始，与上一行相隔 28.125 点。510 点档环公式起点距正文左边缘约 400.25 点，282 点档约 130.25 点。两端英文和数字使用随包提供的 IBM Plex Sans Regular，并启用 `ss04`。Mac 使用系统冬青黑体简体中文 W3，Windows 虚拟机的实际字形记录显示中文使用 Microsoft YaHei Regular 回退。

从续行右键选择及拖选，复制都得到一份完整的 TeX 源文。两端从续行打开批注并发送，再从公式开追问。确认模型收到完整引文，点击来源返回原轮。宽窄两种布局和关闭重开后的来源都按当前公式位置解析。

复制回答中的公式使用与 Windows 相同的纯文字格式。行内公式以一对美元符号括起，两侧各留一个空格。行间公式以双美元符号括起，保留公式内容、标签和编号指令。复制宽度变化后折行的公式仍输出一份完整 TeX。会话引用保留记载时的原文与定位数据。 [AppKit 剪贴板格式复测](../tests/TeXeed.Mac.Tests/ai_clipboard_native/run.py)

#### 宽表格横向滚动

同一会话包含一张六列表格。两端缩窗，从左边标记横向滚到最右列的标记，阅读区纵向位置和相邻正文保持稳定。窗口放宽至容纳全部列时收起横向滚动条，缩回后恢复可滚动。Mac 用原生表格文本和独立的 `NSScrollView`，单元格保留原有的文字选择、公式和练习输入。

Mac 从仓库根目录运行 `python3 tests/TeXeed.Mac.Tests/ai_resize_native/run.py`，使用打包版桥接和 AppKit 窗口复测。桥接和 SVG 像素断言的入口为 `tests/TeXeed.Mac.Tests/ai_math_breaks_bridge.py`。 [性能对照和方法](ui-layout-and-performance.md#macos-ai-长公式折行和宽表格滚动2026-12-05)

触控板改变主要滚动方向后，表格只移动横向位置，纵向事件和随后停手、惯性阶段由阅读区接收。Shift 与滚轮可横滚表格，当前文字选区保留。 [AppKit 事件与对照](../tests/performance-baselines/macos-ai-table-wheel-20261206/)

Mac 阅读区的彩色 emoji 以 Noto Emoji 2.048 的矢量字体绘制，缺字改用矢量 Twemoji；两者都没有的字符保留 Unicode 并显示系统轮廓占位。正文气泡在行内偏下，追问前缀 `🗨️` 对齐相邻文字的可见中轴，跨会话链接显示完整标题。分支和发送引文、待发送引用预览走随前景着色的单色矢量字形；Mac 采用 Noto 的轮廓，不称其为 Windows 所用 Segoe UI Emoji 的同一轮廓。复制正文仍略去自动添加的追问链接。 [Windows 实际图块、字形及复制记录](../tests/performance-baselines/windows-ai-composer-2235abb6/reading-emoji.md) · [Mac 原生矢量验收](../tests/TeXeed.Mac.Tests/ai_reading_emoji_native/run.py)

用原生阅读区和整理段落确认字形与原有引用操作。Mac Chromium 的两条追问链接夹具对照构建 18，七次配对测量中，连续十二次渲染及布局稳定的中位耗时由 20.3 ms 变为 20.1 ms，净保留的 JavaScript 堆用量由 135,096 字节变为 139,100 字节，可见控件均为 5 个。深色主题里正文与气泡的可见中线相差 0.5 CSS 像素。[样本和测量入口](../tests/performance-baselines/macos-ai-emoji-20261205/)

### 会话查找、表格链接与公式校验

焦点在 AI 会话时，⌘F 打开会话查找。用向上、向下按钮在命中轮次之间跳转，Esc 返回输入框。表格内的普通链接与公式引用在单元格内就地操作。三张表的原生复测覆盖选字、行内链接、公式预览、草稿提交及解锁，核对相邻正文的屏幕位置。 [复测脚本](../tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py)

AI 回答中的普通单元格没有选区时，右键会选中整表。「复制所选」按阅读顺序换行复制单元格，并保留公式的 TeX。「复制所在段落」复制所点单元格。选区跨过整张表时，同样复制排版后的内容。批注、标签和追问仍使用选中区域的原来源。 [整表复制复测](../tests/performance-baselines/macos-ai-table-clipboard-20261206/)

会话查找按 Windows 的字符序列忽略大小写。`Straße` 与 `STRASSE` 分别匹配各自的字序，预组字符与分解字符各自可查。查询前后的普通空格会去除，零宽空格保留。换词后，上一词条的首个命中若仍匹配，就定位该轮。改稿保存后，打开的查找栏按最新已保存的正文更新结果。 [同夹具原生复测](../tests/TeXeed.Mac.Tests/ai_conversation_search_native/run.py)

短行间公式随阅读区缩放，编号保留在同一行右侧。窗口宽 970 → 620 → 970 点时，右键编号能选中整条公式，同一段相邻正文保持原位置。 [缩放复测](../tests/performance-baselines/macos-ai-display-formula-layout-20261206/)

回答中的行间公式超宽时可以在公式区域横向滚动，编号固定在同一行右侧。触控板纵向滚动交给会话阅读区。滚到公式右端后，可以跨过公式拖选正文，也可以用公式或编号的右键菜单选中整条 TeX，批注后新开追问、再回到原式。 [原生和原型同夹具复测](../tests/performance-baselines/macos-ai-wide-display-formula-20261206/)

追问首轮发送前，出处中的超宽行间公式也可横滚，原编号与「追问出处」留在阅读区。缩放窗口、返回父会话并再次打开追问时，均可继续编辑先前保存的首轮草稿。 [追问首次草稿同夹具复测](../tests/performance-baselines/macos-ai-draft-origin-formula-20261206/)

右键点行间公式编号或字形会选中整条公式。点编号右侧留白保留已有选区。点编号前的空白会清除选区，菜单仍可复制该公式段。等待确认答案时可以为已生成的正文保存批注和标签，也可以新开追问。两端复测回源后重新选中同一段文字，主草稿和未确认的答案均保留。 [Windows 与 Mac 原生复测](../tests/performance-baselines/macos-ai-context-20261205/README.md)

在已保存的中止回答中，选中文字可从右键菜单直接批注、开辟追问会话或添加标签。追问的「追问出处」定位到原来的文字。用本地 Responses 回环让真实回复先输出一段文字，再从原生「停止」中止，重开后验证了三项保存和回源，并核对同时输入的主草稿及旧轮。正在生成的回答要等本轮完成或停止并保存后再作来源。 [AppKit 复测](../tests/TeXeed.Mac.Tests/ai_stopped_answer_native/run.py)

在答复时间、同行右侧留白、下方间隙或分隔线上松开右键，打开本轮的整理、AI 改稿和编辑历史。左栏和分隔线下方的空白保留原焦点及选区。焦点在正文或主输入框时，轮尾菜单保留所在控件、选区及阅读位置。 [KUMA 事件与 AppKit 复测](../tests/performance-baselines/macos-ai-composer-menu-20261209/)

在主输入框按下右键时，焦点进入输入框。松开时根据落点保留原选区或移动光标，再显示剪切、复制、粘贴。Shift+F10 从当前光标打开同一菜单。 [原生与原型复测](../tests/performance-baselines/macos-ai-composer-menu-20261209/)

答复、提问、轮尾与主输入框菜单的标题和快捷键共用 Microsoft YaHei UI Regular 12 点及各自行基线。应用优先读取私有字库中的匹配字面。正文与主输入框使用各自的菜单文字起点和行间距。 [KUMA 与 Mac 字形对照](../tests/performance-baselines/macos-ai-menu-typography-20261209/)

右击已发送提问时，阅读区在按下阶段取得焦点。答复、已发送提问、轮尾和主输入框菜单初开时保留来源窗口的焦点。移入启用项后开始菜单导航，Down 与 Tab 前进，Shift+Tab 后退。Esc 返回来源焦点并保留选区和草稿。 [KUMA 事件及 Mac 键窗复测](../tests/performance-baselines/macos-ai-menu-focus-20261209/)

各提问、已发送引文列表及答复段保留各自的选区。右击时切回目标文本原先的选区。右击提问选区外保留选区，右击答复选区外收起本段选区。单击轮尾后焦点进入阅读滚动区，原选区仍可在对应文本中调出。 [KUMA、原生和原型复测](../tests/performance-baselines/macos-ai-reading-selection-20261209/)

焦点在回答正文、表格或已发送引文时，按 Shift+F10 从光标或选区的活动端打开相应菜单。保留当前选区和阅读位置。光标在正文中而没有选区时，可复制或整理所在段落，批注命令进入选区模式。答复时间仍打开整轮菜单。 [原生键盘菜单复测](../tests/performance-baselines/macos-ai-answer-keyboard-context-20261206/)

编辑历史默认显示本轮最新保存稿，可以切换到历次用户稿、AI 稿和原答。历史版本中的相对图片从打开的项目目录读取，切换版本后展示该版引用的图片。正文图片沿用固定的阅读行高，从所在行的基线向上绘制，可能覆盖前文；阅读区边界裁切溢出的部分。点图仍打开完整原图。 [KUMA 对照与原生复测](../tests/performance-baselines/macos-ai-history-picture-flow-20261207/)

旧引用若只能确认所选文字，无法唯一确认当时的整轮稿件，「原文已更新」打开「批注时的原文」，只显示当时保存的选区。图片引文显示保存的替代文字，公式沿用矢量排版。可同时打开多个，只读窗不限制主窗口输入。Tab 进入正文，Esc 不关闭；用关闭按钮或 ⌘W 关闭。 [双端测量与复测](../tests/performance-baselines/macos-ai-captured-excerpt-20261207/)

点击历史稿里的跨轮公式引用，原位显示该版本保存的公式和编号。当前目标改号、换稿或删除后，历史仍可预览保存的公式。双击同一历史稿内的公式引用会关闭预览并定位公式。 [两端历史公式复测](../tests/performance-baselines/macos-ai-history-equation-20261206/)

右键点已发送引文的序号、文字或其他折行，菜单保留原有选区。全选只选当前引文块，复制时省略序号。引文标签保存与 Windows 一致的来源块和偏移，重开后定位到相应引文。两端在 620 和 430 宽度的窗口实测了折行、复制和重开定位。 [原版事件与 AppKit 复测](../tests/performance-baselines/macos-ai-sent-citation-20261205/README.md)

答复结束时用本机 TeX 引擎校验公式。回环夹具送来 `\frac{x^2^3}{2}`，由 TeX 实际报告双重上标。修正请求带上诊断，修正版 `\frac{x^{2^3}}{2}` 通过后保存并生成可复用的公式图形。长会话切换或重开时复用版本仍匹配的历史摘要；旧答改过后按当前内容重做摘要。 [公式校验复测](../tests/TeXeed.Mac.Tests/ai_answer_math_proof_bridge.py) [摘要和追问复测](../tests/TeXeed.Mac.Tests/ai_context_memory_bridge.py)

### 回答原位整理

回答段落的「整理这一段」把源码编辑器放在该段原处。其余轮次和段落继续排版，阅读区沿用同一滚动位置。Esc 或段落失焦后重新排版，草稿可继续修改。焦点在整理中的段落或同轮的整理阅读行时，⌘S 保存本轮并记录用户修订。切到 PDF、其他轮次、主输入框或源码后，⌘S 按工作区文件保存规则执行，整理稿可回到原段续改。文件菜单随焦点显示「完成整理」「保存」或「保存并编译」。行内公式源码和受保护的会话引用仍随段落处理。 [保存焦点原生复测](../tests/performance-baselines/macos-revision-save-focus-20261206/)

Windows 原版和 Mac 使用 740×720 的窗口打开同一份 40 轮会话，将第 18 轮的第 44 段放在阅读区顶边下 150 个逻辑单位。从右键进入整理，在第四个 UTF‑16 位置拆段，按 Backspace 合段，追加校对文字，保存后重开。两端各只有一个源码编辑器，Mac 打开和回到阅读时的段落位移均在 0.4 点内。另验证了 Esc 先返回排版再保存的路径。可用 Ctrl+Z 或 ⌘Z 逐步撤销输入、拆段、合段及删段。带两条追问引用的原生夹具验证了引用次序、所属段落、光标和操作前尚未落盘的稿件。[原生复测入口](../tests/TeXeed.Mac.Tests/ai_revision_viewport_native/)

整理区沿用阅读字体和 18 点字号。左右键在段首或段尾进入相邻段落，上下键在首个或最后一个实际显示行才跨段。向前进入段首，向后进入正文末尾并留在尾随追问引用之前。公式和表格以只读内容获得焦点，Enter 可在其后插入段落，Shift+Enter 可在其前插入段落。撤销后回到原有只读内容。

以相同的 416 个逻辑单位可用宽度实测。Windows 原版和 Mac 的长段断行均位于 UTF‑16 偏移 47、96 和 149，两端都核对了行内移动、跨段、尾随引用、只读公式表格和插入后的撤销。[原生复测入口](../tests/TeXeed.Mac.Tests/ai_revision_viewport_native/)

### 回答正文中的图片

AI 回答可以显示项目相对路径、本地文件地址和 HTTP 图片。带空格的相对路径可用 `%20`。无法读取时显示替代文字与加载结果。`data:` 地址在 Markdown 回答中显示为「[图片]」及替代文字。

右键点图选择整幅，沿用正文的批注、追问、标签、复制和整理菜单。图像批注及追问保留图片地址、来源轮次与版本。引用预览优先显示替代文字，缺失时显示图片前后文。追问首轮的阅读区显示来源图片，可返回原文位置。单击图片，或在图片位置按 Return 或空格，打开预览。预览提供适应、原尺寸、双轴滚动和逐级缩放，按 Esc 关闭并回到阅读区。

图片预览最小化后，项目窗口仍受预览的模态输入约束。从程序坞恢复时沿用先前的缩放、滚动位置和按钮焦点。按 Esc 关闭后，焦点回到原图，正文选区和草稿保留。 [前台 AppKit 与 KUMA 窗口命令复测](../tests/performance-baselines/macos-ai-image-lifecycle-20261209/)

普通正文图片沿用[共同排版规则](ai-workspace.md)。Mac 的连续阅读区为每个答复段单独计算裁切顶边，并只给实际显示的图片区域挂载控件。点中显示区域仍选取完整图片，而不是把裁切区域记进批注；预览保留原始像素。620 和 430 点宽的面板中，大图分别缩至 485 和 295 点，左缘均在面板第 56 点。宽表格使用同一可用宽度，在表内横向滚动；已发送引文分别使用 511 和 321 点的折行宽度。[图片排版和交互复测](../tests/performance-baselines/macos-ai-answer-picture-flow-20261207/) · [正文、宽表与引文复测](../tests/TeXeed.Mac.Tests/ai_reading_lanes_native/run.py)

AI 阅读区的鼠标拖动沿用[共同说明](ai-workspace.md)。双键捕获前已存在的正文选区会保留。先按右键命中图片或公式时，该选区在拖动后仍可用于复制或批注。普通右键仍在松手时打开菜单。[KUMA 与 AppKit 鼠标复测](../tests/performance-baselines/macos-ai-reader-drag-20261208/)

答复表格中的 TeX 片段参与列宽计算。对于被拆成数行的行内公式，位于同一公式内部且仅含公式片段的行使用 TeX 片段的基线，首尾行仍使用单元格的文字基线。左键重新框选会把旧选区收至新按下处，键盘焦点留在表格阅读区。 [KUMA 与 AppKit 表格复测](../tests/performance-baselines/macos-ai-formula-table-20261208/)

答复表格的右键菜单按[共同说明](ai-workspace.md)处理按下与松开。菜单初现时保持原焦点，进入菜单项后菜单接收焦点，按 Esc 关闭并恢复原焦点。按住右键从表格拖到回答正文或主输入框再松开时，由落点决定菜单。表格横轨菜单的步进为 16 点，翻页为当前视区宽度。 [KUMA 与 AppKit 的事件顺序和菜单尺寸](../tests/performance-baselines/macos-ai-table-context-20261208/)

普通答复和编辑历史共用图片预览窗。窗口按来源窗居中，默认外框为 1000×720 点。客户区从顶边下 29 点开始，左右和底部留 6.5 点。工具栏在客户区顶边下 12 点居中，文字和百分比共用微软雅黑 UI 12 点及同一基线。图片视区的四边各留 16 点，滚动条只占用发生溢出的轴。打开后「关闭」先获焦，Tab 和 Shift+Tab 在五个工具按钮间循环。关闭后焦点回到发起预览的图片。[KUMA 与 AppKit 复测](../tests/performance-baselines/macos-ai-picture-preview-20261208/)

### 练习

普通练习支持文本、多行、单选、多选与文件附件，表单值独立保存。发出下一条消息时记录提交并锁定字段。需要确认的题先保留草稿，点击「确认并继续」后在原轮续答，可重开恢复、重试或结束。判题结果标在原题相应字段上。Windows 的 `--ai-forms-only`、`--ai-turn-input-only` 均通过。两端选中「看例子」后重开，作答仍在，点击「确认并继续」才向模型发送。Mac 原生另验证了表格内文本框、多选、同轮中断后重试、继续回答第二道多行题，以及重开保留两次已提交答案和主输入框草稿。桥接专项验证了练习附件和判题。

练习表中相邻的文字、公式、链接与作答框共用单元格顶边，文字与公式按同一行基线排版。Mac 按 Windows 的文字布局单位确定列边界，先计算折行，再用最高单元格确定该行高度。宽表按表自身滚动，表外正文留在阅读区。 [KUMA 与 AppKit 的混合表格坐标和折行复测](../tests/performance-baselines/macos-ai-mixed-table-layout-20261208/)

在同一会话中，已经判题的早期练习仍可整理和请 AI 润色。改稿保留原有作答控件、以往提交与判题记录；后面的同轮确认作答和主输入框草稿不随改稿改变。原答、手动整理和 AI 改稿依次记入该练习所属轮次。 [练习、判题、同轮确认和改稿的回环复测](../tests/TeXeed.Mac.Tests/ai_practice_bridge.py)

非 agy 连接的普通会话、原轮改稿和相关轮次复核可按 [共同说明](ai-workspace.md) 打开「需要你的决定」。项目窗口保持可操作，关闭决定窗会回到所属项目；中止任务会取消等待。独立决定窗无拟稿展开项。选了方向后，执行前询问仍须另行同意保存。 [KUMA 递归布局与原生回归](../tests/performance-baselines/macos-ai-project-decision-20261207/)

决定窗、改稿审批窗及命令审批窗共用窗口外框。700 点的默认外宽在两侧各留 6.5 点，内容从顶边下 29 点开始。标题栏右侧依次是最小化、最大化／还原、关闭；左侧软件图标及标题栏右键可打开窗口菜单。最小化不结束等待；关闭则不替用户作决定。macOS 由 AppKit 管理拖拽、缩放与窗口激活。 [窗口边界及实测](../tests/performance-baselines/macos-ai-tool-caption-20261207/)

执行前询问的改稿窗口沿用[审批交互](ai-workspace.md#连接与会话)。初次打开由项目窗口拥有，窗口本身先获得焦点，不预选授权动作。原轮及连带轮次都可提交其他意见。拟稿预览使用应用附带的 Cascadia Code Regular；可用的 Microsoft YaHei UI 作为预览的中文后备字体，不随 Mac 应用分发。[KUMA 功能与审批复测](../tests/performance-baselines/macos-ai-revision-approval-20261207/)

审批窗可以与项目来回切换。关闭仍有焦点的审批窗时，项目窗口重新获得焦点。若已切回项目输入框或其他窗口，取消审批请求后保留当前焦点和选区。 [AppKit 窗口激活实测](../tests/performance-baselines/macos-ai-approval-activation-20261208/)

「等待你确认答案」在当前轮页脚，同一行依次显示确认和结束按钮。确认后焦点回工作区，同一页脚切换为等待或生成状态，题目和其他草稿不换位置。[KUMA 坐标及原生回环复测](../tests/performance-baselines/macos-ai-practice-footer-20261207/)

同轮续答中止后，原轮页脚显示中止时间与「↻ 重试」。重试沿用本轮已确认的答案，既往过程记录和下一条草稿随会话保存。较早轮次的题目也可在其原处重试。 [KUMA 和 AppKit 中止及重试复测](../tests/performance-baselines/macos-ai-continuation-retry-20261208/)

独立的单选和复选行使用控件自身的行高。末行选项下面直接连接等待、续答或重试页脚。整理模式中右击锁定表格及行间公式，可从编辑菜单复制原文。 [选项行坐标与菜单复测](../tests/performance-baselines/macos-ai-practice-and-revision-20261208/)

练习的「添加附件」按钮显示当前选择、提交或上次提交的项数。悬停可查看用途、待发送和未勾选的具体文件。发送只携带仍勾选的项，解锁和重开保留上一份提交记录。从该控件点按或右键均可上传文件、引用文件或引用文件夹。 [练习附件复测](../tests/performance-baselines/macos-ai-practice-attachment-state-20261206/)

判题后在对应字段右侧显示 ✓、✕ 或 ?。悬停可读「AI 判定：正确／错误／待核实」及有内容的评语，辅助功能也可从字段读取。评语的长短不增加该行的高度。 [两端判题标记复测](../tests/performance-baselines/macos-ai-grade-mark-20261206/)

练习表首次排版时将已有判题标记计入列宽。就地收到反馈时，单独占满一格的输入框在原有容器内缩窄，给标记让出空间。修改该格答案时收起旧标记，输入恢复原宽，焦点留在原格。标记左侧间隔 5 点，右侧留 2 点，图形以 15 点字形轮廓绘制。✓ 和 ? 使用 IBM Plex Sans。✕ 优先使用用户专属应用资料目录中的 Segoe UI Symbol，其单色轮廓与 Windows 此处采用的同一字形一致。 [KUMA 与 AppKit 的判题、改答和重开坐标](../tests/performance-baselines/macos-ai-mixed-table-grading-20261208/)

同一答复中的练习控件按实际排版位置接受 Tab 和 Shift+Tab；首项向前回到答复正文，末项向后到该轮答复状态。表格可从阅读视口外按需进入遍历。单选和附件按钮接收方向键时可移到同一行的文本框，文本框内的方向键留给光标。 [两端焦点顺序及滚动位置](../tests/performance-baselines/macos-ai-practice-focus-20261208/)

已提交的文本框仍可聚焦和选字。获焦时辅助窗在其下方显示「解锁本轮题目」；Tab 进入按钮，从按钮按 Esc 关闭并回原字段。辅助窗不跟随主阅读区滚动。解锁会等待该轮正在进行的公式排版，期间仍可阅读和移动到本轮别的字段，也可取消。排版失败保留锁定，成功后保留提交记录和当前阅读位置。[KUMA 及原生复测](../tests/performance-baselines/macos-ai-practice-unlock-focus-20261207/)

有待发送消息时，手动解锁会同时保存队列暂停状态。继续排队前可以先修改作答。原消息的顺序、引用、附件和草稿随会话保留，重开后仍可按「继续排队」恢复发送。 [解锁与队列复测](../tests/TeXeed.Mac.Tests/ai_practice_unlock_queue_native/bridge.py)

有效判题也会同时保存反馈和暂停状态。直接发送和排队发送的判题请求都按此顺序处理。队列已有的暂停原因照常保留，普通答复和无效判题沿用原有队列状态。此次判题暂停队列时，下方状态栏立即提示检查答案，重开会话后只恢复原题反馈和队列暂停状态。两端按相同步骤提交答案 9、暂停、重开并继续，点「继续排队」后只发出一条新增请求，原答案和主草稿保留。Mac 的状态提示复用原有控件，可见控件数保持 39，阅读区原点一致。七对排队判题回环中，释放反馈到桥接返回的用时中位数由 62.08 ms 降至 59.18 ms。桥接进程的峰值常驻内存中位数为 93.24 → 93.31 MB，暂停和恢复使用已有控件。 [判题与队列回环复测](../tests/TeXeed.Mac.Tests/ai_practice_grading_queue_bridge.py) · [样本和条件](../tests/performance-baselines/macos-practice-grading-queue-20261206/paired.json) · [两端原生验收](../tests/performance-baselines/macos-practice-grading-queue-20261206/native.json)

独占一行的多行练习框使用 18 点等距更纱黑体和 25 点行高。文字与行号分栏排版，行号与对应逻辑行首个视觉行同基线。输入框默认预留三行，计入自动折行后最多显示八行。仅溢出时出现靠文本框右边缘的 14 点纵轨，达到边界后同方向的后续滚动继续移动阅读区。 [KUMA 对照、AppKit 坐标与配对测量](../tests/performance-baselines/macos-ai-practice-multiline-20261207/)

正文混排的练习控件沿用 Windows 的行高与基线规则。单行框独占一个源码行时仍使用正文可用宽度，缩窄后的续行与原行共用段落间距规则。 [共用练习说明](ai-workspace.md) · [宽窄栏与源码换行的原生复测](../tests/performance-baselines/macos-ai-inline-practice-20261208/)

### ChatGPT OAuth

在 AI 设置选择「新建连接」，类型选「ChatGPT OAuth」，再点「登录 ChatGPT…」。浏览器按系统默认设置打开，授权成功后回到 TeXeed 保存连接。取消会结束本次等待，连接列表仍可操作。授权和刷新令牌保存在 macOS 钥匙串，连接仍使用原有的独占激活规则。

两端用模拟授权实测设置中的取消。Mac 使用本地回调核对 PKCE、state、nonce、签名校验、令牌刷新、取消和钥匙串往返。本轮没有用真实 ChatGPT 账号授予权限。

退出登录先清除所选连接的本机凭据。如果该连接处于激活状态，立即停用它。远端撤销在后台完成，设置页仍可操作。撤销未确认时，设置页指出可在 ChatGPT 设置中断开 TeXeed。 [OAuth 本机复测](../tests/TeXeed.Mac.Tests/chatgpt_oauth_probe/)

连接列表只允许激活已获授权的 ChatGPT 连接。退出登录后再次尝试激活会显示提示，并保留当前激活的其他连接及各自的模型设置。已保存的授权即使令牌过期也能激活，实际请求时按原流程刷新。 [本机切换复测](../tests/performance-baselines/macos-oauth-activation-20261206/README.md)

从欢迎页打开 AI 设置或切换激活连接后，编辑该连接即可查看其模型目录。设置和会话共用同一次目录读取，「刷新模型」可重新请求。更换连接后，晚到的结果不会覆盖当前目录。读取期间修改模型或推理强度，返回的目录仍保留表单中未保存的选择。 [AppKit 与原型复测](../tests/TeXeed.Mac.Tests/ai_settings_models_native/)

### 项目文件写入

AI 可读当前项目的编辑缓冲区、局部替换、新建 TeX、BibTeX 和样式源码，并沿用应用的保存冲突检查。在「完全访问」和「执行前询问」下，项目源码编辑按 Windows 原规则执行。「只读」仍可读取项目资料。路径跨根目录、经符号链接越界和基于过期内容写入均被拒绝。

两端用隔离项目验证 `notes.md` 从 `Original note.` 改为 `Full edit.` 再改成 `Ask-mode edit.`，保存后重开，并在只读状态核对写入拒绝和 `../outside.md` 保持原样。另在两端新建 `chapters/new.tex`，核对 `\section{Tool-created section}` 及末尾一个 LF，重复新建同一路径后原文件字节保持一致。Mac 另核对了读取未保存的草稿、源码撤销及保存后保留 BOM 和 CRLF。Mac 的项目工具还可编译当前入口或指定的项目内 TeX 入口。

AI 保存项目时会等待 Markdown 表格正在处理的原位输入，再保存当前草稿。实测在保持单元格焦点时完成保存，随后撤销仍可恢复该格的草稿内容。 [原生复测](../tests/TeXeed.Mac.Tests/ai_project_save_markdown_native/run.py)

两端加载同一份 ResearchNote 和相同草稿，由 TeX Live 实际编译。默认入口输出两页，备用入口输出三页。备用 PDF 保有自己的 SyncTeX，跳转源文不会更改当前默认入口。再编译带故意错误的 `validation/broken.tex`，定位第 3 行，保留此前可用的 PDF。新建和保存的测试源码按字节核对，只读及越界请求均被拦截。 [Windows 原夹具和 AppKit 复测](../tests/TeXeed.Mac.Tests/ai_project_compile_native/run.py)

在只读权限下可列出目录、分页和搜索源码。目录同时显示已加载源码、未引用源码、白名单构建配置和其他项目资料。搜索优先采用当前未保存的编辑，并包括尚未打开的模板和 README。两端以同一夹具核对分页、匹配顺序和路径约束，记录源文件字节及修改时间。 [跨平台夹具复测](../tests/TeXeed.Mac.Tests/ai_project_inspection_native/run.py)

非 agy 连接检测到本机 PowerShell 时，可在具备项目写权限的会话里请求「允许执行此命令？」；只读会话始终不提供它。Mac 原有的项目写权限不自动授予命令权限。「允许一次」仅限本次；「允许类似」仅在本会话打开期间、当前目录和已批准的命令类别内有效。拒绝、关窗或提交其他意见均不执行。命令获准后先保存项目草稿，执行结束后重新读取磁盘文件；保存冲突时不执行。宿主不会把应用的模型密钥或其他连接环境变量传给 PowerShell。

TeXeed 可复用本机安装的 PowerShell，也可用 [应用私有安装脚本](../scripts/install-macos-powershell.sh)校验并安装 [PowerShell 官方归档](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.9)。该脚本只写当前用户的 TeXeed 支持目录，不修改系统 PATH，不创建任何命令授权。PowerShell 运行于当前 macOS 用户权限，不自动提权；命令应使用 macOS 实际可用的路径和程序。


### AI 阅读区性能

用 760 × 560 点的 AppKit 窗口装入同一份 40 轮主会话和 3 轮追问，分别量首次装入和主会话往返追问，包含文本布局和已投递的主线程任务。每进程预热两次后采七次，按两版交错启动三组，以下取中位数。常驻净堆为前后 `malloc_zone_statistics` 的在用字节差，包含 AppKit 缓存，无法反映操作中的累计分配。

| 操作 | 原 Mac 预览版 `1cf4980` | 本版 |
| --- | ---: | ---: |
| 打开主会话 | 15.85 ms | 18.21 ms |
| 往返追问 | 17.05 ms | 15.95 ms |
| 常驻净堆 | 933,904 B | 1,006,992 B |
| 可见 AppKit 控件 | 9 | 16 |

新控件用于附件、引用、权限和会话操作。阅读区仅在轮次、链接或会话改变时重排，编辑草稿及切换附件勾选复用当前排版。[测量脚本和原始样本](../tests/performance-baselines/macos-ai-parity-20261205/)


## 源码剪切和复制

TeX 源码中键入 `{` 或 `[` 会补上右括号。有选区时包住所选文字并继续选中原文。紧靠相同的右括号键入时，光标跨过它。光标在空括号对之间按 Backspace 会删除整个括号对。注释、转义后的按键和粘贴字符照常输入，包裹和成对删除各可撤销一次。 [原生输入复测](../tests/performance-baselines/macos-source-delimiter-input-20261206/)

TeX 和 Markdown 文稿没有选区时，「剪切」及「复制」取光标所在的逻辑行，保留该行已有的换行。文档末行原样进入剪贴板。把整行内容粘贴回源码编辑器时，从目标逻辑行开头插入并沿用目标文档的换行格式。撤销和重做时同时恢复相应的光标及选区。只读文稿的整行剪切可以复制该行，但不会编辑文稿。所有光标均无选区时，复制取主光标所在行，剪切处理各光标所在的不同逻辑行。Markdown 单元格的剪贴板命令仍作用于本格输入框。 [原生复测脚本](../tests/TeXeed.Mac.Tests/source_clipboard_native/run.py)

在源码正文或行号栏按下右键或 Control 加主键，先按按下位置确定选区，松手时打开源码菜单。在选区内操作所选文字。在选区外收起选区，光标留在鼠标拖选或 Shift 键扩选的移动端，再执行整行命令。多光标选区收起后取最后一个范围的末端。 [选区方向和撤销复测](../tests/performance-baselines/macos-source-context-caret-20261206/README.md) · [Windows 原生按下和松手](https://github.com/winston-wen/TeXeed/actions/runs/47616674115/job/145978263403)

在行号上按下右键或 Control 加主键时，已有选区收起到原活动端。松手时打开同一套源码菜单，复制或剪切作用于光标所在的物理行。 [Windows 与 Mac 行号栏复测](../tests/performance-baselines/macos-source-gutter-context-20261206/)

键盘焦点在源码编辑器时，按 Shift+F10（使用媒体键的键盘可加按 Fn），在光标或选区活动端打开同一菜单。所选文字保持选中，没有选区时「复制」取光标所在的逻辑行。没有选区的「批注到当前会话」进入选区模式。

基础分栏的标签条高 42 点，状态栏高 28 点。左右源码栏均用独立的「展开输出」或「收起输出」按钮，紧跟状态文字并间隔 6 点。状态过长时在按钮前截断，行列号固定在状态栏右端。点击按钮后焦点留在按钮。编译输出位于当前基础源码栏的正文与状态栏之间，切换左右源码时随源码分栏移动，保留「问题」或「完整日志」选项。相邻 PDF 的高度保持不变。 [按钮尺寸、焦点及同栏切换实测](../tests/performance-baselines/macos-compile-output-tab-cycle-20261208/)

## 源码字体与行号

TeX 和 Markdown 源码默认使用 15 点等距更纱黑体 SC，深色优先 Light，浅色使用 Regular。缺字重时使用已安装的 Regular，缺少整套字体时使用系统等宽字体。行号使用正文的实际字体和首个视觉行的基线，栏宽从两位数字起随文档增长。Markdown 原位排版隐藏行号栏。 [原生字形和折行复测](../tests/TeXeed.Mac.Tests/source_gutter_native/run.py)

空白源码开始输入、撤销成空白，以及确认输入法预编辑时，行号沿用 TextKit 的文字基线。深浅主题的 2 倍位图实测行号 1 保持同样的位置和字形。 [空行和输入法复测](../tests/performance-baselines/macos-source-empty-line-baseline-20261206/)

在「排版 → 设置…」可选择已安装的编辑器字体，或键入字体名称。字体下方左侧是编译延迟，右侧是编辑器字号。延迟可设为 400–10000 毫秒，字号可设为 10–30 点。无效值在保存时弹出「检查设置」，确认后回到对应输入框，原输入仍在。保存后两个源码栏与已有标签一起使用新的设置，重开仍沿用。留空字体可恢复默认字族。Markdown 原位排版使用自己的字体，正文字号为源码字号加 1 点，最低 12 点。源码默认 15 点时，原位正文为 16 点。[原生设置复测](../tests/TeXeed.Mac.Tests/source_font_settings_native/run.py)

光标所在的逻辑行在正文区显示底色，覆盖该行的所有折行。切到查找框时保留当前行底色。Markdown 原位排版隐藏这层底色。

TeX 和 Markdown 源码滚动到底时，末行可以到达视口顶端的正文起始线。滚动保留光标和选区。Markdown 原位排版保持普通的文档边界。 [原生文末滚动复测](../tests/performance-baselines/macos-source-end-scroll-20261206/)

源码选择比例字体时保留该字体的字形，并按字号的一半安排英文等半宽字符。中文和适用的 emoji 占两格。已有 Tab 及按 Tab 输入空格都按逻辑行列号计算，折行后沿用这一列。行号使用已选的源码字体，光标来到需要回退字体的汉字前也继续使用该字族。两端用相同的中英文、合成字符和 emoji 夹具核对了光标位置，并在相同窗格宽度验证续行 Tab。 [原生复测](../tests/TeXeed.Mac.Tests/source_fixed_grid_native/run.py)

## Markdown 原位编辑对照

Markdown 在同一个源码标签内就地排版。右键「格式化文档」在 Markdown 中保留当前内容；TeX 标签从原菜单执行格式化。光标进入粗体、斜体或公式时，当前范围显示原始写法，移开后恢复排版。用「编辑 → 切换到 Markdown 源码」或 ⌘/ 查看全篇源码，菜单随后显示「切换到就地编辑」。独立 Markdown 项目隐藏编译输出入口，「文件」菜单显示「保存」。切换保留文档草稿、撤销记录、光标和顶部可见行。文档大纲使用 Markdown 标题，修改后跟随草稿更新。

独立 Markdown 的「项目文件」显示文稿所在目录并随磁盘变化更新。从树中点开文件后，键盘焦点留在树中。用「文件 → 打开」加入同目录的 Markdown 后，焦点进入编辑器。两种方式都保留已开的标签及草稿。⌘S 保存活动标签，其他未保存的草稿仍可继续编辑。 [Mac 原生复测](../tests/TeXeed.Mac.Tests/markdown_project_workspace_native/run.py) · [Windows 同夹具](../tests/performance-baselines/macos-markdown-project-workspace-20261206/windows-2235abb.json)

源码的「编辑」菜单、右键菜单和 ⌘Z／⌘⇧Z 共用当前文件的撤销与重做记录。切到另一文件再回来，仍可继续本文件的撤销和重做。Markdown 原位表格也沿用所属文档的撤销与重做记录。 [原生复测，使用 --source-undo](../tests/TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)

原位格中分别进入草稿的修改可逐次撤销与重做，在正文和原位格中都可操作。每次撤销恢复本次格内输入前的正文光标与选区，重做按文字长度移动其位置。焦点留在当前正文或单元格。按 Esc 后再选择正文，稍后返回的格内输入保留此次主动选择。 [原生复测，使用 --cell-undo-selection](../tests/TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)

Markdown 表格的输入尚在提交时，切换源码标签会等这次输入完成。连续点按多个源码标签后，打开最后所点的标签，原格输入仍保留在主稿草稿中。 [原生复测，使用 --tab-order](../tests/TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)

原位排版的链接随主题使用强调色并保留下划线。行内代码使用等宽字体，底色沿用主题面板色。深浅主题切换保持原有光标和源码内容。 [原生颜色与切换记录](../tests/performance-baselines/macos-markdown-inline-theme-20261206/)

在原位排版和 Markdown 源码中，Return 沿用物理行的空格和 Tab 缩进。拆分文本或替换选区后，光标停在新一行的缩进末尾。换行沿用所在行的分隔符，未以换行结尾的末行沿用上一行。同一次撤销恢复换行、缩进和原选区。原位表格沿用单元格内的 Enter 操作。两端用两份 UTF-8 BOM 和 CRLF 夹具实测了嵌套列表里新增同级子项，以及源码中用 Shift+Return 替换选区并保留 Tab、空格和剩余文字。两份文件保存后的 SHA-256 均一致。重做选区换行时，两端都选中新插入的换行。Mac 实测 CRLF 夹具仅选中两个 UTF-16 单元，按向右键将光标放在新行开头的偏移 9。LF 夹具仅选中一个单元。 [Windows 事件记录](../tests/performance-baselines/macos-markdown-newline-20261206/windows-2235abb.json) · [Mac 重做与文件字节](../tests/performance-baselines/macos-markdown-newline-20261206/matching-fixtures-redo-appkit.json)

七对样本中，从 Return 到异步排版完成的用时中位数为 225.65 → 224.58 ms，净存活堆内存的配对差中位数为 −174,352 字节，可见源码控件数未变。 [原生回归](../tests/TeXeed.Mac.Tests/markdown_newline_native/run.py) · [原始字节与配对样本](../tests/performance-baselines/macos-markdown-newline-20261206/)

CRLF 夹具的七对源码重做样本中，从重做到完成源码布局的用时中位数为 1.14 → 1.42 ms。重做时额外绘制换行选区，可见源码控件数未变，净存活堆内存的配对差中位数为 −704 字节。 [重做配对样本](../tests/performance-baselines/macos-markdown-newline-20261206/redo-paired.json)

单击表格进入单元格。Tab 和 Shift+Tab 移动并选中相邻单元格的内容，Enter 或 Esc 立即返回表格后的正文并保留输入。接着点击另一张表或正文时，焦点和光标留在新位置，先前的单元格内容继续写入草稿。表格沿用整篇文档的撤销、重做和保存。缩窄窗口时，单元格中的长输入换行，其他单元格保持排版。 [双表焦点复测](../tests/performance-baselines/macos-markdown-cell-focus-20261206/)

单元格连续输入时，每次生效的输入都可单独撤销、重做。即使前一次输入仍在处理，也可先用 Tab 到相邻格，再用 Shift+Tab 返回继续编辑。两格各自保留草稿，已有的正文选区和磁盘文件保持原样。 [连续输入原生复测](../tests/performance-baselines/macos-markdown-rapid-undo-20261206/)

同一文稿的不同表格也按实际输入顺序更新草稿。点进第二张表继续输入后，第一次撤销恢复第二张表，再撤销恢复第一张表。编辑仍在处理时可继续输入或按撤销，切换或关闭文稿标签后仍可从草稿继续。另一篇文稿的编辑和撤销可同时完成。 [跨表原生复测](../tests/performance-baselines/macos-markdown-cross-table-undo-20261206/)

单元格输入在本次按键结束前写入文档草稿，公式排版继续异步更新。按 Esc 回到正文再键入时，第一次 ⌘Z 撤销正文输入，第二次撤销单元格输入。⇧⌘Z 依次重做单元格和正文。表前和表后的正文均实测保留光标、原始换行和未保存的磁盘文件，输入法在确认组合文字时写入一次。 [正文与表格的原生复测](../tests/performance-baselines/macos-markdown-body-order-20261206/)

末格的 Tab 和首格的 Shift+Tab 都返回表格后的正文。两端在同一份双表文档中连续输入和跨行选格，正向和反向操作均保留输入、另一张表和原文件。 [双端连续 Tab 记录](../tests/performance-baselines/macos-markdown-cell-tab-20261206/)

单元格读态按 Markdown 解析显示转义后的标点，输入时保留作者写入的转义。引用内的分隔线随引用标记显示为行内横线，光标进入本行后同时显示引用和分隔线源码，离开后恢复排版。两端用同一份无 BOM 的 UTF-8 夹具验证进格、Esc、跳到文首、返回末行及文件字节。[实测与夹具](../tests/performance-baselines/macos-markdown-inline-boundaries-20261206/README.md)

右键或按住 Control 点击活动输入框内的文字或空白，打开本格的剪切、复制和粘贴菜单，保留格内光标与选区。右键排版中的单元格，或点活动格外侧留白，打开文稿菜单，焦点回到原文档位置，并保留已输入的草稿。文稿菜单的「全选」选择全文，输入框内 ⌘A 或 Ctrl+A 选择本格。 [表格菜单复测](../tests/TeXeed.Mac.Tests/markdown_table_context_native/run.py)

两端使用同一份带 UTF-8 BOM 和 CRLF 的 `阅读笔记.MARKDOWN`，实测同一行的普通文字、粗体及斜体之间移动，切换源码后返回并撤销，表格内键入后按 Esc 回到下一行，以及保存前后核对原始文件字节。Mac 另以同一份文件验证原生 TeX 和本地图像、表格内的撤销与重做，以及把字面 `|` 转义为 `\|` 后仍显示为原来的文字。Windows 的 `--markdown-document-only` 专项在 Hyper-V 通过。 [Mac 原生复测脚本](../tests/TeXeed.Mac.Tests/markdown_live_native/run.py)

文档正文中的本地图像无法加载时，排版显示「[图片] 替代文字 · 无法读取此图片格式或地址」。远程图像只显示「[图片] 替代文字」。点击占位文字会把光标放在原 Markdown 图片语法的起点，就地打开源码并保留当前草稿。

## 高级打印对照

使用同一份三页彩色 PDF，页尺寸依次为 612 × 792、792 × 612、288 × 432 点，首页另有可打印的方框批注。两端均按 A4、18 点安全边距复测，打印区域取原 PDF 坐标。

| 操作 | Windows 与 Mac 的输出 |
| --- | --- |
| 二合一 | 第一面放第 1、2 页，第二面放第 3 页 |
| 四合一 | 第 1、2、3 页同面 |
| 左装订小册子 | 正面为空白和第 1 页，背面为第 2、3 页 |
| 180% 海报、5 mm 重叠 | 纵向 11 面，横向 12 面 |
| 指定页码、奇偶、逆序 | 输入顺序、去重与筛选结果一致 |

两端用同一份 PDF 的第一页，以 A4 纵向、180% 海报及 5 mm 重叠复测首面的拼接辅助线。在各自的打印区域内，黑白和灰度的纸白采样均保留同位置虚线。Windows 本地 XPS 保留外框、右线和下线，Mac 的 150 dpi 排版 PDF 也保留虚线。Mac 关线后，三种颜色模式的预览及排版 PDF 与构建 49 的对应内容像素一致。七对黑白样本的预览用时中位数为 1.05 → 1.08 ms，导出为 3.96 → 4.07 ms，净存活分配中位数相同。 [Windows 原版实测](../tests/performance-baselines/macos-print-guides-20261206/windows-2235abb.json) · [Mac 样本](../tests/performance-baselines/macos-print-guides-20261206/native.json)

Mac 的「文件 → 打印与预览」支持阅读当前页、视口裁切、多种纸张和物理边距、缩放、拼版、批注分离、灰度和黑白，可直接保存排版 PDF。提交打印使用 macOS 系统队列，纸张和双面能力由设备核定。Windows 的 `--print-only` 专项通过 100 项并生成本地 XPS。Mac 验证输出面、渲染像素和导出 PDF，源文件未改写。两端均未向实体设备提交测试任务。

从文件菜单、⌘P 或 ⇧⌘P 打开打印时，页码范围默认为「全部」，右侧从 PDF 阅读位置对应的输出面开始。「当前页」显示打开打印时的页号，「当前视图区域」使用该页在阅读器中的可见矩形。高级打印只阻止操作发起它的阅读窗口，Esc 或「取消」关闭。返回阅读区调整页码、缩放或滚动位置后，再打开即采集当前 PDF 的页码和区域。打印和大图预览均显示 PDF 文件名。

双击预览中的白纸可打开当前输出面的大图。双击纸张周围的留白后仍可在主预览滚动或使用键盘。缩放和滚动后按屏幕上实际可见的白纸确定点击位置。 [白纸双击复测](../tests/performance-baselines/macos-print-paper-hit-20261206/)

两端用同一三页彩色 PDF 验证了关闭打印后从第 1 页切到第 3 页重新打开，并用各自阅读器的缩放与滚动位置裁切第 3 页。Windows 实测模态期间原阅读器未接收鼠标事件，关闭后立即恢复。Mac 在同页从 210% 放大至 360% 后，重新获取的裁切为 130.14 × 177.22 点，导出的一面 PDF 保留第 3 页绿块。 [Windows 实测](../tests/performance-baselines/macos-print-owner-20261206/windows.json) · [Mac 样本与复测条件](../tests/performance-baselines/macos-print-owner-20261206/native.json)

同夹具的七对 Mac 样本中，切到第 3 页重开并显示首帧的中位数从 188 ms 增至 436 ms，可见控件从 48 个增至 49 个，新增为「取消」。该阶段每对净存活内存增量的中位数为 0.33 MB。打开空白 AppKit 模态窗口本身耗时约 270 ms，改用窗口动画选项或零时长动画上下文后耗时相近。 [耗时和分配样本](../tests/performance-baselines/macos-print-owner-20261206/native.json)

范围、奇偶页及「单页」「每张多页」「小册子」「海报」均可直接点击。输入「指定页」会启用该范围，切换范围及版式后保留所填的页码。 [高级打印原生复测](../tests/TeXeed.Mac.Tests/print_entry_native/run.py)

「单页」以两列显示「适合可打印区域」「实际大小」「仅缩小大页」「自定义倍率」。点击倍率输入框会选中「自定义倍率」，切换缩放方式或版式会保留已输入的百分比。用三页彩色 PDF 原生复测，最小页面在「适合可打印区域」时放大至 186.55%，「仅缩小大页」时保持 100%，自定义 150% 应用于三页。 [原生复测与 Windows 源码对照](../tests/performance-baselines/macos-print-scale-choices-20261206/)

页面设置和高级设置固定在底栏左侧，取消、保存排版 PDF 和打印在右侧。左栏滚动不移动这些按钮。Esc 先取消打开的子面板，留在高级打印；再取消时回到原编辑器和选区。[原生层级与矩形](../tests/performance-baselines/macos-print-fixed-footer-20261206/)

打印窗口、大图预览和保存的排版 PDF 用同一矢量绘制路径。放大时保留可见字形与曲线；导出可选中文本，原稿已有的图片仍是图片。彩色、灰度、黑白和裁切标记均以实际 PDF 核验；灰度／黑白的颜色映射不能从结构通过推断与 Windows 像素一致。高级设置的分辨率由打印队列支持的值决定，不改变 PDF。[矢量复测](../tests/TeXeed.Mac.Tests/print_vector_native/run.py)

页面设置校验纸张尺寸或边距失败时，保留当前输入框的焦点和选区。修正后可直接按 Return 重新确认，按 Esc 放弃尚未应用的设置。 [页面设置焦点复测](../tests/TeXeed.Mac.Tests/print_page_setup_focus_native/run.py)

两端实测输入 24 mm 后提交，错误提示出现时仍选中数字 `4`。直接输入 `5` 并确认，重开设置都保留 25 mm。Windows 本次使用 Microsoft Print to PDF，实际预览纸张为 A4。Mac 在无打印队列条件下，实际预览和本地导出首面均为 25 × 297 mm。 [Windows 原版](../tests/performance-baselines/macos-print-page-setup-focus-20261206/windows-2235abb.json) · [Mac 预览及导出尺寸](../tests/performance-baselines/macos-print-page-setup-focus-20261206/paper-geometry-native.json)

高级打印窗口内，⌘P 和 Control+P 与「打印」按钮走同一提交步骤。光标留在「指定页」输入框时，提交使用正在编辑的页码。无效页码留在窗口中提示。长按快捷键只提交一单。页面设置等浮窗打开时，打印窗口等待浮窗关闭。

两端用同一三页彩色 PDF，在输入 `3,1` 后立即按 Control+P，光标仍在输入框时已提交第 3 页绿色、第 1 页红色的两张纵向 A4。重复按键事件均未追加任务。Windows 原版生成了本地 XPS，Mac 原生探针将实际排版所得 PDF 暂存为本地文件。 [Windows 原版](../tests/performance-baselines/macos-print-submit-shortcut-20261206/windows-2235abb.json) · [Mac 原生快捷键复测](../tests/TeXeed.Mac.Tests/print_submit_shortcut_native/run.py)

「双面方式」提供单面和两种手动翻面，安装的打印队列报告支持某种翻面方式才会出现相应的自动选项。提交正面后，在放回纸张的提示里选择背面逆序和旋转。每次都默认勾选背面逆序，短边翻面另默认勾选旋转 180°。未安装打印队列时，仍可预览和保存排版 PDF。 [放纸提示和排版复测](../tests/performance-baselines/macos-print-refeed-only-20261206/)

手动双面提示出现后，按 Esc 或点击「取消背面」只取消背面的后续提交。已提交的正面仍可在打印队列中查看。 [正反面及取消复测](../tests/performance-baselines/macos-print-manual-duplex-escape-20261206/)

打印时，每个 TeXeed 排版面对应打印驱动的一页。提交使用设备设置副本并关闭驱动的再次拼版，设备原预设保持原值。用原来的三页彩色 PDF 验证，TeXeed 两页合一生成两面，驱动预设四页合一时，系统仍输出两面。 [票据及本地输出复测](../tests/performance-baselines/macos-print-driver-nup-20261206/)

AppKit 实测了从实际预览打开打印、保留阅读第 2 页原始视区、大图切换输出面，以及导出回调生成一面 A4 PDF。三次首次栅格用时 175–263 ms，切换输出面用时 13–16 ms，无实体打印机的候选窗口有 52 个可见控件。旧版在同一文件上的系统面板出现用时 452 ms，界面出现与首次栅格的计时终点不同。导出一面 150 dpi 的裁切页用时 30 ms。[原始样本和测试条件](../tests/performance-baselines/macos-print-20261205/native.json)
