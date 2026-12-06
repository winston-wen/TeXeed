# 放纸提示中的背面选项

Windows `2235abb` 在提交手动双面的正面之后打开 `PdfPrintDialogs.ManualDuplex`。每次提示都默认逆序，短边另默认旋转 180°。该版本的既有 WPF 专项验证了按整张纸复制和本地 XPS，放纸提示的默认值与提交顺序以原版源码为依据。

Mac 只在放纸提示中显示背面逆序和旋转。两项选择只用于当前背面任务，正面已先提交。关闭提示后再次打印会按这一次的翻转边恢复默认。主窗口仍能预览、保存排版 PDF 和选双面方式。

用同一三页彩色 PDF，页码 `3,1,2`、两份不逐份，比较构建 93 和候选。基准在主窗取消勾选两项，候选在实际提示里取消勾选两项。两版都先生成 `3,3,2,2`，背面为 `1,1,空白、空白`，背面像素与原方向参考一致。两版的预览及直接排版 PDF 像素哈希相同，导出在实际保存目标处换用临时文件。主打印窗口可见控件从 51 个减至 49 个。另复测短边确认、长边提示默认、同一窗再次打印，以及按钮和 Esc 各自取消背面。提交路径使用本地 PDF 代替系统打印队列。

离屏双面选项复测保留回环 IPP 能力检查。手动长边、短边及刷新三种状态的预览与单面相同。手动双面保存排版 PDF 时，三面按双面规则补为四面。 [离线预览与补白](offline-preview.json)

确认与取消各预热一对再交错采七对。统计从放纸提示的按钮激活至本地操作结束，再等待 40 ms。确认的稳定时间配对中位差为 −4.96 ms，净在用堆中位差 +3,040 B，逐对为 −25,280 至 +55,568 B。取消的稳定时间中位差为 −4.45 ms，净在用堆中位差 +336 B，逐对为 −26,192 至 +10,432 B。放纸提示都显示 6 个可见控件，主窗每对都少两个。 [流程与配对样本](native.json)

```sh
fixture="$(mktemp -d)/mixed-size.pdf"
base64 -D -i tests/performance-fixtures/print-closed-preview/mixed-size.pdf.b64 > "$fixture"
python3 tests/TeXeed.Mac.Tests/print_manual_duplex_native/run.py \
  --fixture "$fixture" \
  --baseline 73ddee3 --baseline-has-escape --pairs 7
python3 tests/TeXeed.Mac.Tests/print_duplex_native/run.py \
  --fixture "$fixture"
```
