# 双击 AI 会话标签改名

## 功能对照

Windows 0.6.20 `2235abb` 的会话标签双击会命中实际会话 ID。原版代码中，标题首次单击选择该标签，标签留白只让所属网格取得焦点。两种双击都打开主窗口拥有的「重命名 AI 对话」对话框，加载时选中完整标题。WPF `--ai-presentation-only` 派发路由双击，检查窗口归属、完整标题文本、200 个 UTF-16 代码单元的长度属性、空白禁用、关闭取消、确认存盘和草稿保留。测量提交 `e08c662` 的 Windows 任务已通过。 [原版标签事件](../../../src/TeXeed.App/Controls/EditorTabStrip.xaml.cs) · [原版对话框](../../../src/TeXeed.App/MainWindow.AiWorkspace.cs) · [WPF 复测](../../../tests/TeXeed.AppTests/AiPresentationTests.cs) · [Windows CI](https://github.com/winston-wen/TeXeed/actions/runs/47616078843/job/145976386095)

测量提交 `7ff2e7c` 的 `--ai-tab-rename-input-only` 向原版窗口发送真实 HWND 鼠标按下与抬起，WPF 分别在留白及标题记录到点按次数 1、2。用两个同名会话实测后台标签留白打开对话框但保持原活动内容，点击取消保留两个标题，随后从标题再次打开并点击确定，仅写回右栏会话。两份草稿及独立 PDF 预览保留。 [Windows 原生输入验证](https://github.com/winston-wen/TeXeed/actions/runs/47616674115/job/145978263109)

Mac 测试用两个同名会话及右栏活动邻居。从左栏普通输入增加未发送文本，再在右栏后台标签留白和标题真实命中对应 AppKit 视图，各依次发送两次鼠标按下与抬起事件。构建 103 在两处收不到改名面板。候选先在后台标签留白双击，右栏仍显示邻居，输入取消标题后用 Esc 关闭。在标题双击时，首次点按会调出目标。测试核对完整选区、空白 Return、达到 200 后再按键、带前后空格的新标题 Return 确认、桥接存盘和独立进程重开。各栏活动位置、同名的另一条记录、邻居及三个草稿均校验。测试窗口不取得前台，不需实际系统鼠标输入。浏览器用同名标签与相同草稿验证指针双击、Esc、空白、长度、确认及重新载入。 [AppKit 复测](../../TeXeed.Mac.Tests/ai_tab_rename_native/run.py) · [浏览器复测](../../../prototypes/ai-chat-v02/tab-rename-browser.test.cjs)

## 性能

Apple M6、macOS 27.2.1 (26B7131)，同一 Swift 优化编译、桥接程序和 1450 × 780 点窗口。以构建 103 `a6620d65` 为本场景基线，每次从新进程和新夹具开始。预热一对后交错七对，均点同一后台标签留白。只计第二次按下、返回及下一次主队列回调完成布局。净在用堆同一时点取差，保存与冷开另作功能验证。基线没有附属窗口，候选显示三个控件，工作区均为 86 个可见控件。

同步用时中位数为 0.164 → 284.762 ms，布局后为 0.909 → 311.664 ms。净在用堆的配对中位增量为 1,281,664 B，逐对 1,216,960 至 1,367,024 B。用空 AppKit 窗口和同尺寸三个标准控件单独诊断，默认 `beginSheet` 本身约 269–292 ms，选择标题另需约 2–6 ms。关闭普通窗口动画多数仍用约 269–287 ms。诊断将同步时间定位到附属窗口显示，尚未分解新增堆中的系统窗口资源、控件和其他分配。 [逐次样本](appkit.json)

## 复测步骤

以下命令在包含探针的工作树运行。使用同一个安装版的桥，也可用已构建的独立桥替换变量。

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_tab_rename_native/run.py
python3 "$probe" --bridge "$bridge" --baseline a6620d65
python3 "$probe" --bridge "$bridge"
python3 "$probe" --bridge "$bridge" --baseline a6620d65 --build-only
python3 "$probe" --bridge "$bridge" --build-only
python3 "$probe" --bridge "$bridge" --paired-baseline "$base_executable" --probe "$candidate_executable"
node prototypes/ai-chat-v02/tab-rename-browser.test.cjs
```

设置 `base_executable`、`candidate_executable` 为各自 `--build-only` 输出的可执行文件。浏览器入口可以用 `TEXEED_PLAYWRIGHT_PATH` 和 `TEXEED_BROWSER_PATH` 指定已安装的 Playwright 或浏览器。
