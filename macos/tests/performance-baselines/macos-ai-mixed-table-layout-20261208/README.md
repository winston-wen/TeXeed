# 混合练习表的单元格与行高

[原生夹具](../../TeXeed.Mac.Tests/ai_reader_interactions_native/run.py)在一条回答中安排三张表，包含普通文字、实际 TeX 公式、文件链接、同轮公式链接和单行作答框。用同一夹具在 KUMA 的 Windows 0.6.23 `f00d9546` 和 Mac 构建 178 的 AppKit 窗口中复测。面板为 780 × 700，表格视区宽 645。坐标以表格内容左上角为原点，单位为 Windows DIP 或 AppKit 点。

| 表格 | KUMA 内容高 | Mac 内容高 | 横轨 |
| --- | ---: | ---: | --- |
| 第 1、3 张 | 107.496667 | 107.5 | 无 |
| 第 2 张 | 120.99 | 121 | 12 点 |

第二张表的链接格可用宽度为 195.046667，排完最后一个「接」需 195.048。KUMA 将最后一字排到下一行。其列宽宣告值增加 0.001 DIP 时仍折行，增加 0.002 DIP 时回到单行，恢复原宽后再次折行。Mac 以相同幅度改变此列的排版宽度，验证折行、行高和恢复。坐标断言容差为 0.02 点，覆盖每列宽度、表头及链接基线、TeX 图形边界和基线、作答框容器外框。输入框的内部文字和真实桌面指针另有各自的回归口径。 [KUMA 读数](kuma.json) · [AppKit 读数](native-geometry.json) · [WPF 文字单位](https://source.dot.net/presentationframework/MS/Internal/Text/TextDpi.cs.html)

原生交互复测覆盖四次普通选区、状态提示开合、搜索、链接、公式预览、可靠保存并提交答案和就地解锁。原型在 Chromium 测试链接折行临界宽度、作答框高度和表内横滚。Chromium 的亚像素单位不同，测试用其本身的字形宽度跨过临界点。

```sh
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge --mixed-geometry
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
  --bridge /path/to/TeXeed.Mac.Bridge
node --test prototypes/ai-chat-v02/form-viewport-browser.test.cjs
```

## 同机性能

Apple Silicon、macOS 27.2.1。构建 177 `334b8eb0` 与 178 共用同一桥接程序和预生成的 TeX SVG，预热一对后交错采七对。以构建 177 为同夹具基线。四次表内选字和状态提示开合各观察 12 个延迟布局时点。

| AppKit 指标 | 177 中位数 | 178 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 首次加载 | 308.74 ms | 308.68 ms | −0.06 ms |
| 四次选区同步耗时 | 3.76 ms | 3.85 ms | −0.084 ms |
| 含延迟布局的整段 | 2352.60 ms | 2356.16 ms | +10.86 ms |
| 净在用堆 | 6,169,152 B | 6,165,264 B | +1,584 B |
| 可见视图／控件 | 11／3 | 11／3 | 0／0 |

整段配对差范围为 −13.64 至 +16.50 ms，包含主动等待和系统调度。净堆配对范围为 −243,488 至 +84,336 B，包含 TextKit 与 AppKit 缓存。两版选字时相邻正文的最大漂移为 0 点，打开状态提示时为 0.0021 点以内。 [逐对原生样本](native-paired.json)

Chromium 在原型中选择同一表格内的字段并编辑，从 1000 × 800 收窄至 720 × 800。两对预热后交错采七对，配对中位差为同步派发 0 ms、两帧后 +0.30 ms、V8 采样分配 −4,716 B。七对均保留三个可见控件。V8 使用 4 KiB 采样间距并纳入已回收对象。 [逐对浏览器样本](browser-paired.json)
