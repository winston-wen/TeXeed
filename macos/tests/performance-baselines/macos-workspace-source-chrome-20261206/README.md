# 基础工作区编译输出和辅助线

本记录对应 0.6.25 之前的输出入口。两侧改为独立按钮后的尺寸和焦点见 [0.6.26 原生实测](../macos-compile-output-tab-cycle-20261208/)。

Windows 原版的 [基础工作区](../../../src/TeXeed.App/MainWindow.xaml) 使用 42 DIP 标签条和 28 DIP 状态栏；编译输出是单个 205 DIP 标签容器，外加上方 1 DIP 边界。左侧保留展开／收起提示；右侧直接点击当前编译状态，悬停提示「编译输出」。两侧共用同一展开状态。焦点换到另一基础源码编辑器时，将同一个输出控件移到该栏。参照 [原版输入及栏位路由](../../../src/TeXeed.App/MainWindow.Tabs.cs) 和 [原版状态栏测试](../../TeXeed.AppTests/ThemeTests.cs)。独立 PDF 的标签条是 42 DIP，见 [独立分栏](../../../src/TeXeed.App/MainWindow.PreviewDocks.cs)。

Mac 只移动唯一的编译面板，不重建日志。展开时面板占据源码正文和状态栏之间的位置；相邻 PDF 页面不会被此面板压缩。两栏均可切换输出；切换栏后保留「问题」或「完整日志」选项和源稿状态。右栏状态随编译状态更新，单行在右端行列位置前截断。侧栏、独立 PDF 和内部 PDFKit 滚动条没有更改。

使用同一份浅色 ResearchNote 的项目文件及 `latexmk` 编译的两页 PDF，分别打开 1280×720、980×410 点离屏窗口。以工作区左上角为基准测量原生标签条、两个正文、外层状态、编译输出及侧栏；在其中一组再挂载独立 PDF 核对其标题及正文起始线。核对从左、右打开或关闭日志、保留选中文件和日志页、左右文章切换与草稿、真实 PDF 可见页数。另用超长错误状态确认宽、窄窗口中，右按钮范围及行列位置均不移动。窗口透明且禁止激活。计时从源码状态栏发出同一打开操作，到同步布局及等待 45 ms 后的布局；记录净在用堆和可见控件。

```sh
python3 tests/TeXeed.Mac.Tests/workspace_source_chrome_native/run.py \
  --project examples/ResearchNote --baseline 5900b9fc --pairs 7
```

加 `--bridge /绝对路径/TeXeed.Mac.Bridge --pairs 0` 单独复测项目窗口指针：先实际打开两个源码文件，在已打开的正文里点击（不点标签），输出随正文分栏移动。若输出所在栏已切为 PDF，则先隐藏输出而保留展开状态；在另一侧主动点击开关，第一次收起，第二次在该侧展开并保留「完整日志」。指针由隐藏的原生窗口分发，不使用全局事件或前台焦点。

Windows 数值来自当前原版 XAML 和 WPF 测试断言。本轮只新测 Mac。

[原始 AppKit 样本](appkit.json) · [实际工程正文指针结果](source-pointer.json)

补测 Windows 原版 1150×700 DIP：实际状态栏为 28，展开日志为 206，同一日志随左右正文焦点移动。右侧状态文字按钮获焦，第一次点击迁移并收起，第二次展开。记录另含标签和日志首行的绝对矩形；不同窗口尺寸下不直接比较绝对坐标。 [Windows 原生矩形摘要](windows-source-log-summary.json)
