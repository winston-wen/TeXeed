# PDF 预览的鼠标双键拖动

KUMA 上的 Windows 0.6.29 主窗口，在 230% 和适宽下各测四种按键顺序。指针向左上移动 64×40 DIP 时，高倍率滚动偏移增加 64×40 DIP，适宽只增加纵向 40 DIP。反向移动 26×18 DIP 后，累计偏移分别为 38×22 和 0×22 DIP。两组的视口中心页从第 2 页变为第 3 页。第二键按下即出现抓手，松开任一键时恢复指针并停止。分栏时第一键激活 PDF 所在栏，左右栏各自的活动标签保留。 [KUMA 原生读数](kuma.json)

Mac 使用 560×600 点原生 PDFKit 测试窗口及三页矢量 PDF，在倍率 1.8 和适宽下各测四种按键顺序。两轴的可见内容移动、抓手状态、反向和松手后的静止与 KUMA 一致。PDFKit 的文档坐标随倍率变化，位移换算到窗口点并用 PDF 内实际标杆再次核对。AI 阅读区用同一组事件处理逻辑复测了正文、宽表、公式与图片。 [AppKit 坐标及抓手](appkit.json) · [AI 阅读区复测入口](../../TeXeed.Mac.Tests/ai_reader_drag_native/)

双向跟随专项另编译真实三页 TeX。分栏中的 PDF 通过 40 点拖动从第 2 页进入第 3 页，确认第 3 页可见，中心 SyncTeX 映射与源码视区同为第 117 行。源码光标留在原来的第 40 行，未打开菜单。KUMA 复测使用自己的六页夹具，分栏与同栏都从第 3 页进入第 4 页。切回同栏中的源码可查看后台已更新的视区。 [AppKit 跨页 SyncTeX](appkit-synctex.json) · [KUMA 跨页和同栏读数](kuma.json)

构建 201 与 202 在同一 Mac、同一份 PDF 和按键序列下热身后交错测七对。八次拖动的同步派发配对中位差 +1.817 ms，含最后 120 ms 等待和布局的总耗时 +2.443 ms。净在用堆配对中位差 +139,936 B，范围 −114,992 至 +2,445,104 B，可见控件均为 2。新版测量包含实际移入视口的 PDFKit 页面绘制及视区通知，净堆数据无法分解这两项。拖动使用已有滚动区、原生窗口事件和共享矢量指针。 [逐对样本](appkit-paired.json)

```sh
python3 tests/TeXeed.Mac.Tests/pdf_reading_drag_native/run.py --before cd6f5085 --pairs 7
python3 tests/TeXeed.Mac.Tests/pdf_context_follow_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --bidirectional --output artifacts/pdf-context-follow
```
