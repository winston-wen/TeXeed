# 项目外文件夹的实时附件

Mac 将 `outside/live-dir/` 拖到已有草稿的原生编辑框，重开会话并保留同一附件。回环模型只根据目录工具返回的句柄读取 `read.txt`。第一次读到 `OUTSIDE-DIR-OLD`，修改磁盘内容后用同一句柄读到 `OUTSIDE-DIR-NEW`，无需重新添加。已有旧格式绝对路径的目录引用也读到新内容。真实 Responses 回环共 12 次请求。

Windows `2235abb` 使用同名、同内容夹具。Explorer 的 FileDrop 数据在实际 WPF `PreviewDragOver` 和 `PreviewDrop` 中都返回 Copy。关闭标签并重开工作区后，绝对路径、附件 ID 和目录句柄保持，附件类型为 directory，未产生上传快照。将 `read.txt` 改为 `OUTSIDE-DIR-NEW` 后，通过列附件、列目录、读子句柄的真实回环取到新内容。未附加的同级文件未被列出，直接用文件名充当句柄返回 `unknown_handle`，搜索同级文件标记返回零项。临时目录联接标记为 `reparse_point`，没有子句柄，搜索跳过该联接。原生试验耗时 4.55 秒，覆盖 WPF 拖放事件和真实目录工具。完整的系统拖动，以及需要来宾系统额外权限的文件符号链接，属于该次验证的边界。 [Windows 事件摘要](windows-2235abb.json)

未附加的同级文件既未进入目录清单也未进入模型输入。指向它的符号链接没有可读句柄，使用该路径发起读取仍被拒绝。直接引用外部文件、外部相对路径或目录符号链接均被拒绝。独立文件的上传快照和已有项目引用通过原附件回归。浏览器原型保存目录引用示例并保留草稿。 [双端夹具](../../performance-fixtures/ai-attachment-drop/external-directory.json) [原生功能样本](functional.json) [复测入口](../../TeXeed.Mac.Tests/ai_attachment_drop_native/external_directory.py)

项目工具以完全访问、执行前询问和只读三种模式复测，均继续按项目路径及各模式权限执行。 [项目工具复测](../../TeXeed.Mac.Tests/ai_project_bridge.py)

Apple M6、macOS 27.2.1，以 `31c30e7` 的桥为基线。两版使用同一个优化的 AppKit 探针、相同文件 URL 和草稿，预热后交错七对。计时避免打开旧版拒绝时的窗口，记录旧桥返回错误和新桥保存并渲染目录行的完整等待。派发配对中位差 −0.010 ms，桥完成 +12.90 ms，等 50 ms 并完成布局 +10.70 ms（+6.52 至 +18.21 ms）。两版均为 29 个可见控件。净在用堆中位数从 −36,352 B 变为 +13,072 B，配对中位差 +55,760 B。旧版拒绝路径后结束，新版另外持久化、解码并持有一个待发送引用，使用已有附件列表更新路径。旧版有一对多保留 640,128 B，其余六对净堆差为 +36,560 至 +87,344 B。 [原生逐对样本](native.json)

Chromium 159.0.8154.6 使用 1000 × 800 视口和相同的目录拖放描述，预热后交错七对。两版都保存同一个目录样例，不复制文件内容。同步派发中位差为 0 ms，等待两帧与 60 ms 后为 +1.60 ms，净 JS 堆配对中位差 +298 B，两版均为 19 个控件。 [浏览器逐对样本](browser.json) [原型计时脚本](../../TeXeed.Mac.Tests/ai_attachment_drop_native/browser.cjs)
