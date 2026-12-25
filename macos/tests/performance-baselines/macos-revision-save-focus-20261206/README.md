# 整理草稿与文档的保存焦点

用 1500×1050 点的离屏 AppKit 文档窗口打开一个 TeX 项目。源码已有未保存文字，AI 会话保留主输入框草稿、两轮答复及第一轮尚未完成的整理稿。选「整理这一段」进入原段，通过真实文件菜单快捷键 ⌘S 检查菜单标题、编译完成、源码字节、会话历史和草稿。另核对切回原段后可以再次编辑并显式保存，原有主输入框草稿始终保留。

构建 95 的独立 PDF 正文已实际取得键盘焦点，页数文字和当前预览标签仍把焦点留给了整理输入；三个入口都把草稿提交到整理历史，源码没有写盘。通过 AppKit 将键盘焦点移到普通答复或主输入框也会得到同样结果。候选将 PDF 的显式鼠标操作和标签激活交给预览阅读焦点。在 PDF、其他轮次、主输入框和源码上按 ⌘S 实际保存源码并编译，整理历史和草稿只在回到该整理段后改变。按 Esc 回到同一行已排版的草稿时，文件菜单仍可完成本轮整理。回到原段再保存的用例还核对了源码字节和主输入框草稿。 在构建 96 源码上套用补丁后重跑十项功能用例。Ctrl+S 另从有焦点的整理输入和 Esc 后的整理阅读行调用原生按键处理，两条路径均写入历史。

Windows 源码在窗口 Ctrl+S 路径检查 `AiPanel.IsRevisionInput` 的实际控件树，普通保存交给 `SaveCurrentDocumentAsync`。WPF 整理控件会在原段外的非聚焦点击中间阶段将键盘焦点保留在本轮整理，独立 PDF 页和底栏最终获得的键盘焦点待 Win 实机复测。 [Windows 文件保存和键盘入口](../../../src/TeXeed.App/MainWindow.xaml.cs) · [WPF 整理焦点](../../../src/TeXeed.App/Controls/TurnRevisionEditor.cs)

构建 95 `5444fd2` 和候选均用同一个桥接程序、相同双轮夹具和优化编译。在 macOS 27.2.1 (26B7131) arm64 上，针对三个 PDF 入口和直接处于整理焦点交错运行。每个场景预热一对，记录后续七对。同步焦点阶段记录 PDF 点击、底栏点击或标签激活结束时间。保存分发计时止于 AppKit 事件返回；完成时核对持久记录及编译已结束，再等 150 ms 采集净在用堆和可见控件。净在用堆包含这一段同时发生的分配及释放。三个 PDF 场景的旧版和候选实际落盘对象不同。

使用 [原生复测入口](../../TeXeed.Mac.Tests/ai_revision_save_focus_native/run.py) 指定 `--bridge <已安装的 TeXeed.Mac.Bridge> --baseline 5444fd2 --modes pdf pdf-footer pdf-tab revision --pairs 7`。功能场景使用默认 `--modes`，另用 `--modes pdf --resume` 核对重新进入原段。 [正式配对数据](appkit-paired.json) · [功能用例结果](appkit-functional.json) · [浏览器原型回归](../../../prototypes/ai-chat-v02/turn-revision-browser.test.cjs)
