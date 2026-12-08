# AI 阅读区普通表格

KUMA 在 Windows 0.6.29 `0717344` 的原生 WPF 主窗口打开同一份 [Markdown](../../TeXeed.Mac.Tests/ai_ordinary_table_native/fixture.md)，使用隔离桌面、192 DPI 和深浅主题，未发出模型请求。分栏依次为 876、450、876 DIP。Windows 0.6.27 去掉了阅读区与历史容器合计 22 DIP 的右边距，因此两个分栏的表格裁剪宽从 741、315 增至 763、337 DIP。有横向溢出的表，最大偏移减少 22 DIP。竖轨仍占 14 DIP，溢出时显示滑块。 [0.6.29 KUMA 读数](kuma.json) · [0.6.20 KUMA 读数](../macos-ai-ordinary-table-20261207/kuma.json) · [外层阅读区的两处边距](../macos-ai-reader-edge-20261208/)

两张表的表前和表后间距分别为 11、19.727 DIP。AppKit 将普通表格的段前留白减 1 点，段后加 1 点。两种主题实测为 10.998、19.727 点。Chromium 原型为 10.988、19.722 CSS 像素。窄栏表 A 的末列宽 360，滚到右端时末格的「短」字裁切。表 B 两档滚到右端后均看清「末格」。表内基线、字号和主题色沿用 0.6.20 的单元格参照。 [AppKit 和 Chromium 读数](geometry.json)

普通格留白和空单元格的点击都会让表格取得焦点，选区为空，Tab 到本轮答复时间。空单元格用独立的 [短会话夹具](../../TeXeed.Mac.Tests/ai_ordinary_table_native/empty-cell.md) 复测，点击在第二列单元格中线、距右缘 4.5 点。876 与 450 宽时，AppKit 的点按位置和 KUMA 相差至多 0.005 点。两端及原型都保留 14 点竖轨，短会话没有显示滑块。 [空格焦点和坐标](appkit-empty-cell.json)

系数数组表的原生右键专项使用 332 点的内裁剪口，固定滚动距离与 KUMA 0.6.23 已测的命令一致。阅读区扩宽后，用 445 点的外分栏得到相同的内裁剪口。普通表格专项使用当前基准核对裁剪口和竖轨坐标。 [KUMA 横轨命令](../macos-ai-table-context-20261208/kuma.json)

## 复测

```sh
python3 prototypes/ai-chat-v02/build.py
python3 tests/TeXeed.Mac.Tests/ai_ordinary_table_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --output artifacts/macos/ordinary-tables --baseline 8e684d53 --pairs 7
node --test prototypes/ai-chat-v02/ordinary-answer-table-browser.test.cjs
```

比较构建 152 或 223 的原型时，先用 `git archive` 提取该构建的整个原型目录，再用 `TEXEED_ORDINARY_TABLE_BASELINE` 指向提取出的 `index.html`，用 `TEXEED_ORDINARY_TABLE_REPORT` 指定样本路径。AppKit 将 `--baseline` 改为 `0067d4d9` 可在相同夹具下复测构建 152。构建 152 按当时阅读区宽度运行。两次比较均丢弃一对预热，随后交错七对。AppKit 使用同一 Mac、macOS 27.2.1、同一桥接和密封会话，改宽计入三次延迟布局。浏览器为 Playwright Chromium 151，布局稳定计入两帧。净在用堆包含布局缓存与探针采样。 [各对样本](performance.json)

| 指标 | 224 减 223 | 224 减 152 |
| --- | ---: | ---: |
| AppKit 冷开到阅读可用 | −5.861 ms | −8.008 ms |
| AppKit 三次改宽含延迟布局 | +4.502 ms | −1.195 ms |
| AppKit 窄栏 Tab／表 B 横滚派发 | −0.010／−0.004 ms | +0.046／−0.012 ms |
| AppKit 净在用堆 | −13,280 B | −949,552 B |
| AppKit 可见控件 | 22 → 22 | 22 → 22 |
| Chromium 首次布局同步／稳定 | +0.600／+1.400 ms | +8.700／+8.800 ms |
| Chromium 改宽同步／稳定 | 0／−2.300 ms | +0.600／−0.100 ms |
| Chromium 净在用堆 | +4,752 B | +44,804 B |
| Chromium 阅读区可见控件 | 3 → 3 | 3 → 3 |

时间和净在用堆取成对差值的中位数。与 223 相比，耗时和净堆差值范围均跨零。与 152 相比，Chromium 首次布局的七对差值均为正。以相同数据写入到两帧结束为区间，另取 Chromium CDP 的 `RecalcStyleDuration`，152、223、224 分别为 0.615、6.285、6.396 ms，区间内净增 DOM 节点数中位分别为 294、344、344。三版的布局次数均为 14，布局耗时中位 0.60–0.66 ms。较旧构建的差距主要落在样式计算，已出现在本次段距调整之前。该采样未把差距进一步归因到单条选择器。 [CDP 读数](performance.json)
