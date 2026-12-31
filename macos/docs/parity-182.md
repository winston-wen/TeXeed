# macOS 0.7.182（443）追平清单

比较范围为上次合入的 068cfc9f 至 ff1d600c。bf83eb10 改动 Mac CI；之后五个 Windows PR 分别对应下表。共用提示词、Core、Markdown、聊天解析和公式库无改动。两端分别使用 [平台工程](../../docs/platforms.md)中的存储实现。验收基于隔离项目，原始截图和日志放在 artifacts/p182。

| Windows 基准及行为 | Mac 0.7.177 实现与缺口 | 实现与验证 |
| --- | --- | --- |
| f01e1a3d 公式直接输入，离开恢复，中文粘贴原样 | 仅转换上屏标点，未闭合数字按货币处理，源码跨行不足 | 正文与源码的合成按键、跨行、切换、失焦、中文粘贴通过。表格公式、中文粘贴、离开后的 marked text 通过。实体键盘和第三方输入法未实测 |
| 9c6df28c 普通编辑框使用系统光标 | CurrencyTextView 绘制独立粗光标，整理区另有实现 | 已删除普通光标覆盖层。窗口焦点、撤销、组合输入及上屏通过 |
| 9c6df28c 标签独立呼吸灯 | 有轮内灯，需核对后台处理和等待的存活期 | 后台生成与等待确认并存，结束等待、中止、恢复排队和完成后的原生灯状态通过。原型续答、重开及中止通过 |
| cceef056 动图按延时、次数及局部画布播放 | 需核对静态图片缓存及放大路径 | ImageIO 合成。双主题编辑说明、缩放、局部恢复、有限循环、隐藏和卸载通过 |
| f2632cc2 列表退出后不影响下方公式 | Mac 解析器仍计入已关闭列表，另有容器剥离逻辑 | 两处只处理仍打开的列表项。Bridge 四种容器、AppKit 首帧和连续采样通过 |
| 5ace084e 玄凤图标 | 旧绿芽图标与独立打包脚本 | 已同步透明玄凤 PNG 和 ICO，待验安装及程序坞 |
| 5ace084e TeX 源码右键预览 | 已有标签预览及多入口定位 | 原生右键分别显示和重开 TeX 预览，Markdown 不显示入口，草稿和磁盘原文保留 |
| 5ace084e 行内代码各行字形中线和背景 | AppKit 排版独立 | 修复 TextKit 合并多行背景导致的缺行，双主题短行、折行、缩窄、选区、撤销通过 |
| 5ace084e 顶栏书签 | 有单独浮球及键盘遍历 | 双主题实测工具栏、⌘G、搜索、键盘遍历、跳转、删除、关闭和重开通过。保留旧坐标及草稿 |
| 5ace084e 项目目录身份 | 已有按目录恢复，需查写前校验 | 跨语言设备号、inode、出生时间一致。改名跟随，原路径替换后七类旧请求被拒绝 |
| 5ace084e 多窗口保存 | Mac 使用 JSON 会话和独立布局 | 进程竞争、草稿副本、批注及附件版本、布局冲突重开通过，双原生窗口关闭冲突和新进程重开通过 |
| 5ace084e AI 连接及恢复 | Bridge 和连接界面各自处理异常 | 本地回环重试、分类提示、ACP、OAuth、宿主异常退出、历史及重试后草稿通过，未使用私人账号或外部计费模型 |
| 5ace084e 共用历史观察过滤失败记录 | Bridge 编译同一源码，需核实请求调用链 | 实测普通请求与 27 段摘要均不含失败详情，正常观察及本地审计记录保留 |
| 5ace084e PDF 批注与改稿 | 已有分项探针，缺少完整链路实证 | 实际中文 PDF 截图发至模拟端点，改稿、编译、撤销重做、重启通过。另测多入口及 SyncTeX |
| 既有差异复查 | 上次首条排队耗时和分配波动，其他旧行为按本次实测补充 | 首条排队五对中位 441.91 ms。修复实际窗口下 Markdown 状态文字提前截断，新增宽度检查 |

## 复测入口

从 macos 目录运行 bash scripts/ci-macos.sh 和 bash scripts/package-macos.sh。参照[上次记录](parity-177.md)、[阅读与编辑](../../docs/ui-layout-and-performance.md)、[会话](../../docs/ai-workspace.md)与[双端发布](../../docs/ci.md)。安装前检查主线及 PR 状态。

## Markdown 原生回归

参照 Windows 的 MarkdownFormulaTests、MarkdownInlineMathWordTests、InlineCodeInkTests 和 GifPreviewTests。Mac 在输入事件到达时检查当前第一响应者和单光标，已开始组词、粘贴及快捷键继续由 AppKit 处理。没有更改用户的输入源。编排完成前及源码模式可从 NativeAOT 读取代码与跨行公式范围。保留原公式定界符、正文和源码偏移。普通编辑框沿用系统插入点及节奏，行号焦点背景及回答整理光标各自保留。

