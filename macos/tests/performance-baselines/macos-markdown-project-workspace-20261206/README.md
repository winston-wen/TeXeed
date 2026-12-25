# 独立 Markdown 工作区

夹具含 `main.md`、`sibling.md` 和 `assets/sample.txt`。正文及新增文字与 Windows 原版一致。先在主稿第三行插入「新」，再从项目树筛选并打开同目录的 Markdown，回主标签核对草稿和光标。取消筛选后进 `assets`，把文本改为 `plain asset 独立保存` 并保存，读取三个文件的磁盘内容，回主标签核对草稿。

Mac 使用应用原生 `NSTableView` 的鼠标跟踪和文件菜单的 ⌘S 处理，窗口运行于隐藏模式。打开文档的样本通过系统回调提供已选路径，测点从回调进入开始。Windows 同场景记录包含原生文件选择器。另用实际桥接延缓一次 sibling 查询，先点回主标签，再让旧读取返回，核对活动源文件和打开的标签。

另用签名版 Mac 构建 67 在真实文件选择器中执行「文件 → 打开文档…」，选中 `sibling.md` 并点击「打开」。`main.md` 仍为窗口的主文件，两个标签均可见，焦点进入 `sibling.md` 的编辑区。点击主标签恢复未保存的「新」及第 3 行第 2 列的光标。测试前后三个夹具文件的 SHA-256 一致。此项独立于性能样本。

[Mac 原生功能数据](native-functional.json) · [Windows 2235abb 记录](windows-2235abb.json) · [七对原生性能数据](native-paired.json) · [同进程保存数据](save-attribution.json)

运行 [AppKit 复测](../../TeXeed.Mac.Tests/markdown_project_workspace_native/run.py) 时，用 `--bridge` 指定已经构建的 macOS 桥接程序。按需用 `--source-root` 指定构建 66 源，带 `--before` 构建基线并复测。两版探针都已构建时，用 `--binary` 给出候选探针，再用 `--paired-before` 给出基线探针。写盘归因使用同候选探针的 `--save-attribution --samples 3`。探针输出各自的临时项目、逐段原生读数和汇总文件。
