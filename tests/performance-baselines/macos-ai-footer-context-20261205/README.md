# macOS 答复时间菜单

Windows 原版 2235abb 在 620 × 850 与 430 × 850 DIP 窗口实测。时间字形、右侧空白、下方空白及分隔线弹出「整理这一轮」「请 AI 改这一轮」「编辑历史」，左侧与下方紧邻区域不弹出菜单。此前的回答选区保持。Mac 使用同一会话和标记在这两种宽度复测，另以 Shift+F10 打开聚焦的答复时间菜单。整理操作指向所点轮次，不带正文段落起点。 [Windows 原生事件和位置](windows-2235abb.json)

Apple M6、macOS 27.2.1，使用同一桥接程序的实际 AppKit 隔离窗口。预热一对后按顺序交替采七对。同步耗时从指针事件到 NSMenu 开始跟踪，进程净在用堆在跟踪结束后读取。以前的同一位置无菜单。620 点下首次打开中位数为 12.46 ms、约 3.07 MB，后续命中约 0.28–0.34 ms、0.75–0.80 MB。430 点的首击已在该进程预热，0.57 ms、0.73 MB，其余命中约 0.28–0.29 ms、0.70–0.72 MB。净堆主要涵盖弹出菜单与 AppKit 缓存。两版正文均有 67 个可见视图，比较左右边界的净堆差约在 4 KB 内。

复测命令为 python3 -B tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py --bridge "$BRIDGE" --output artifacts/ai-footer --before 229daeb --pairs 7。逐对数值依 native.json 中 fields 的顺序读。
