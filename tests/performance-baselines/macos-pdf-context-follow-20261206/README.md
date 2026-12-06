# PDF 副键按下与待处理的源码跟随

Windows `2235abb` 的 [PDF 预览](../../../src/TeXeed.App/Controls/PdfPreview.cs) 在 `PreviewMouseDown` 先发出 `ViewInteracted`，[入口调度](../../../src/TeXeed.App/MainWindow.Entries.cs) 对当前预览取消待处理的 SyncTeX。后续 [PDF 圈点菜单](../../../src/TeXeed.App/Controls/PdfPreview.Ai.cs) 使用按下时的文档和坐标。既有 [窗口输入记录](../macos-workspace-command-targets-20261206/windows-2235abb.json) 与 [圈点记录](../macos-pdf-marking-menu-20261206/windows-2235abb.json) 验证活动预览的切换和普通、圈点菜单的平级命令。该记录中的「Right」是工作区逻辑焦点；未把它当成 WPF 键盘焦点，也未在 Windows 重跑本次刻意延后的 SyncTeX。

同一三页 [B.tex](../../performance-fixtures/workspace-entry-routing/B.tex)，实际 TeX Live 编译，源码光标在可回到第 1 页的位置，PDF 独立分栏显示第 3 页、62%。保留实际计算出的 SyncTeX 结果，在本地 AppKit 副键按下与松手之间释放。用实体副键对应的原生事件点纸面，用 macOS 的 Control 点按点纸面外的预览留白；后者不是 Windows 的 Ctrl+左键回源。探针未使用系统全局事件或物理触控板。源框键盘焦点与选区、PDF 实例和缩放不变；原生菜单按纸面位置启用「跳转到源码」，留白仅此项禁用。记录菜单与锚点，但不在屏幕上弹出。新行为只处理副键，不变更普通左键、滚轮边界和键盘回源。

构建 107 在两条路径上均被拉回第 1 页；新行为在按下时取消旧结果，直到松手和延迟任务结束仍停在第 3 页。预热后交替先跑旧版或候选，共七对。同样记录按下返回、释放旧结果后完成的时间、原生菜单建立、延迟高亮撤除后的时间和净在用堆。可见控件按实际工作区容器边界裁切计算，不计未显示的菜单弹层。构建 107 仍产生实际翻页和延迟清除的高亮，属于这次取消消除的工作。

Apple M6、macOS 27.2.1（26B7131），优化编译。下表为「候选减构建 107」。两场每次均有 35 个可见控件。

| 指标 | 纸面副键配对中位差 | 留白 Control 点按配对中位差 |
| --- | ---: | ---: |
| 按下返回（ms） | +0.00417 | +0.00004 |
| 释放跟随后结束（ms） | -1.061 | -0.877 |
| 松手后菜单备妥的全程（ms） | +0.780 | +0.084 |
| 待延迟清理完成（ms） | +5.908 | -7.454 |
| 菜单备妥时净在用堆（B） | -67,104 | -15,792 |
| 延迟清理后净在用堆（B） | -106,080 | -10,304 |
| 可见控件 | +0 | +0 |

按下、菜单和延迟清理耗时的逐对差有正有负；旧跟随结束耗时和两个净在用堆指标在七对中均下降。候选没有执行构建 107 测量中的额外 PDF 定位和高亮。纸面延迟后堆数据有一对额外释放约 1 MB，不用该对极值代表正常成本。

[逐次样本](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/pdf_context_follow_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --baseline 5900b9fc --pairs 7 --output artifacts/macos-pdf-context-follow
```

补测 Windows 原版：真实副键在纸面和页外留白均停止已启动的 150 ms 跟随，按住约 530 ms 后预览仍在第 3 页；无按键对照确实跳第 1 页。两案键盘焦点均留在左栏源码。两端用各自实编的三页 A4，未声称采用同一 PDF 字节或相同缩放。 [Windows 事件与焦点摘要](windows-held-right-summary.json)