同机样本使用 Apple M6、Swift 6.4.4、.NET 10.0.404、独立目录、离屏 AppKit 窗口。旧版取自 ff1d600c 的原构建，双方用相同探针和编译选项，交替顺序，第一对预热。时间包含布局和延迟更新。内存为 malloc_zone_statistics 净存活差，缓存释放会使其为负，不能作为累计分配量。两套新场景此前没有同口径历史成绩。

- [列表及代码](../tests/performance-baselines/macos-parity-182/markdown.json)五对。每次插入后查首帧及随后 20 次约 15 ms 间隔的排版。深、浅主题下旧版首个空格后均有中位 9 帧失去原公式，后两次各 20 帧。本版全部 0 帧，下文 y 始终 174.60 点。深色首帧中位耗时依次从 9.51、2.58、4.87 到 10.41、4.89、4.28 ms，浅色从 4.45、2.16、4.80 到 4.44、3.99、3.84 ms。第二次上屏旧版已退回源码，现版有公式排版。两边均有一个可见编辑控件，20 次测量完成的中位时间在 352 至 363 ms。深色三次净存活字节中位数从 149712、206352、24288 到 122912、173088、28496。截图检查 650 和 470 点宽度的长代码，第二行及后续行背景逐行绘制。
- [GIF](../tests/performance-baselines/macos-parity-182/gif.json)三对。256 × 128 三色图挂载至首帧截图，深色中位 255.66 → 253.27 ms，净存活 9750864 → 9873808 字节，增量约为一个 RGBA 画布。浅色 262.90 → 259.00 ms，772528 → −94560 字节，受缓存释放影响。可见编辑控件均为 1。旧版说明编辑期间只有首帧，新版按顺序循环。两像素局部帧设为重复一次，验证像素状态 0、1、2、0、1、2 后停止。
- 预览在 Markdown 中用 ⌘+单击，Ctrl+单击保留系统右键菜单。普通图片与动图复用缩放窗口。ImageIO 的循环计数含首轮。正文只在画面绘制时登记下一帧更新区域，缩放窗口复用画布及计时，解码完成后在普通和模态运行循环提交。

下列命令中的旧版路径指向隔离保留的同基准构建。去掉 --previous 及其参数可只做功能检查。

~~~sh
t=tests/TeXeed.Mac.Tests
bridge="$PWD/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
previous="$PWD/artifacts/p182/base.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
export TEXEED_CI_SWIFT_BATCH=1
python3 "$t/parity_182_native/run.py" "$bridge" --previous "$previous" --rounds 5 --output artifacts/p182
python3 "$t/parity_182_native/run.py" "$bridge" --previous "$previous" --probe GIF --rounds 3 --output artifacts/p182
python3 "$t/markdown_project_workspace_native/run.py" --bridge "$bridge" --directory
~~~

## 目录、保存与恢复

运行 tests/TeXeed.Mac.Tests/workspace_safety_bridge.py，参数为 Bridge 路径。它与 directory_workspace_bridge.py 均在独立目录操作。两份同源保存并行，首次成功后下一份收到原文已变化提示。移动目录并在原处复制相同内容与索引，旧打开、保存、编译、创建、改名、设置标题和草稿请求均失败，新目录内容没有变化。写入锁只协调 TeXeed 进程。外部程序在最后一次核对和实际写入之间移动目录仍有时间窗口。

布局以目录身份命名，保存在应用数据目录 reading-history 下，旧偏好设置可继续读取。布局代次不同时保留先写入的记录，该窗口之后的布局写到 conflicts 下独立 plist。隔离测试验证连续两次冲突写入、原布局重开和改名重定位。聊天沿用 Mac 的笔记本锁，草稿以该编辑器最后一次确认的文字作比较。关闭冲突草稿时保留独立只读会话和未选中的普通待发材料。引用、附件内容或受保护来源不匹配时保留窗口，避免静默合并。测试覆盖重复回执、修改同一批注和上传材料。

原生队列测试首次暴露普通发送完成后旧文字基准残留。现在发送回执与排队保存均推进编辑器自己的比较基准，未替换编辑框的历史刷新不修改该基准。完整本机 ci-macos.sh 复测通过。

## 会话、连接与运行验证

标签灯与轮内灯使用相同的 Core Animation 实现和主题色。标签直径 10 点，轮内沿用 13 点。活动状态随所属控制器变化，仅为活动标签创建灯，标签重建时读取当前状态。原生队列夹具点击发送后切换到等待确认的另一个会话，分别检查后台标签和等待标签，结束等待、中止、恢复排队及回答完成后复核。书签位于「会话关系」右侧。按钮与导航控件共用 25.29 点高的行框。列表在其下展开，保持滚动、草稿、手动书签、排序及旧位置记录。原型沿用自己的持久存储，保留既有快捷键及键盘焦点规则。

