# 开发指南

TeXeed 的 Windows 客户端使用 C#、.NET 10 和 WPF，编辑器基于 AvalonEdit，PDF 渲染使用 PDFium。开发需要 Windows x64 与 .NET 10 SDK。以下命令在仓库根目录执行。根目录的 `scripts/` 将原有命令转发到 `windows/scripts/`。macOS 的构建入口见 [macOS 开发指南](../macos/docs/macos.md)。

## 文档

- [两端工程、存储与提示词](platforms.md)

- [编辑器与工作区](ui-chrome.md)：导航、标签、侧栏、快捷键和主题。
- [AI 工作区](ai-workspace.md)：会话、连接、工具、权限和存储。
- [AI 批注与排版](ai-annotations.md)：圈点、发送、公式和复制。
- [PDF 裁边](pdf-cropping.md)、[打印](pdf-printing.md)。
- [排版与 UI 性能](ui-layout-and-performance.md)：布局原则和性能复测。
- [性能历史基准](performance-baselines.md)：历史最佳比较、样本保存及复测方法。

## 构建与运行

```powershell
dotnet restore TeXeed.slnx -r win-x64 --locked-mode
dotnet build TeXeed.slnx -c Release --no-restore
dotnet run --project windows/src/TeXeed.App -c Release --no-build
```

排版项目需要 TeX Live、MiKTeX 或 Tectonic。在应用的“排版 → 设置”中检测引擎，也可填写引擎和 SyncTeX 的绝对路径。AI 数学排版需要 `latex`、`xelatex`、`dvisvgm`、AMS 宏包；含中文的公式使用 xeCJK。

## 验证

### Windows build

在可交互的 Windows 桌面使用 PowerShell 7.2 或更高版本。完整运行需要 .NET 10 SDK、Node.js 24、npm、7-Zip 和 Windows 自带的 curl、tar。首次运行要联网。WPF 测试会移动鼠标、使用剪贴板和切换窗口。

```powershell
pwsh -NoProfile -File ./scripts/test-windows.ps1
pwsh -NoProfile -File ./scripts/test-windows.ps1 -Suite Formula
```

第一条命令依次运行全部分组，第二条只复测公式组。GitHub Actions 在独立的 Windows 环境并行调用同一入口。[双端 CI](ci.md) 按 PR 文件差异选择平台。

CI 在 Core 通过后还会检查 Windows 程序内编译的提示词。可在仓库根目录复测。

```powershell
dotnet run --project prompts/tests -- windows windows/src/TeXeed.App/bin/Release/net10.0-windows/win-x64/TeXeed.dll
```

| 分组 | 覆盖范围 |
| --- | --- |
| Core | 锁定依赖还原、解决方案构建、核心、编辑器、PDF 和发布脚本 |
| Reading | 设置、上下文压缩、编译、滚动、公式布局、焦点及重试 |
| Workspace | 标签、分栏、PDF 临时配色、追问、改稿、表格、表单、附件、拖动排序与会话重开 |
| Formula | 实际生成公式矢量图，验证编辑区布局、批注生命周期与异步排版 |
| Browser | 原型启动、编辑、折叠、批注、附件、排队、压缩进度及长会话加载 |
| Full | 完整 WPF 集成回归 |

`scripts/setup-test-tex.ps1` 为文档编译准备 Tectonic。公式组使用独立的 TinyTeX、AMS 和 dvisvgm，把 LaTeX 生成的 DVI 转成 SVG。工具放在 `.tools/`，按固定 SHA-256 校验，仅在测试进程内调整搜索路径。公式组在 Actions 缓存下载包，逐次校验再解压。浏览器组在本地目录安装固定版本的 Playwright，优先使用 Chrome，没有时安装 Chromium。

单项失败会保留退出状态并继续同组其余测试。还原、构建或依赖安装失败会停止所依赖的分组。每次使用新的 `artifacts/windows-tests/<组名>-<随机标识>/<测试名>/`，其中 `test.log` 记录进程输出。Actions 失败时上传该组日志和截图。按失败清单复测，不能复用此前已生成的公式或会话状态替代冷启动。

### 单独运行测试项目

