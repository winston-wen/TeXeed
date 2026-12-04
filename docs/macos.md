# TeXeed macOS

macOS 版使用 AppKit、PDFKit 和 WebKit，编译、项目依赖、编码、索引、格式化和 SyncTeX 沿用 `TeXeed.Core`。应用内置 .NET 10 运行时，TeX 引擎由系统提供。构建使用 macOS 命令行开发工具与 .NET 10 SDK。Windows 版可继续使用原有解决方案和发布脚本。

## 构建

```sh
scripts/build-macos.sh
```

脚本在当前处理器架构上构建，并生成 `artifacts/macos/TeXeed.app`。可用 `DOTNET=/绝对路径/dotnet` 指定 SDK。应用内部及外层使用本地临时签名。Apple Silicon 上的构建已验证。

TeX 自动检测覆盖 MacTeX 的 `/Library/TeX/texbin`、常见 TeX Live 目录和 Homebrew。设置中可指定引擎或 SyncTeX 的绝对路径。随包提供 ResearchNote，首次打开时复制到个人应用支持目录。

## 对照验证

Windows 基准为 TeXeed 0.6.20（`2235abb`），在 Hyper-V 中执行，使用 Windows App 观察原版。两端各自复制仓库中的 ResearchNote，原始样例保持干净。Windows 使用 Tectonic 0.17.0。Mac 使用本机 TeX Live 的 latexmk 和 XeLaTeX。PDF 采用同一源文件和验证文字，页数及内容位置可比较，字体栅格和字节大小受引擎与渲染器影响。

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
- PDF 支持裁边、深色配色、独立预览分栏、原始 PDF 打印与导出，以及双向 SyncTeX。鼠标操作使用 ⌘单击。Windows 的自定义打印拼版及全部阅读变换仍待移植。
- Markdown 有源码及实时双栏排版，公式使用随包提供的离线 KaTeX。原位表格编辑、就地编辑段落和公式等 Windows 交互仍待移植。
- AI 支持本机连接列表、Responses API、Magpie、每项目会话、逐会话模型与推理强度、草稿及流式回复。AI 密钥由 macOS 钥匙串保存。当前提供只读对话，Windows 的 OAuth 登录、项目文件工具、附件、批注、追问分支、练习及共同改稿交互仍待移植。传输、取消和会话写入用本机模拟服务验证。
