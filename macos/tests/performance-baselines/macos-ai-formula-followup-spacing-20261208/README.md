# 行间公式下方的追问链接

KUMA 在 Windows 0.6.29 的 780 × 727 DIP 原生主窗口测量 23 轮固定对话。第 12 轮是 25 项宽公式。先测无链接，再分别从公式本体和编号开追问并回源。公式行高 41.470 DIP。链接按钮顶边紧贴行底，实际高度 23.400 DIP，每枚按钮左右各留 3 DIP。第二枚与第一枚并排。回源完成后再等 750 ms 取得相同坐标。 [KUMA 读数](kuma.json) · [对话夹具](../../performance-fixtures/ai-formula-followup-spacing.json)

Mac 构建 194 以每行实际按钮高度排链接，按标题前进宽度计入末尾空格。普通段落与公式使用 10 点段间距。相对公式行底，前后两次打开追问后的下一段基线均为 55.577 点，无追问为 32.177 点，与 KUMA 的差小于 0.001 点。首字实际字形轮廓的上缘为 17.363／40.763／40.763 点。Mac 按钮宽 153.540 点，KUMA 为 153.533 DIP。探针核对按钮右缘内侧的悬停和外侧空白的命中，并在两次回源后检查原公式选区、项目窗口焦点和独立横滚。

Chromium 走相同的追问和返回路径。功能测试另外切到 400 px 验证两枚链接在两行按创建顺序排列，正文随第二行下移 23.4 px，再恢复原宽。短公式的原生回归在 876 和 520 点、深浅主题下检查待渲染与渲染完成两种状态。段落基线和矢量绘制均纳入断言。 [Chromium 坐标](chromium-geometry.json) · [短公式和矢量数据](appkit-short.json)

构建 193 和 194 用同一份对话、LaTeX 渲染器及工作区路径交错七对，单独热身。下表给出 194 减 193 的配对中位差。原生的稳定点在返回后等待至少 250 ms，V8 以 4 KiB 间隔采样到返回后两帧。 [AppKit 样本](appkit.json) · [Chromium 样本](chromium.json)

| 回源入口 | AppKit 同步 | AppKit 含布局 | AppKit 净在用堆 | Chromium 两帧 | V8 采样量 | 可见控件 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 公式本体 | +0.033 ms | +2.536 ms | +48,784 B | +0.1 ms | −13,080 B | 0 |
| 公式编号 | +0.088 ms | +0.759 ms | +15,376 B | +0.3 ms | −53,504 B | 0 |

AppKit 净在用堆在两版各出现相隔约 0.65 MiB 的两组样本。第一处配对差范围 −2,960 至 +685,392 B，第二处 −672,944 至 +715,200 B。净在用堆包含同一进程的布局和公式缓存，尚未拆分各项成本。原生链接复用 TextKit 附件和悬停绘制，公式链接行添加一份行样式。两版的按钮、滚动视图和可见控件数相同。Chromium 两处采样差范围均跨零。

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_cross_branch_link_native/run.py \
  --bridge "$bridge" --formula --baseline 72ad304b --output artifacts/macos/formula-followup
python3 tests/TeXeed.Mac.Tests/ai_formula_placeholder_native/run.py --bridge "$bridge"
node --test prototypes/ai-chat-v02/{draft-origin-formula,display-formula-row,cross-branch-link}-browser.test.cjs

mkdir -p artifacts/macos/formula-followup-before
git archive 72ad304b prototypes/ai-chat-v02 | tar -x -C artifacts/macos/formula-followup-before
node prototypes/ai-chat-v02/formula-followup-performance.cjs \
  artifacts/macos/formula-followup-before/prototypes/ai-chat-v02/index.html \
  artifacts/macos/formula-followup/browser.json
```
