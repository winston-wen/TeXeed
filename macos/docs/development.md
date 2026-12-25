# macOS 开发指南

在仓库根目录运行 `cd macos`。所需环境、签名与正式安装见[构建与发布](macos.md#构建)。Windows 构建入口见[仓库开发指南](../../docs/development.md)。

## 工程与依赖

| 路径 | 用途 |
| --- | --- |
| `src/TeXeed.Mac` | Swift 与 AppKit 原生应用 |
| `src/TeXeed.Mac.Bridge` | .NET 项目服务、AI 接入及 Mac 宿主适配 |
| `src/TeXeed.Mac.MarkdownEdit` | Markdown 原生编辑库 |
| `src/TeXeed.App` | Mac 专用会话存储、布局和随包资源 |
| `../shared/` | 两端共用的工程核心、AI、公式、Markdown 和服务代码 |
| `../prompts/` | 构建时嵌入的提示词正文 |
| `../examples/ResearchNote`、`../licenses/` | 示例项目和随包许可 |
| `prototypes/ai-chat-v02` | Mac 对照原型、字体、光标和 KaTeX |
| `tests/TeXeed.Mac.Tests` | Bridge 及原生专项回归 |

## 构建与回归

以下命令构建本机架构的应用，使用构建包内的 Bridge 检查目录身份、提示词、排队与表格。测试使用临时目录和模拟服务。无需安装到用户应用目录或更新程序坞。

```sh
scripts/build-macos.sh
bridge="$PWD/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
tests=tests/TeXeed.Mac.Tests
python3 "$tests/directory_workspace_bridge.py" "$bridge"
python3 "$tests/ai_prompt_bridge.py" "$bridge"
python3 "$tests/ai_follow_up_queue_bridge.py" "$bridge"
python3 "$tests/ai_queue_native/run.py" "$bridge"
python3 "$tests/markdown_table_context_native/run.py" --bridge "$bridge"
dotnet run --project "$tests/chatgpt_oauth_probe" -c Release
```

[历史版本读取](../tests/TeXeed.Mac.Tests/mac_history.py) 按提交选择源码位置。旧版从仓库根目录取 `src/`，统一后从 `macos/src/` 取原生工程。复建历史 Bridge 时同时提取该提交的 `Directory.Build.props`、`shared/` 和 `prompts/`。运行配对测试前需确保本地 Git 仓库已包含指定版本。

## 相关文档

- [Mac 原生交互与实测](macos.md)
- [工作区和编辑器](ui-chrome.md)
- [AI 工作区](ai-workspace.md)与[批注和排版](ai-annotations.md)
- [PDF 裁边](pdf-cropping.md)与[打印](pdf-printing.md)
- [排版与 UI 性能](ui-layout-and-performance.md)及[性能基准](performance-baselines.md)
- [第三方组件与许可](../THIRD-PARTY-NOTICES.md)
