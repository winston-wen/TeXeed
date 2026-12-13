# 会话查找框内的水平定位

Windows 0.6.39（KUMA，300c159f）在 380 × 727 和 860 × 727 DIP 深色面板中输入 13 组 0123456789 和一个「尾」。按 End，点击无匹配的下箭头，再按 Ctrl+F 全选。三个状态下水平偏移始终为 601.28 和 121.28。文字在 x=29 起、宽 260.72 和 740.72 的区域内裁切，屏幕首个可见字形分别是索引 92 和 18 的数字。按 Home 后偏移归零，点击上箭头后保持。所有状态的基线均为 y=54.837。End 光标矩形左缘为 x=287.22 和 767.22，宽 1，高 16.25。选区的未裁切宽度为 858。向 WPF 粘贴处理器传入包含 CRLF 的两行 abc 和 def，结果为选中的 abc。

[构建 282](282.json) 和 [构建 283](283.json) 分别记录 Mac 上深浅主题的同一组操作，键名按浅色、窄窗排列。typed、end、selectAll、home 依次包含编辑器矩形、裁切矩形、可见起点和宽度及 UTF-16 选区。焦点离开后另用 PDF 检查文字起点及基线。构建 282 输入后编辑器顶部从 42.5 移到 35.5，重新全选时返回开头，Home 保留全选。构建 283 的编辑器顶部始终为 42.5，偏移为 601.5 和 121.5，Home 清空选区并归零。Mac 使用私有 NSPasteboard 调用编辑器的粘贴处理器。未使用系统剪贴板，未捕捉闪烁光标的实际绘制帧。

[原生探针](../../TeXeed.Mac.Tests/ai_conversation_search_native/Probe.swift)分别以 Swift 5、-O -whole-module-optimization 编译 63ea65b0 和候选源码。将两个二进制放在同一目录的 baseline/probe 和 candidate/probe 下。使用同一份 283 发布桥接程序，从 tests/TeXeed.Mac.Tests/ai_conversation_search_native 运行下列命令。PROBES 和 BRIDGE 为绝对路径。

```sh
python3 glyphs.py "$PROBES/candidate/probe" "$BRIDGE" --baseline "$PROBES/baseline/probe" --pairs 7
python3 run.py --controls --baseline 63ea65b0 --reuse-binaries "$PROBES" --bridge "$BRIDGE" --pairs 7
```

[长查询样本](long.json)包含窄窗深色主题的输入、按键、失焦、重新打开、粘贴、六次矢量导出和七次 60 ms 等待。[40 轮样本](native.json)沿用[上一版场景](../macos-ai-search-20261213/README.md)。两组均预热一对后按相反次序交错测量七对。净在用堆反映操作前后差值，不统计累计分配。
