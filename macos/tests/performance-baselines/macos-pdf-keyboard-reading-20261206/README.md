# PDF 键盘阅读与排队 SyncTeX

使用同一份三页 TeX 文档。编译后让源码第 5 行的实际 SyncTeX 结果在应用前等待，并将 PDF 焦点放到正文。从第 1 页的横向中点分别按 End 和 Control+End，结束等待后再核对 PDF 页码和两轴坐标。随后检查 Home、Control+Home 以及到限位后重按 End。 [共用夹具](../../performance-fixtures/workspace-entry-routing/B.tex)

Windows 原版实际响应以焦点所在的 WPF 阅读区为准。普通 End 在第 1 页将 x 从 109.831151 移到 219.662303 DIP，y 保持 0。Control+End 以同一预置状态到第 3 页，x 保持 109.831151，y 到 3001.452852 DIP。原版在等待结束后保留两种位置，后续 Home 和 Control+Home 分别移到左端和文首。 [Windows 原版事件](windows-2235abb.json) [WPF 滚动键源码](https://raw.githubusercontent.com/dotnet/wpf/main/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Controls/ScrollViewer.cs)

Mac 用从未上屏的 AppKit 窗口。按键通过预览的处理入口交给真正拥有焦点的 PDFKit 视图。普通 Home 和 End 只改变横轴，Control 修饰时只改变纵轴。当按键已经在限位时，依然取消待定位的请求，实际滚动记录维持原样。另核对原生上下键、Page Up／Page Down、带 Command 的组合、普通源码和嵌入文字框。Fn 组合使用本地事件模拟，实体 Mac 键盘按键方式见 Apple 说明。 [同键基准](baseline-functional.json) [Mac 候选](functional.json) [Apple 键盘快捷键](https://support.apple.com/102650)

同机与 `0c44dd2` 预热一对后交错采七对。普通 End、Control+End、右端重复 End 的同步配对中位差分别为 −0.36、−0.93、−0.48 ms。包含待定位结果释放、已有阅读位置保存及 60 ms 等待后分别为 −10.49、+361.56、−366.59 ms。Control+End 的完整保存增加 350 ms 防抖等待，边界重复 End 保持位置并省去旧版误跳后的保存。可见控件均为 36。 [逐次原生样本](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/pdf_keyboard_reading_native/run.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --before 0c44dd2
```
