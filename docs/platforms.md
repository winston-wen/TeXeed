# 两个平台的工程边界

Windows 入口是根目录的 `TeXeed.slnx` 和 `scripts/` 兼容脚本。macOS 入口是 `cd macos` 后运行 `scripts/build-macos.sh`。两个客户端可以独立构建和发布，均需要同一提交的共用源码和提示词。平台测试、构建脚本、依赖锁和性能记录随各自平台保存。根目录的 `prototypes/ai-chat-v02` 对应 Windows，macOS 继续用 `macos/prototypes/ai-chat-v02`，两者的历史交互用例分别保留。

## 共用代码

| 位置 | 作用 |
|---|---|
| `shared/core/` | TeX 工程、编译、诊断、SyncTeX 和标签模型。两个平台都引用 TeXeed.Core。 |
| `shared/ai/` | 轮次及附件模型、请求、改稿、队列、引导、权限和登录。 |
| `shared/chat/`、`shared/math/` | 聊天解析、修订缓冲、公式和断行。 |
| `shared/markdown/` | 表格结构和编辑、容器、字宽及行内语法。 |
| `shared/services/` | 原子文件写入。 |

Core 之外的共用文件在各自工程中编译，保留原命名空间。Mac Bridge 定义 TEXEED_MAC_BRIDGE，Bridge 和 MarkdownEdit 都定义 TEXEED_MAC_MARKDOWN。Windows 单独的 EditorTests 也会编译共用字宽代码。

Windows 使用 SQLite、分离的阅读位置及延迟正文。macOS 使用 JSON、目录身份绑定和 MacNotebookReader。两端分别保留 AiConversation、AiNotebook、存储及中断恢复实现。不要在两个平台间直接替换数据库、会话 JSON 或恢复日志。分别复制旧项目和隔离的会话目录做重开验证，检查目录改名、同目录不同入口、草稿、批注、排队与中断恢复。

两个平台的 MarkdownDocumentLayout 和 DocumentFormulaParsers 各自保留。Windows 有段落增量排版、公式标签索引和列表处理，Mac 有单元格实时排版、图片替代文字和嵌套表格处理。改动公用表格代码时同时复测两边的空表、管道转义、跨行单元格、嵌套引用、源偏移与撤销。

## 内置提示词

编辑 `prompts/common/`、`prompts/tasks/` 或 `prompts/platform/` 的 UTF-8 Markdown。文件名须为唯一的 PascalCase 标识符。Prompts.targets 在编译时统一到 LF、去掉一个末尾换行，生成 obj 下的 C# 常量，发布后无需携带提示词源文件。工具定义、数据和动态诊断由调用方组装。

Windows 在 AiAgentPrompt 中拼接五段项目指令，依次是工作任务、项目探索、命令与决策、精确编辑和验证。Mac 的 Program.AiAttachments 按本次工具能力选择四段或只读说明，单独加入 Shell、询问、附件与排版说明。检查改稿、关联复核、等待作答和公式修正时同时检查工具列表和权限。

核对编译后常量的命令从仓库根目录运行。

```sh
dotnet run --project prompts/tests -- windows windows/src/TeXeed.App/bin/Release/net10.0-windows/win-x64/TeXeed.dll
dotnet run --project prompts/tests -- macos macos/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge.dll
```

指纹使用 UTF-8 文本的 SHA-256。修改文案时先审核差异，再更新 `prompts/tests/*.sha256` 中受影响的值。Windows 的 Reading 测试包含真实请求组装的本地拦截验证。Mac 在 macos 目录运行 `python3 tests/TeXeed.Mac.Tests/ai_prompt_bridge.py "$bridge"`，bridge 指向包内 Runtime 目录下的 TeXeed.Mac.Bridge 可执行文件。
