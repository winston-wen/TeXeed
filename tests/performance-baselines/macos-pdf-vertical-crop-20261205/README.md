# PDF 裁边与纵向空白

Windows 原版为 0.6.20（2235abb）。Mac 的历史对照为构建 24（1f6d62e）。Mac 测试使用 Apple M6 和 macOS 27.2.1，Mac 和 Hyper-V 使用 520 × 640 的 PDF 视口。PDF 嵌入三个可辨认的色块，可自动确认实际画面中的正文和页脚。

- [共用夹具生成器](../../performance-fixtures/pdf-crop.py)
- [Mac 原生交互及画面复测](../../TeXeed.Mac.Tests/pdf_context_native/run.py)，用 --vertical-crop 传入生成目录，并用 TEXEED_MAC_BRIDGE 指定该构建的核心
- [Mac 对照采样脚本](compare.py)，交错运行仅裁边旧版、仅裁边新版及压缩新版
- [Mac 逐次样本](native.json) · [Mac 实际页面读数](geometry.json) · [Windows 原版页面读数](windows-2235abb.json)

第 20 页标记的源坐标从 PDF 左上角起为 (100, 286)。Mac 的 PDFKit 点从左下角起，对应该页的 (100, 14)。页面形状和预期页进入视口后结束性能测量。两个平台的计时取样边界不同，性能配对比较同一台 Mac 上的构建。

| 共用输入 | SHA-256 |
|---|---|
| 60 页源 PDF | 58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337 |
| 60 页版心 | ccdbfcb8a9c083e25a25e02e9ac8437523986aa6a348044cd6c8470ecbf8cd46 |
| 单页内含一个空心矢量路径 | f57954d7d152011a55e57df27164b5ab610868daece7233839d87f791d843226 |
