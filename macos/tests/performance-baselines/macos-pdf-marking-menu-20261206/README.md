# PDF 圈点时的右键菜单

Windows 原版记录了普通及已进入圈点时的菜单项、启用状态、跨预览退出与两条区域批注。Mac 使用相同 PDF 页码和指定框选坐标，夹具为本地生成的三页和两页 PDF。 [Windows 原版记录](windows-2235abb.json)

Mac 通过 `NSApplication` 处理右键、Control 点按和 Esc，统计实际 `NSMenu` tracking。抬起位置与按下位置相差 20 × 15 PDF 点，跳转仍取按下时的点。构建 74 圈点时的菜单等待系统双击间隔，短间隔重复右键会退出。候选在松开后打开菜单，短间隔重复各打开一份菜单。分别用 Esc 和菜单项退出，并检查两个原预览的框选、浮窗焦点和保存后的区域。 [AppKit 两版功能数据](appkit-functional.json)

预热一对后采正式七对，从松开右键测到 AppKit 实际开始菜单 tracking。 [逐对原生样本](appkit-paired.json)

运行 [原生探针](../../TeXeed.Mac.Tests/pdf_annotation_pins_native/run.py)，带 `--marking-menu --bridge <TeXeed.Mac.Bridge>`。对旧版用 `--source-dir <source tree>` 与 `--baseline`。用 `--compare 973acd7` 做同机配对。现有二进制可用 `--baseline-binary` 和 `--binary` 复用。测试使用隐藏且禁止激活的窗口，事件只在进程内派发。
