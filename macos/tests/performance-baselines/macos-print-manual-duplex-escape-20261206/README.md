# 手动双面取消背面

三页彩色 PDF 的选择顺序为 `3,1,2`，两份，不逐份，手动短边翻面。原生打印窗口先生成正面 `3,3,2,2`，再显示放回四张纸的提示。默认背面逆序且旋转 180°。确认后生成 `空白、空白、1、1`，两张带内容的背面以实际输出的像素验证旋转。Esc 和「取消背面」都应关闭提示，只保留已经生成的正面。

Windows `2235abb` 的 `PdfPrintWindow.PrintAsync` 先提交正面，等待 `ManualDuplex` 对话框返回，再按返回值提交背面。`PdfPrintDialogs.Create` 给取消按钮设置了 `IsCancel`。原版 Windows 的既有 `--print-only` 运行覆盖两份双面按整张纸成对与本地 XPS。Windows 的放纸提示和 Esc 行为来自该版本源码。Mac 主打印窗口可以预先调整背面逆序和旋转，Windows 原版在放纸提示中选择这两项。

Mac 用构建 92 的打印源和同一份已归档 Windows PDF。原生 `NSAlert`、按钮和键事件照常运行，现有测试钩子将提交写到临时 PDF，供检查各面的颜色、空白和旋转。用于性能的确认、按钮取消分别预热一对并交错采七对。测量从触发对应按钮至界面恢复和输出结束，再等待 40 ms 记录净在用堆。测试输出止于临时 PDF。 [原始样本](native.json)

基准的 Esc 未关闭放纸提示。候选用同一个 AppKit 键事件直接关闭，落盘仍只有四个正面。两版点击「打印背面」均得到四个背面，第三面的 96 × 96 像素图与旋转后的参考图一致。两版点击「取消背面」也只保留正面。

确认结束并稳定后的耗时配对中位差 −4.62 ms，净在用堆配对中位差 −5,904 B，逐对范围 −33,856 至 +5,024 B。按钮取消的耗时配对中位差 +0.93 ms，净在用堆配对中位差 +1,872 B，范围 −37,952 至 +42,368 B。两种操作都从有 6 个可见控件的放纸提示开始。

```sh
fixture="$(mktemp -d)/mixed-size.pdf"
base64 -D -i tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64 > "$fixture"
python3 tests/TeXeed.Mac.Tests/print_manual_duplex_native/run.py \
  --fixture "$fixture" \
  --baseline d69fca8 --pairs 7
```
