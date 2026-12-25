# macOS 源码当前行底色样本

Apple M6、macOS 27.2.1、Apple Swift 6.4.2，离屏 AppKit 窗口使用同一个 Release 桥接及本机更纱黑体 SC。Windows TeXeed 0.6.20 的 `2235abb` 使用相同的三行 CRLF 和折行夹具。Windows 用 200% 显示缩放，Mac 从 2× 位图量取底色，不同平台的位图边缘以各自的逻辑像素计量。

```sh
python3 tests/TeXeed.Mac.Tests/source_gutter_native/run.py \
  --bridge "$CANDIDATE_BRIDGE" --highlight --measure 7 --baseline 4501f1b
```

`geometry.jsonl` 记录 AppKit 在深浅主题、真实查找框取得焦点、折行、文档末尾空行和自定义 Menlo 24 字体下的实际底色矩形。Windows `windows-wrap.json` 记录 WPF 原生折行和底色位置。两端正文宽均为 251.08 个逻辑单位。

`native.json` 含七组独立进程，首组预热后交替运行。三个版本分别为 `4501f1b`、带当前行底色的候选、以及基线额外让 AppKit 重画两个逻辑行所在区域的测量对照。每个进程在同一个 13 视觉行夹具中做两轮操作，每轮在第一和第二逻辑行之间切换 40 个来回并要求窗口处理重画。每轮同步阶段后等待 90 ms，净堆统计包含延迟绘制的 AppKit 原生在用字节变化。
