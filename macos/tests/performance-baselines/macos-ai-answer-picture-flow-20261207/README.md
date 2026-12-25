# AI 答复段的图片排版和裁切

Windows 参照为 KUMA 上的正式版 0.6.23（`f00d9546`）。[KUMA 原生坐标、截图索引](../macos-ai-history-picture-flow-20261207/kuma-0623.json) 中的普通回答与编辑历史使用独立的 Markdown 阅读视区。本目录的 Mac 样本使用同一组 96×80 图片（Windows 解码后的大小为 96.013×80.011 DIP）。原生探针以同一答复段的起始纵坐标为零，横坐标则相对外层阅读区左缘；扫描实际绘出的图色，并在裁切边界两侧测试是否命中图片。

| 场景 | Windows 图片可见范围，DIP | macOS 控件可见范围，点 |
| --- | ---: | ---: |
| 图片前一段，图片超出顶边 | 0–60.303 | 0–60.300 |
| 再前置两段，图片覆盖段内前文 | 56.547–136.557 | 56.550–136.550 |
| 图片为答复段首行 | — | 0–22.175 |

前两种场景的后一行文字基线在 Windows 分别为 98.43、174.683 DIP，Mac 分别为 98.425、174.675 点。第三种是 Mac 隔离回归，不作为新增的 Windows 实测。另用大图、无描述图、本地回环 HTTP 图测试自然尺寸、答复段菜单、批注与追问的完整源锚点、原图预览及回源。编辑历史的原答、手改稿、AI 改稿、窗口缩放、高 DPI、迟到的旧版本图片独立复测。浏览器原型验证了绘制、命中和草稿保留。

## 同机性能

Apple Silicon、macOS 27.2.1、Swift 6.4.2；同一 AppKit 夹具、相同桥接层，隔离窗口，620 与 430 点宽各七对，交替运行，首轮热身不计。数据见 [native-paired.json](native-paired.json)。首次正文出现的中位数为 406.3→413.7 ms、402.6→418.7 ms；实际图片就绪 526.5→511.8 ms、523.5→505.7 ms；等待延迟工作后采样 754.0→739.7 ms、749.5→736.8 ms。最终净活堆中位数分别减少 4.88 MB 和 1.18 MB，指标包含桥接及 AppKit 缓存并非累计分配量。可见控件从 23 到 25、视图从 65 到 67：两项增量都是当时实际可见的图片按钮，没有为其余图片常驻控件。首次正文轻微变慢，包含共享首屏构造，原始样本保留了其波动；图片和延迟布局完成没有同步退化。

```sh
python3 tests/TeXeed.Mac.Tests/ai_revision_history_picture_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge --geometry --preview-action
python3 tests/TeXeed.Mac.Tests/ai_answer_image_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge --measure-pairs 7 \
  --baseline-commit 97405bb2 --baseline-bridge /path/to/build172/TeXeed.Mac.Bridge \
  --baseline-already-supports-images
```
