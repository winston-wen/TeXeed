# AI 保存与 Markdown 原位单元格

同一 115 字节的 UTF-8 BOM／CRLF `notes.md` 由复测脚本生成。AppKit 探针构造不显示的 TeXeed 窗口，从实际原位单元格进入文本编辑，使该格的 `markdownTableCell` 桥接请求等待。通过 AppDelegate 所连接的 AI 项目工具回调发起保存。探针分别检查等待期间的回执和文件状态、单元格更新后的草稿、保存后的字节及 Cmd+Z 撤销。

Win11HyperV 原版 `2235abb` 先挂起正常 Responses 回环回复，再左击原位单元格 A11，在同格末行按 End，向单元格送入一次 WPF 文本输入 `-保存`。释放回复后，原版执行 `save_project`。服务收到「已保存项目修改。」时，磁盘内容与 Mac 样本的 122 字节 SHA-256 一致。Windows 在保存时保留原格焦点及 UTF-16 光标偏移 6，一次 Ctrl+Z 恢复草稿 A11 和偏移 3，磁盘保留新稿。 [Windows 运行记录](windows-2235abb.json) · [Mac 运行记录](native-functional.json)

早期 Windows 探针的首次左击停在偏移 1，随后选择末行并用 End 核对偏移。另一次探针已收到正确回执，写证据时遇到字段重名。上述完整复测保留了早期日志，最终同时通过保存和撤销。

在相同 Apple M6、macOS 27.2.1 上，用 Swift 优化构建测试。两版共用构建 52 Bridge.dll，SHA-256 为 `5967a53bf1a43c0875cff4dc4f361412d3b64baa92919a749b39e58e55cb6a58`。计时用已完成单元格处理的正常保存路径，预热一对后交错取七对。延迟读数扣除固定 65 ms 的等待。堆量取 AppKit 进程的原生在用堆差。

```sh
python3 tests/TeXeed.Mac.Tests/ai_project_save_markdown_native/run.py \
  --bridge /绝对路径/TeXeed.Mac.Bridge --output artifacts/ai-project-save-live-cell --pairs 7
```