```powershell
dotnet run --project windows/tests/TeXeed.Tests -c Release --no-build
dotnet run --project windows/tests/TeXeed.EditorTests -c Release --no-build
dotnet run --project windows/tests/TeXeed.PdfTests -c Release --no-build
dotnet run --project windows/tests/TeXeed.AppTests -c Release --no-build
```

测试以非零退出码报告失败。核心测试使用子进程模拟编译器；编辑器、PDF 和应用测试需要可访问鼠标与剪贴板的 Windows 桌面会话。应用测试使用独立的 `TEXEED_HOME`，截图和测试数据默认写入 `artifacts/ui-check`。用 `--output` 指定独立目录。

应用专项测试在命令末尾追加 `-- 参数`：

| 参数 | 验证范围 |
| --- | --- |
| `--welcome-only` | 最近项目、教程、窗口尺寸和主题 |
| `--file-explorer-only`、`--file-priority-only` | 文件目录、按需展开、重命名和优先显示 |
| `--outline-only`、`--outline-preview-only` | 大纲导航、折叠和预览定位 |
| `--titlebar-only`、`--workspace-only`、`--themes-only` | 窗口、菜单、布局和主题 |
| `--viewport-only`、`--bidirectional-follow-only`、`--build-scheduling-only` | 预览跟随、编译调度和取消 |
| `--workspace-restore-only`、`--external-graphic-ui-only` | 浏览位置恢复、外部图形双向定位 |
| `--workspace-perf-only`、`--external-graphic-perf-only`、`--editor-scroll-perf-only`、`--auto-scroll-perf-only` | 浏览位置、外部图形跟随、滚轮及中键自动滚动的性能复测 |
| `--completion-only`、`--code-style-only` | 补全和 Markdown 代码样式 |
| `--ai-only`、`--ai-permissions-only` | 模拟 AI 服务、工具和权限 |
| `--ai-settings-login-only`、`--ai-magpie-agent-only` | 连接列表、向导、迁移、目录与请求身份；通过模拟 Magpie 接口修复并实际编译 TeX 项目 |
| `--ai-history-only`、`--ai-reliability-only` | 会话保存、恢复和长对话 |
| `--ai-reliability-data-only` | 长对话和恢复检查，单独跳过真实系统指针压力项；不能替代完整可靠性测试 |
| `--ai-follow-up-queue-only`、`--ai-follow-up-panel-only`、`--ai-steering-only` | 排队持久化、面板模拟及引导请求交接 |
| `--editor-font-only` | 两套主题的编辑字体及回退 |
| `--ai-pins-only`、`--ai-reading-only`、`--ai-annotations-only` | 批注编辑、确认和主编辑框发送 |
| `--ai-upstream-only`、`--ai-reference-navigation-only`、`--ai-inline-branch-only` | 上游回源、真实工作区导航与行内追问链接 |
| `--ai-prototype-only` | 原生 AI 界面与原型约定 |
| `--ai-math-scroll-only`、`--ai-math-copy-only`、`--ai-math-proofread-only` | 公式渲染、复制和校对 |
| `--ai-eqref-only` | 单行与双行公式引用的单击预览、双击定位和键盘操作。加 `--window-mouse --real-tex` 可用窗口鼠标消息和本机 TeX 验证 |
| `--crop-only`、`--layout-only`、`--print-only` | 裁边、版心和打印输出 |
| `--ai-ui-perf-only` | 固定合成资料的 UI 性能简评 |

真实排版专项需要相应 TeX 引擎和宏包。Tectonic 测试使用 `.tools/tectonic/tectonic.exe`；`--outline-preview-only` 使用本机 XeLaTeX。`--print-only` 输出测试文件，`--print-review` 打开人工预览窗口。

编译调度回归分别检查排队期限和最终 PDF。旧编译结束时，已到期的编辑应立即续排，未到期的编辑应保留最初的截止时间。随后等待最新修订的 PDF 实际出现在预览里。保存文件、启动编译器以及测试线程获调度的耗时均独立于防抖期限。

当前 AI 原型与脚本测试位于 [prototypes/ai-chat-v02](../prototypes/ai-chat-v02/README.md)。完整测试参数以 `windows/tests/TeXeed.AppTests/Program.cs` 为准。

