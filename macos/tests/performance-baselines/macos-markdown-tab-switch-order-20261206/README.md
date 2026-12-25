# Markdown 表格输入期间切换标签

主稿第三行后有一列 Markdown 表格。打开主稿与同目录的 `sibling.md`，回到主稿并单击「原样」所在单元格。用应用菜单处理 ⌘A，再输入「已」和「改」。原生探针保持独立的两项桥接请求，按 Esc 后点击 sibling。在第一字到达主稿、第二字仍等待时再点 main。释放第二个桥接请求，持续观察实际编辑器、活动文稿及草稿。另做只点 sibling 和在标签切换前明确按 ⌘S 的对照。

Windows 原版先 Ctrl+A，再按两个实际字符事件替换原格。原版切回 main 后再撤销两次，中间状态为「已」。Mac 构建 71 的两个桥接请求分别进入草稿，第一次撤销直接恢复「原样」。 [Windows 原版与 Mac 构建 71 事件](original-observations.json)

两版的双次选标签对照均保留两标签和完整的「已改」草稿，候选稳定停在最后一次选择的主稿。只点 sibling 时，候选等待两次输入后再打开它。独立 ⌘S 在两版中保存完整主稿。 [AppKit 原生功能数据](appkit-functional.json) · [七对性能数据](appkit-paired.json)

运行 [AppKit 探针](../../TeXeed.Mac.Tests/markdown_project_workspace_native/run.py)，用 `--tab-order --bridge <TeXeed.Mac.Bridge>` 进入专项。用 `--before --source-root <baseline checkout>` 验证原始路径。两版探针都已构建时，用 `--binary` 指定候选探针，`--paired-before` 指定基线探针。探针在隔离临时项目内运行，应用窗口隐藏，键鼠事件只在测试进程内分发。
