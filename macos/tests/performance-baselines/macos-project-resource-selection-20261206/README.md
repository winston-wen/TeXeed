# 项目树中的 PDF 资源

项目夹具包含引用的 `figure.pdf`、内容相同且未引用的 `loose.pdf`、主文件和可编辑的 `note.txt`。在两端编译主文件，打开项目文件树，停在源码第 4 行第 6 列、PDF 第 1 页 125%。先打开并关闭两份 PDF 的右键菜单，再依次点击文件行、固定后的资源按钮以及纯文本文件行。

Windows 原版的记录见 [windows-2235abb.json](windows-2235abb.json)。Mac 原生探针运行真正的 AppKit 表格按下和释放事件，右键走应用内的菜单跟踪，实际编译与文本读取使用同版本核心桥。探针拦截外部打开和错误弹窗的入口并记录调用，窗口禁止激活且始终在屏幕外。构建 66 会尝试启动已引用 PDF 的外部程序，为未引用 PDF 弹出类型错误，并主动将焦点还给源码。正式性能基线是构建 67 `b3f5fe1`，其项目树已保留行焦点。

从仓库运行 `python3 tests/TeXeed.Mac.Tests/project_resource_selection_native/run.py --bridge <候选桥> --guarded`。探针在真实核心完成文件解析后暂扣两次结果，分别验证新文件选择和换项目后保留最新状态。另验证不可解码的文本显示错误状态、保留原选中文档。 [Mac 原生功能读数](native-functional.json)

配对使用 `--bridge <候选桥> --baseline-bridge <构建67桥> --revision b3f5fe1`。两对热身和七对正式样本都使用相同的四文件目录、AppKit 事件和真实核心桥。每对交替先运行哪一版。 [Mac 配对原始数据](native-paired.json)
