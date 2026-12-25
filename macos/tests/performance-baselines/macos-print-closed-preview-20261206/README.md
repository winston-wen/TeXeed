# 关闭 PDF 预览后的打印

使用原版打印专项的三页混合尺寸 PDF。夹具为 612 × 792、792 × 612、288 × 432 点，SHA-256 为 `52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f`。从项目正文第 2 页 180% 开始，将 PDFKit 裁切视口平移 36 和 52 点，打开「文件 → 打印与预览」，关闭唯一的 PDF 标签，再从文件菜单打开打印。

AppKit 上实测构建 70 和 71 关闭后使用同一 PDF，却回到第 1 页并禁用「当前视图区域」。候选的关闭前后都显示「当前页 2」，视图区域同为 `(325.021, 224.458, 213.958, 267.083)` 原 PDF 点。Mac 另验证 ⇧⌘P、重开后选取新视口、关闭期间同一路径编译和独立的第二个编译入口。探针创建真实高级打印控制器并等待首面栅格图，窗口保持未显示。 [原生读数](native-functional.json)

Windows `2235abb` 的 `MainWindow.Tabs.cs:97–124` 关闭最后一个预览时保留当前预览和 PDF 路径，`MainWindow.Print.cs:10–15` 从当前预览取页码及区域。已有 Windows 原生实测覆盖预览显示时从第 2 页进入打印。关闭后视口大小和裁切矩形尚待原版原生复测。 [Windows 现有原生打印](../macos-print-source-paper-20261205/windows-2235abb.json)

从仓库运行 `python3 tests/TeXeed.Mac.Tests/print_closed_preview_native/run.py --bridge <核心桥> --extended`。测试从仓库内的 Base64 夹具生成 PDF，用真实核心桥加载，再用 AppKit 菜单派发关闭和打印。正式配对传入 `--revision 68ab991 --pairs 7`，交错两对热身和七对正式样本，包含关闭、读取与绘制首面，以及延迟写入阅读位置。 [夹具](../../performance-fixtures/print-closed-preview/mixed-size.pdf.b64) · [配对原始数据](native-paired.json)

传入 `--equal-first-two --pairs 3` 对照内容和尺寸相等的第 1、2 页。将 `SourceCost.swift` 与产品的 `PDFPrintDocument.swift`、`PDFPrintPlan.swift` 一同以 Swift `-O -parse-as-library` 编译，单独比较进入窗口前带裁切与仅带页码的打印快照。运行参数为解码后的原始三页 PDF 路径。 [等内容首面](native-equal-page.json) · [打印快照](source-cost.json)