模型目录遇到超时、网络错误、408、500、502、503、504 时等待 800 毫秒后再尝试一次，途中检查原连接。401、403、404、429 各给本地建议。登录测试使用隔离 OAuth 服务，ACP 使用本地代理夹具。聊天请求继续使用共用退避重试。Mac 的流式 Bridge 监测启动它的进程，原进程消失时取消请求，保留程序中止记录和重试入口。已在模拟服务挂起期间让临时宿主退出，核对 Bridge 自行退出、重开会话及草稿。不使用私人凭据、真实付费接口或真实工作文稿。

AiFailureNotice.cs 从 Windows 工程原样移入 shared/ai，两端工程都已包含该目录，Windows 普通发送和原轮续答的调用保持原样。Mac 普通请求与练习续答在 ReceiveFormResponseAsync 中记录本地失败原因和建议。共用 HistoricalObservations 过滤 failure 及带前缀的 -failure，Mac 的旧版未完成正文拼接也排除失败段。ai_context_memory_bridge.py 在早期和最近轮次同时放入两种失败标记与正常操作记录，核对压缩、历史复用与实际请求内容。ai_connection_bridge.py 核对服务原文没有出现在本地 JSON 与后续请求中。

ai_project_native/run.py --pdf 使用独立的 ctexart 文稿。XeLaTeX 编译后，由 PDFKit 选择文字对应区域，生产截图代码生成带版本的 PNG，使用原生 ⌘Enter 提交，模拟服务检查图片和批注，实际工具修改源码并保存。检查 BOM、CRLF、新文件、保存范围、PDFKit 读回、撤销不改磁盘、重做、再次编译和另一进程重开。重开后用两个 AppDelegate 窗口编辑同一会话，第二个窗口在延迟保存前关闭项目，核对原会话、批注和两份草稿。migration.py 另以 0.7.177 生成数据，目录改名后从 Markdown 和两个 TeX 主文件重开，核对中文三页 PDF 和第 3、5、7 行双向 SyncTeX、分章和故意编译错误后的旧预览。

## 同机复测

- [首条排队](../tests/performance-baselines/macos-parity-182/queue.json)使用上次的 0e35b6f7、同一个 Bridge、两对预热和五对交替样本。排队中位 451.40 → 441.91 ms，净存活 264016 → 264416 字节，自动交接 643.25 → 639.77 ms，恢复交接 534.93 → 533.68 ms。空闲、发送、两条队列的可见控件均保持 22、21、35。上次 481.75 ms 的慢值本次未复现，不能据此确定旧波动的原因。
- [书签](../tests/performance-baselines/macos-parity-182/bookmarks.json)取 ff1d600c 与本版五对。打开搜索 21.58 → 21.01 ms，等待布局稳定 84.26 → 85.29 ms，过滤稳定 74.51 → 73.40 ms，翻页稳定 64.61 → 63.26 ms，阅读偏移保持 1586。空闲及面板控件分别保持 20 和 31 个。首次打开稳定后净存活中位 1486400 → 1990976 字节，后续再次展开 278176 → 295088 字节。

书签分配使用 malloc_zone_statistics 的 size_in_use 差值，表示该时刻仍存活的堆内存，不能据此推算累计分配。首次打开面板的同步阶段已出现约 0.51 MB 增量。单独让浮层提前使用图层后，三对样本稳定时中位数从 1983856 变为 1965424 字节，未消除差额，未采用该改动。搜索与翻页控件按需初始化，复开无需重建整个面板。首次打开的内存增量原因仍待定位。

## 扩展回归

原生 project_window_frame_native 检查项目切换、失效状态、全屏和冷启动。preview_command_target_native 检查预览命令、编译输出和重新启用自动编译。pdf_annotation_pins_native --target 检查重开和两份草稿。pdf_context_follow_native --bidirectional 两对检查双向定位。ai_project_compile_native --research-note 另用真实笔记验证两个独立输出、故意报错、原有 PDF 保留和定位。检查实际显示的「正在排版，仍可继续编辑…」及「编译未完成 · 已保留上次预览，请查看编译输出」。

双主题分别启动已打包应用，检查文档大纲、标题、列表、数学、表格、两行代码背景和状态栏，再通过系统菜单新建 AI 对话，检查工具栏图标、编辑光标和三行行号。原型运行 bookmarks、turn-revision-browser、reading-live-status-browser、waiting-action-browser、compression-progress-browser 和 continuation-compression-browser 六个 .test.cjs 脚本。系统菜单栏、按屏幕尺寸选择新标签位置、双指横滑保留原策略。实体触控板、打印机未复测。

ai_branch_navigation_native 检查 200 至 860 点宽的分栏、正文和引用栏高度、键盘顺序与菜单文字。ai_relations_native 将旧版项目根目录和主文件列表写入隔离偏好设置，跨进程重开后用「AI → 管理 AI 会话历史」改名，核对关系图重新激活、PDF 状态栏、上下游跳转及子会话草稿。
