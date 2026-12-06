# macOS AI 公式矢量绘制

范围为 AI 公式，不包括 PDF 阅读器中的外部 PDF 内容、项目原图和应用图标。《公式与表格》说明见 [macOS](../../../docs/macos.md#公式与表格)。

Mac 基准是构建 106（`e753bfbf`），候选使用主题色填充已校验的 SVG 路径。Windows 原版 `2235abb` 的 `ChatSvg.Read` 将 dvisvgm 路径转成 WPF Geometry，`ChatFormula.OnRender` 用主题前景色绘制。此处 Windows 是实现来源对照，不是本夹具的 Windows 窗口实测。

同一发布桥读取本机 TeX Live 2026 生成的有界分式和 30 项长加法式。实测使用 Apple Silicon、macOS 27.2.1（26B7131）、2× AppKit 离屏窗口、不切换前台。两版执行相同的 TextKit 1 阅读视图、横滚长式和引用预览所用的 NSImageView。先进行原生 2× 绘制，再录制矢量 PDF，并由独立的 Poppler 重放四倍和八倍墨迹。旧版的末尾着色矩形会覆盖公式；候选保留了可见字形，内嵌图片和 PDF 图片对象数均为零。公式几何、分片和长式水平滚动位置不变。换色再恢复时，使用原主题的重放像素完全相同。结构和像素计数见 `vector-proof.json`。

同场景性能以进程交替顺序测量：历史样本的两臂复用同一 SVG 响应，SHA-256 `1e203bd6c16b370e3b09568a6b8b63c03655e24a0199199cfed19a39c20afab8`。预热 24 次并等待 35 ms，每进程每场景采七次；包含两轮 AppKit 主队列布局。使用 `malloc_zone_statistics` 默认区的活跃堆变化，不是累计分配，也不包含桥进程。每臂可见原生子视图 9 个。

| 操作 | B106 含布局中位 | 候选含布局中位 | 七组配对中位差 | 活跃堆变化差 |
|---|---:|---:|---:|---:|
| 3 片行内公式 | 0.207 ms | 0.638 ms | +0.416 ms | 0 B |
| 长公式视口横滚 | 0.227 ms | 0.164 ms | −0.022 ms | 0 B |
| 公式引用预览视图 | 0.177 ms | 0.064 ms | −0.092 ms | 0 B |

初始分片绘制有一次性缓冲增长。五组独立的 60 帧对照中，候选前若干帧的单次活跃堆增量约 86 KB，第 10 帧左右不再按此幅度增加。60 帧及 250 ms 等待后，基准和候选分别保留 18,832 B / 608,464 B 的活跃堆中位增量。充分预热后每次绘制不存在稳定额外分配。原始采样保存在 `appkit-warm-samples.jsonl` 和 `appkit-initial-and-idle-samples.jsonl`，各有独立汇总。

从仓库根目录复测。需要已构建的 Mac 桥、TeX Live（如不在 PATH，传 `--tex-bin`）以及 Poppler 的 `pdftoppm`。录制 PDF、重放图及日志只写入 `artifacts/`。

```sh
python3 tests/TeXeed.Mac.Tests/ai_formula_vector_native/run.py \
  --baseline-ref e753bfbf --pairs 7 --retention-pairs 5
```

省略基准及性能参数时，只验证当前版的真实矢量和主题色。重新运行时，生成的 SVG 内部标识和空白可能不同。同一运行的两臂仍复用同一响应。
