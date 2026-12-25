# AI 编辑框中的附件拖放

项目 `parts/notes.txt` 与项目外 `outside/notes.txt` 同名，内容分别为 `DROP-PROJECT-A1` 和 `DROP-OUTSIDE-B1`。普通拖动项目侧栏文件保存快照，按 Shift 拖动保存文件路径。按 Shift 拖入包含项目文件、项目内空目录和项目外同名文件的 Finder 文件清单时，三项按原顺序成为文件引用、目录引用和快照。随后改写两份源文件并发送，回环服务收到 A1、B1 与 A2。 [双端夹具](../../performance-fixtures/ai-attachment-drop/paths.json)

Mac 隐藏探针从实际项目侧栏读取原生拖放项目，验证接收端接受侧栏的 Link 和文件清单的 Copy。Finder 用进程内 URL 文件清单，Shift 由测试显式传给正式编辑框的附件落点。探针另在唯一命名的粘贴板上核对同名快照的身份、逐项删除和独立勾选。主草稿和 TextKit 选区保持原样。指向项目外的符号链接没有变成实时引用，生产桥报原有路径校验错误。 [原生复测](../../TeXeed.Mac.Tests/ai_attachment_drop_native/run.py) [实际原型指针拖放回归](../../../prototypes/ai-chat-v02/branching-references-browser.test.cjs)

Windows 原版 `2235abb` 使用私有桌面的原生侧栏起点和 WPF 拖放接收流程。Mac 构建 61 与 Windows 都实测项目内普通拖、Shift 拖、混合清单和单独 Shift 拖项目外同名文件。修改两份源文件后，模型仍收到快照 A1、B1 和路径引用 A2。同名附件句柄各自独立，两端草稿和 UTF-16 位置 2、长度 4 的选区均保留。Windows 另实测项目外空目录，列表完整且返回零项。测试覆盖原生拖放接收端，完整的跨应用拖动仍待实测。 [Windows 交互记录](windows-2235abb.json) · [Mac 构建 61](build61-functional.json)

Apple M6、macOS 27.2.1，构建 58 `e6baada` 与候选使用相同的生产桥、优化 AppKit 程序和 Finder 文件清单，先预热一对，再交错采七对独立进程。基线把项目文件保存为快照，候选按 Shift 进入路径校验并保存引用。同步配对中位差 +0.045 ms。附件列表更新并等待 50 ms 后，配对中位差 −4.68 ms，范围 −24.75 至 +8.23 ms。净在用堆中位差 −5,616 B，两版均为 29 个可见控件。 [原生逐对样本](native.json) [功能及回环验证](functional.json)

Chromium 159.0.8154.6、1000 × 800 像素视口使用同一项目外文件的 Shift 拖放，预热一对后交错测七对。基线只保存文件名，候选使用 FileReader 读取快照。首次更新的配对中位差 +0.20 ms，等两帧与 60 ms 后为 −0.80 ms。净 JS 堆中位差 +11,400 B，每对增加 11,372–11,476 B，包含 FileReader、Data URL 和后续保存的快照。两版均为 19 个控件。 [浏览器逐对样本](browser.json) [浏览器测量脚本](../../TeXeed.Mac.Tests/ai_attachment_drop_native/browser.cjs)
