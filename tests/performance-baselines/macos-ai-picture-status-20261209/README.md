# AI 阅读区的图片状态文字

Windows 参照是在 KUMA 的 TeXeed 0.6.29（`07173444`）原生主窗口中打开同一组 Markdown 图片，通过本机回环控制响应。等待时保留请求，失败时返回 HTTP 404，成功时返回合法 PNG。测试覆盖深浅主题、876 和 450 DIP 两档面板宽度，模型请求为零。

普通答复中的 `InlineUIContainer → MarkdownPicture → TextBlock` 从正文左缘开始，占满 763 或 337 DIP，逐行使用 28.125 DIP 的行框。整个状态框以原图片占据的行基线为底向上排。长 alt 在 876 DIP 下等待和失败均为五行。在 450 DIP 下，等待为十行，失败为十一行。两种情况下，对照的图后正文首字均停在视口的 295 DIP。窄格中的状态按整张表的内容宽度折行，单元格裁切超出的部分。另用截断 PNG 在两个宽度重现了 WPF 解码器未处理的 `System.IO.FileFormatException`，已交给 Windows 聊天记录为独立缺陷。 [Windows 分行与尺寸](kuma.json)

Mac 使用阅读区的实际字体和 Core Text 文字路径。原生夹具用真实 AppKit 视区和受控 HTTP 请求检查状态切换，以 Quartz 矢量输出读取绘制出的各行，和同一 alt 的 KUMA 结果逐行核对。脚本将正式应用中的 IBM Plex Sans 带进检测包。浏览器夹具核对状态切换、正文锚点和草稿。

AppKit 夹具在图片锚点移出视口后仍保留向上伸出的状态文字，切换深浅主题时图后首字留在原处。窄表格夹具用其自己的列文字测得 1052 点内容宽度和 62 点裁切宽度，确认缩窄外层视区后仍按整张表排为一行。正文两档宽度均与 KUMA 逐行折行一致。 [AppKit 原始样本](native.json)

第一版候选与构建 237 各测七对，等待两版的实际图片控件挂载，再等待 220 毫秒采样延迟工作。620 点宽下，图片就绪中位数为 439.15→440.55 ms，净在用堆为 22.30→40.63 MB。430 点宽下分别为 440.72→441.92 ms、21.83→26.97 MB。可见控件和视图各为 24、63。启用分配栈记录后，各次快照的堆差集中在系统可清除内存区。其余区的差在 −17 至 +28 KB 之间。 [配对样本](initial-paired.json) · [按分配区采样](heap-zones.json)

构建 238 中，只因窗口滚动而改变可见范围的提示交给滚动视区重绘。文字内容或排版位置有变化时才标记额外重绘。用两端相同字体重新测七对，620 点宽图片就绪中位数为 404.45→408.53 ms，延迟工作结束为 638.19→638.96 ms，净在用堆为 22.37→22.47 MB。430 点宽分别为 402.54→408.42 ms、633.13→638.87 ms、17.80→18.20 MB。移除可清除分配后的净堆配对中位差分别为 +51,248 B 和 +37,312 B，包含状态字形、位置记录及 AppKit 缓存的开销。可见控件和视图仍各为 24、63。 [发布配对样本](native-paired.json)

构建 237 和 238 上，原型的宽表夹具因独立长图盖住测试点击位置而超时。后续夹具分别验证无遮盖的表格目标和图片投影覆盖处的真实点击。图片状态专项、原生图片批注、原图预览及回源专项通过。 [宽表与重叠命中复测](../macos-ai-table-branch-return-20261209/)

```sh
python3 tests/TeXeed.Mac.Tests/ai_answer_image_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --status
node prototypes/ai-chat-v02/revision-history-image-browser.test.cjs
```
