# AI 历史页的文字位置和跨区焦点

KUMA 的 Windows 0.6.39（300c159f）运行在私有桌面，使用 20 个合成会话。每个会话一轮，仅第一个已打开。Mac 和原型沿用[包含草稿及四条匹配的 20 会话夹具](../../TeXeed.Mac.Tests/ai_history_workspace_native/fixture.json)。分别在 876 × 727 和 450 × 727 的深浅主题检查历史页。Windows 输入 needle42 后匹配一条，Mac 和原型匹配四条。两边比较输入位置和焦点时使用相同的文字。

| 控件 | KUMA 文字起点 x | 基线 y | Mac 构建 284 |
|---|---:|---:|---|
| 搜索 needle42 | 29 | 37.547 | 29，37.547 |
| 页码 1 | 48 | 696.777 | 48，696.777 |
| 改名 合成 abc | 57 | 180.610 | 第七行 57，288.610 |
| 已选中 0 条 | 791.87 或 365.87 | 80.277 | 791.873 或 365.873，80.277 |
| 使用提示 | 18 | 111.410 | 18，111.409 |
| 分页计数 | 89 | 697.737 | 89，697.737 |

改名取 Windows 第二行及 Mac 第七行，换算时相差五个 36 点行高。20 点高的输入行从 18 点裁切区上沿开始，底部裁去 2 点。页码框内高 19.29，16.25 点输入行在其中居中。AppKit 将裁切区边缘对齐屏幕像素，测试逐项允许四分之一点取整误差。非编辑状态的文字位置用控件起点与导出 PDF 的实际文字矩阵核对。字体来自本机 WindowsUI 目录；测试隔离目录只链接该目录。未安装对应字族时系统回退，字形与字宽可能不同。

## 焦点验证

独立历史页从页码框按 Tab 到搜索按钮，再到搜索框。进入页码框时插入点在 1 前，按 Enter 翻页后仍聚焦页码。改名时从文本框按 Tab 到提交按钮，Shift+Tab 返回，Esc 取消后焦点到窗口。搜索按钮点击后保留按钮焦点。页码双击未在 KUMA 证实。

嵌入主窗口时，从页码框连续三次按 Tab。KUMA 与 [AppKit 工作区](workspace.json) 结果按下表顺序排列。

| 历史页位置和布局 | 第一次 | 第二次 | 第三次 |
|---|---|---|---|
| 右栏、侧栏展开 | 侧栏分隔线 | 编辑分隔线 | 编辑分隔线 |
| 右栏、侧栏收起 | 编辑分隔线 | 编辑分隔线 | 编辑分隔线 |
| 左栏、右栏显示预览 | 预览标题 | 侧栏分隔线 | 编辑分隔线 |
| 左栏、右栏源码活动且保留预览 | 预览标题 | 源码标题 | 源码眼睛按钮 |

[历史页原生探针](../../TeXeed.Mac.Tests/ai_history_workspace_native/Probe.swift) 与 [工作区探针](../../TeXeed.Mac.Tests/ai_history_workspace_native/WorkspaceFocus.swift) 分别以 Swift 5、-parse-as-library 编译，链接除 AppDelegate.swift 外的 TeXeedMac 源码。历史页性能测试另加 -O -whole-module-optimization。用 a3bbb193 和候选源码分别编译，再向同目录 run.py 提供 --bridge、--output、--probe、--baseline a3bbb193 和 --baseline-probe。[旧版字形和控件](before.json)在修改前采集。[首次进入](cold.json)及[预载字体](warm.json)分别预热一对，交错测七对。后者对两个版本都设置 TEXEED_HISTORY_WARM_FONTS=1。耗时单位为毫秒，净在用堆单位为字节，包含桥接等待和控件更新。

[原型回归](../../../prototypes/ai-chat-v02/history-workspace-browser.test.cjs)运行两套尺寸和主题。性能模式为当前版本和完整旧版原型各使用一个页面，设置 TEXEED_HISTORY_WORKSPACE_BASELINE 和 TEXEED_HISTORY_WORKSPACE_REPORT 后采集[八对样本](browser.json)。预热后两个版本各先执行四次。
