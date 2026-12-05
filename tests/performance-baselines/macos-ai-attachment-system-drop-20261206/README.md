# macOS 系统跨进程附件拖放

构建 62 `10a4983`。源窗口使用独立 AppKit 进程，以 NSURL 写入标准文件拖放数据，从原生 `NSDraggingSession` 开始。接收窗口使用同一构建的生产会话编辑框及签名桥。Quartz 按住 Shift 并实际拖过两个窗口。三次拖放在源端均结束为跨应用 Copy，目的编辑框均读到 Shift。源软件为隔离 AppKit 探针。

| 文件或目录 | 接收项 | 修改磁盘后实际读取 |
| --- | --- | --- |
| `project/parts/notes.txt` | 文件路径引用 | `DROP-PROJECT-A2` |
| `outside/notes.txt` | 上传快照 | `DROP-OUTSIDE-B1` |
| `outside/live-dir/` | 目录路径引用 | `OUTSIDE-DIR-NEW` |

关掉两个临时窗口后，独立桥进程重新读出三条记录和原草稿。回环模型发出四次 Responses 请求，读取了表中的三份内容。接收回调转发实际收到的附件输入并记录修饰键，生产代码负责处理和保存。两个探针使用隔离的配置及目录，退出后实际前台进程与开始前一致。 [系统拖放样本](mac-system-drop.json)

Windows 原版的 WPF 接收端和持久化已用相同附件内容验证。另一次系统跨进程复测启动了独立 WPF FileDrop 源与原版输入框，来宾 RDP 处于断开状态，获取输入桌面时返回错误 5，该次目标收到零次系统拖放。 [WPF 接收复测](../macos-ai-attachment-drop-20261206/windows-2235abb.json) · [系统拖放尝试](windows-ole-2235abb.json)

在可用的本机图形会话复测。脚本通过预检后短时打开两个窗口，使用 Quartz 发送并监听鼠标事件。侦测到外部用户操作、锁屏或额外对话框时退出。准备步骤只编译探针。

```sh
python3 tests/TeXeed.Mac.Tests/ai_attachment_drop_native/system_drag.py \
  --build artifacts/macos-system-drop-probes --prepare-only
python3 tests/TeXeed.Mac.Tests/ai_attachment_drop_native/system_drag.py \
  --build artifacts/macos-system-drop-probes \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
```
