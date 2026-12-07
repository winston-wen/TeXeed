# AI 回答中列表续行和引用互嵌

[原版坐标与剪贴板载荷](kuma.json)来自 KUMA 正式 WPF 0.6.20（`2235abb6`），192 DPI。对照使用同一[精确夹具](../../TeXeed.Mac.Tests/ai_reading_list_edges_native/fixture.json)，保留两处双尾 ASCII 空格；深浅主题，876／450 DIP，不发模型请求。坐标以回答内文档视图左上角为原点。

- 源码中缩进或未缩进、带或不带双尾空格的四种续行均在所属正文列换行，不画第二个标记，也不把语法空格呈现或复制出来。
- 母项的连续两段和进入子列表各留 10 DIP；子列表结束接下一同级母项为 0 DIP。引用里的列表继承引用正文列后再按列表缩进；列表里的引用色线从母项正文列起。退出位于列表项尾的引用时不额外加列表外的 14 DIP。
- 实测 26 行布局边缘、首字墨迹、基线和两条引用色线；五种实际复制载荷逐字对照。原生跑到了已解析的 SVG 公式，文件链接文字和公式基线差小于 0.065 DIP；KUMA 未测该文件链接的点击。原型保留 13 个段落锚点，打开旧缓存时补视觉换行而不改缓存原文。草稿和未知字段保持。

## 复测与历史成本

- `python3 tests/TeXeed.Mac.Tests/ai_reading_list_edges_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/ai-reading-list-edges --capture`；配对加 `--baseline b8922994 --baseline-bridge <构建 157 桥接程序>`。同目录 `verify_bridge.py` 核对位置投影和源数据。
- 生成原型后用 `node --test prototypes/ai-chat-v02/reading-list-edges-browser.test.cjs`。配对时设置 `TEXEED_LIST_BASELINE` 为带同版脚本、资源和字体的历史原型 `index.html`，`TEXEED_LIST_REPORT` 为输出路径。
- 同机七对交错样本，弃首对预热。AppKit 首次进入读区含真实公式出现及滚动调整；改宽含延迟工作。Chromium 151 稳定耗时包含两个动画帧。堆均是进程内净在用样本，不把桥接子进程计入原生。

| 指标 | 158 减 157 的配对中位 | 差值范围 |
| --- | ---: | ---: |
| AppKit 首次打开、滚动到公式并稳定 | +11.498 ms | −7.698 至 +44.782 |
| AppKit 三次改宽含延迟 | +3.325 ms | −7.347 至 +13.039 |
| AppKit 净在用堆 | +138,784 B | −244,512 至 +389,152 |
| AppKit 可见控件 | 0 | 0 |
| Chromium 首次同步／稳定 | +0.3／+0.4 ms | 两项均跨零 |
| Chromium 改宽同步／稳定 | 0.0／−0.1 ms | 两项均跨零 |
| Chromium 净在用堆 | +59,392 B | −1,438,198 至 +79,428 |
| Chromium 可见控件 | +1 | +1 |

原生只为识别出的列表段增加需隐藏的源位置，为内嵌引用保存其列表缩进；不添绘制视图。原型新增的一个可见控件是原版已有的文件链接，不是布局辅助控件。视觉续行、墨迹偏移、源位置映射需要 DOM 或缓存数据；解析树不保留，投影以会话轮次为弱键，不在改宽时重跑。各堆差的跨度不能作为布局对象的独立分配量。[原生](appkit.json) · [Chromium](chromium.json)。
