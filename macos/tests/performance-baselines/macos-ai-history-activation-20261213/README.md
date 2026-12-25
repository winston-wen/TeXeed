# 从 AI 历史列表打开会话

## Windows 主窗口

KUMA 私有桌面运行 Windows 0.6.39（300c159f）的 MainWindow，使用 20 条合成会话。左栏是历史，右栏显示源码，01 在右栏后台。以下操作从历史第 1 页开始。按下标题时该标题均先获焦。

| 操作 | 双击等待期结束后 | 点击历史标签 |
| --- | --- | --- |
| 单击 02 | 左栏激活 02，右栏保留源码，主窗口获焦 | 左栏第 1 页，标签获焦 |
| 单击 03，约 150 ms 后滚轮翻页 | 第 2 页短暂可见，焦点回到窗口，约 538 ms 已激活左栏 03，窗口仍获焦 | 左栏第 2 页，标签获焦 |
| 单击 04，约 140 ms 后点下一页 | 04 未打开，左栏第 2 页，下一页按钮获焦 | 无须切换 |
| 单击 01 | 右栏原标签激活，主窗口获焦，左栏历史仍可见 | 左栏第 1 页，标签获焦，右栏仍显示 01 |

01、02、03 在各自输入框保留草稿，04 保留原记录。Windows 测试日志保存在 KUMA 的 `artifacts/mac-handoff-wpf-ai-history-view-20261213/main-navigation/main-history-navigation.json`。

## AppKit 对照

原生探针启动隔离的 AppDelegate、TeXeedWindow 和项目。窗口在屏幕外，覆盖 isKeyWindow，禁止抢占桌面前台，测量窗口内第一响应者。检查历史在右栏、01 已在左栏时的对称路径，再把历史移至左栏，分别模拟大屏和小屏。首次从左栏打开历史的落点单独记录。标题和箭头由窗口分派按下与松开事件，滚轮事件送入列表视区，返回通过标签按钮 performClick，最近会话通过菜单动作直接调用。

两次翻页的间隔均为 100 ms。activationMs 从标题按下到目标标签激活，箭头组等待系统双击间隔后另加 100 ms 验证无误开。settledMs 再等 750 ms，记录延迟任务后的第一响应者、可见控件数和在用堆净差。返回历史 280 ms 后核对按钮身份及页码。测试核对各目标输入框、原会话文件中的全体草稿。测试不覆盖前台应用之间的焦点切换。

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_history_workspace_native/activation.py --bridge "$bridge" --output artifacts/history-activation --pairs 4
python3 tests/TeXeed.Mac.Tests/compact_grid_native/capture.py --bridge "$bridge" --output artifacts/history-grids --conversation
```

[原生数据](native.json)与[浏览器数据](browser.json)均先预热一对再交替执行。浏览器使用 history-workspace-browser.test.cjs，设置 TEXEED_HISTORY_WORKSPACE_BASELINE 指向 5dc1b0b1 原型的 index.html，TEXEED_HISTORY_WORKSPACE_REPORT 为输出路径。浏览器计时通过标题的无鼠标点击入口直接打开会话，往返各等两帧，另用真实单击及滚轮验证延迟路径。原型只有一栏。

[搜索框对照](control.json)对两版增加相同的 `--search-control --pairs 3`。每次操作前让搜索框获取焦点，等待 100 ms，确认第一响应者再测。该对照可检查返回标签时少一次搜索框聚焦对下次操作的影响。净堆差包含 AppKit 编辑器和缓存的建立与释放，不能由此推算累计分配量。

另用 compact_grid_native 的项目夹具让右栏会话在后台、预览在前，左栏显示历史。调用历史页的打开回调后，右栏恢复已有会话，左栏历史保留，焦点回到主窗口。选回历史，确认按钮获焦。将历史拖入独立分栏，关闭右栏会话再从历史打开，会话进入历史所在的独立分栏。
