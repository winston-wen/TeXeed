# PDF 滚动留边

在同一 520 × 640 视口加载 60 页 PDF 与版心文件。适合宽度时测量首末页边缘以及初始位置，然后定位第 20 页原始点 (100, 286)，设置 350%，验证滚动范围 (138, 21194) 与偏移 (69, 7013)。再将视口调整为 600 × 550，关闭和重新开启裁边，重开 PDF，并检查一页 PDF。Mac 与 Windows 测量使用相同的输入、倍率与源坐标。Windows 的原始滚动量采用 DIP，Mac 采用逻辑点。

Mac 基准为 c3e08b4。预热后将两版交错运行七对。记录 PDF 加载或操作开始至原生布局与视口检查完成的耗时、默认分配区净在用量和实际可见的原生控件。裁边和重开的异步准备纳入测量。另用原生裁边、缩放和中键自动滚动探针验证实际绘制、坐标及键鼠行为。

```sh
python3 tests/performance-fixtures/pdf-crop.py /绝对路径/夹具
python3 tests/TeXeed.Mac.Tests/pdf_context_native/run.py --gutters /绝对路径/夹具
```

基准源码使用 `--source-dir` 指定，并加入 `--before-gutters`。Mac PDF 裁边需要通过 `TEXEED_MAC_BRIDGE` 指定桥接进程。

[Mac 配对样本](native.json) · [Windows 原生预览读数](../macos-reader-autoscroll-20261205/windows-2235abb-matched-extent.json)
