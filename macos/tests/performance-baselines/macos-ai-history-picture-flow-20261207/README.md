# 编辑历史里的图片行

Windows 正式版 0.6.23 在 KUMA 以同轮三版合成项目测试。[共同夹具](../../performance-fixtures/ai-revision-history-pictures/versions.json) 使用 96 × 48／64／80 的实际项目文件。另测增加两段文字、720／420 DIP 两种外框宽度、深浅主题、矮窗滚到底再换版。见 [本次 KUMA 坐标及原始产物索引](kuma-0623.json)。

图片仍是可聚焦的文件预览入口。不用图片高度抬升一行：占位行高 28.125，图像以此行基线向上绘制，覆盖此前经过的文字；裁切由阅读视口负责。绘制宽高按图片的自然 DIP 与可用宽度向下缩放，打开原图用未裁切资产。两段额外文字使基线和图片一起下移 76.25 点。此改动只用于整轮「编辑历史」正文；旧锚点「批注时的原文」继续只显示替代文字。

Mac 分开记录占位行框、实际装入视口的图片控件以及 AppKit 离屏画出的像素范围，不以 attachment 的测量框代替画面。探针保留三版解码颜色、文件尺寸、迟到图片、重开保存数据和草稿的验证；锚点及图片文件本身未被改写。

```bash
scripts/build-macos.sh
python3 tests/TeXeed.Mac.Tests/ai_revision_history_picture_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --output artifacts/macos/history-picture-flow --geometry --preview-action --before 3add758e --pairs 7
node prototypes/ai-chat-v02/revision-history-image-browser.test.cjs
```

[Mac 实际绘制与控件框](geometry.json) · [七对开窗／换版样本](native-paired.json)。默认卷轴内容宽 641 点，矮窗出现滚动条时宽 627 点；Mac 视口高度按 AppKit 取整（459／69，KUMA 459.21／69.21）。Mac 图像下边 60.30，增加两段文字后为 136.55；原图 192 DPI 的补充夹具仍以完整 96 × 80 像素打开，阅读中显示 48 × 40 点。Mac 的原生按钮通过 AppKit 动作打开原图并关窗，本轮未比较两台机器的物理鼠标事件。普通回答在 WPF 由各轮内层 MarkdownView 裁切，不在本次 Mac 发布范围内。
