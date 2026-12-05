# macOS 源码行号样本

Apple M6、macOS 27.2.1、Apple Swift 6.4.2，浅色与深色使用本机已安装的 Sarasa Mono SC。窗口离屏，几何验收使用 2× 的实际 AppKit 位图。桥接沿用同一个 Release 构建。验证包含空文档、输入 `123`、再输入两行并用向上键回到第二行、源码与 Markdown 原位切换、100 行栏宽、折行和更换字体。Windows TeXeed `2235abb` 用 200% 显示缩放和相同三行、折行夹具。

```sh
python3 tests/TeXeed.Mac.Tests/source_gutter_native/run.py \
  --bridge "$CANDIDATE_BRIDGE" --verify --measure 7 --baseline a867601
```

`geometry.jsonl` 记录当前版本的实际字形、文本基线和位图读数。换字验证使用 macOS 的 Menlo 24，Windows 使用 Consolas 24。`native.json` 记录七对独立 Swift 测试进程，首对预热后交错执行。已有空文档装入相同的 120 行中英文混合源码，然后将窗口由 800×650 调至 310×470 点，强制完成全篇 TextKit 排版。同步时间涵盖载入和调整宽度，稳定时间还计入 110 ms 的等待和一次行号截图。净堆取 AppKit 进程的 `malloc_zone_statistics.size_in_use` 差值。

`layout-diagnostic.json` 使用保留选区触发行号重画、且为所有源字体写入段落样式的中间候选。四个版本共用同一测量函数，预热后循环更换执行顺序，共七组。`naturalSarasa` 仅去掉设置 `minimumLineHeight` 的单行代码，仍使用 Sarasa 15。`system14` 将默认字体切回 14 点系统等宽，保留新的栏宽、绘制、段落属性和编辑区边距。自然行距的试验用于分辨固定行高的布局开销。14 点试验也会改变正文宽度及折行，不能单独量出字形加载成本。最终版只对 Sarasa 设置自定义段落高度，移动选区时不重画行号。