### Windows 真实模型专项

从仓库根目录用 PowerShell 7.2 或更高版本运行 windows/scripts/test-luna-daily.ps1。依赖本机 TeXeed 已授权的 ChatGPT 连接、GPT-6 Luna、.NET SDK、XeLaTeX、latexmk 和 pdftotext。专项使用隔离桌面和临时项目，消耗模型额度。个人连接不进入 CI。

- 默认验证选取 PDF、随批注发出图片、读取和修改源码、编译、撤销、重做、分别从 Markdown 和 TeX 重开。每次编译后核对 PDF 中的结果。
- -ExternalEdit 在模型改稿后模拟外部写入，检查编译拦截和恢复。
- -Recovery 在本地令第一次模型列表查询返回 503、第一次提交返回 401。重开后点击重试并排队另一条消息，使用实际回答核对队列、草稿和持久化结果。
- -Light 切换浅色，-NoBuild 复用已构建的测试程序。各次运行的截图和隔离数据位于 artifacts/luna-*。

## 发布

```powershell
.\scripts\publish.ps1 -Output artifacts/TeXeed-check -SkipShortcuts
.\scripts\publish.ps1 -Output artifacts/TeXeed-<版本>
```

默认发布 Windows x64 的共享运行时版本。需要捆绑运行时可加 `-SelfContained`，使用新的输出目录。正式发布更新当前用户桌面、开始菜单及既有 TeXeed 任务栏快捷方式，应用身份统一为 `TeXeed.Desktop`。首次固定到任务栏通过 Windows 界面完成。

发布前核对版本号、构建、测试和产物，提交源码快照。源码包含主题、锁文件和许可证；发布二进制、个人配置与测试输出放在忽略目录中。组件许可证见 [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md)。

推送与主线提交版本匹配的 `windows-v<版本>` 标签后，GitHub Actions 由 `build` 生成对应提交的共享运行时 ZIP 和 SHA-256 文件。`build`、`checks` 的全部四组及 `full-ui-regression` 均通过后才能创建同名的 GitHub Release。完整回归失败时，可在该次 Actions 运行的 `TeXeed-full-ui-diagnostics` 制品查看日志和截图。验证 PDF 跟随时对照实际 SyncTeX 目标和渲染可见页，窗口高度和缩放只用于计算目标位置。

日常合并不发布。预发布版本标记为 prerelease。同名标签必须指向同一提交。PR 和手动运行只构建、执行测试和上传 Actions 制品。

## 代码与数据

| 目录 | 职责 |
| --- | --- |
| `shared/core` | 项目发现、保存、索引、格式化、编译和 SyncTeX |
| `windows/src/TeXeed.App` | WPF 工作区、编辑器、PDF、AI 和设置 |
| `windows/tests` | Windows 核心、控件和应用回归 |
| `examples` | 示例工程 |
| `prototypes/ai-chat-v02` | AI 交互原型 |
| `macos` | Swift 客户端、Bridge、MarkdownEdit 及 macOS 回归 |
| `shared` | 两端使用的 C# 源码和项目 |
| `prompts` | 内置提示词与构建规则 |
| `windows/scripts` | Windows 发布、回归和资源生成 |

项目中间文件位于 `.texeed/build`，最近成功的 PDF 与 SyncTeX 位于 `.texeed/preview`。缓存通过源码、资源、依赖和引擎信息验证；过期时显示已有预览并安排更新。手动编译可刷新结果。

应用配置位于 `%LOCALAPPDATA%\TeXeed`，可用 `TEXEED_HOME` 指定独立目录。源码工具保留编码，保存时检测磁盘冲突；编译以当前入口所在目录为工作目录，使用相对路径。项目依赖采用静态解析，动态宏生成的路径需要明确指定；依赖限制在项目根目录内，越界路径和符号链接会提示错误。

教程公式用 `scripts/build-tutorial-math.py` 生成，运行需要 Python、LaTeX 和 dvisvgm。文件图标用 `scripts/build-explorer-icons.py` 生成；应用图标用 `scripts/build-icon.ps1` 生成。
