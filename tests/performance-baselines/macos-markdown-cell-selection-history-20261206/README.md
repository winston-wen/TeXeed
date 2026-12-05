# Markdown 表格撤销与正文选区

Windows 0.6.20 `2235abb` 用[短文稿](../macos-markdown-tab-switch-order-20261206/original-observations.json)从正文偏移 0 开始，单击原位格，逐字符输入「已」和「改」，Esc 后切走并切回正文。连续两次撤销得到「已改 → 已 → 原样」，最后的正文光标是 0。原位格从首字边界点开时原版最后的格内光标也是 0。原版按每次文档替换保存正文选区，撤销恢复，重做把位置按本次替换重新定位。 [AvalonEdit 6.3.1 的文档选区更新](https://github.com/icsharpcode/AvalonEdit/blob/v6.3.1/ICSharpCode.AvalonEdit/Editing/TextArea.cs#L301-L338) · [选区偏移规则](https://github.com/icsharpcode/AvalonEdit/blob/v6.3.1/ICSharpCode.AvalonEdit/Editing/SimpleSelection.cs#L96-L112)

Mac 除短文稿，另测表格上方、下方的非零光标，下方选区及格内焦点。用两次真正的 Unicode 键位事件提交字符，以源码标签的鼠标事件切走并切回。检查历史中的两次撤销及两次重做、实际选区、焦点、编辑前后视口与两个文件的字节及修改时间。

另在真实桥接响应前按 Esc，并在正文主动选择其他位置。原稿仍未改变时释放第一条请求，确认出现「已」，再释放第二条并确认出现「已改」。读取两次响应后的正文选区和后续四次历史操作的位置。同次操作的诊断版只在收到补丁时采集选区，四次历史都落在按 Esc 后的新选区 `{20,1}`。 [原生功能对照](appkit-functional.json)

同机在隐藏 AppKit 窗口交错采样，计原生输入开始到两次桥接补丁完成，同时计第一次撤销完成渲染，另读取操作结束后 70 和 520 ms 的进程净在用堆。 [逐对性能数据](appkit-paired.json)

运行 [AppKit 探针](../../TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)，指定 `--cell-undo-selection --bridge <TeXeed.Mac.Bridge>`。运行历史版时附加 `--before --source-root <baseline checkout>`。已有两版探针时用 `--binary` 指定候选和 `--paired-before` 指定基线。只验证迟返时可用 `--cell-undo-selection-fast`。
