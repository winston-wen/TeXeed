# 公式连续回源与视口边缘的轮次展开

KUMA 在 780 × 727 DIP 的原生窗口实测。Windows 0.6.28 从同一条超宽公式的本体和编号各开一次追问，回源后仍选中整条公式，键盘焦点留在主窗口。公式行顶对齐阅读视口中线，两枚追问链接按创建顺序排在公式下方。Windows 0.6.26 在阅读区右侧留白调整前分别测了两种折叠行位置，展开后的发送时间相对原行顶均为 59.247 DIP。 [KUMA 原生读数](kuma.json)

Mac 用真实项目窗口、独立会话标签和同一条 TeX 公式走两次回源。构建 192 的第二次回源有五对缺少横滚条，标签转换时一度为空的裁剪区会移除控件。构建 193 用文档视口统一决定公式和横滚条是否可见。七对均能继续横滚，原公式选区、主窗口焦点和公式编号位置保持稳定。公式视区的排版宽为 545.842 点，AppKit 报告的滚动内容区宽为 546 点。 [AppKit 公式样本](appkit-formula.json)

折叠回归在原生控件上双击，分别将第 3 轮折叠行置于视口顶部以上 10 点与以下 46 点。从 192 的提问文字首行改为 193 的完整轮次顶边后，保留了 8 点提问上边距。发送时间行框距视口顶分别从 41.25、97.25 点变为 49.25、105.25 点，基线分别为 70.143、126.143 点。两项坐标均与 KUMA 的相对位置相差 0.003 点。四次采样中的可见轮次和相邻折叠状态保持稳定。 [AppKit 折叠样本](appkit-fold.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_cross_branch_link_native/run.py \
  --bridge "$bridge" --baseline 85bb7367 --formula --output artifacts/macos/ai-formula-return
python3 tests/TeXeed.Mac.Tests/ai_fold_geometry_native/run.py \
  --baseline 85bb7367 --edge-open --output artifacts/macos/ai-fold-edge
node --test prototypes/ai-chat-v02/{draft-origin-formula,display-formula-resize,turn-fold}-browser.test.cjs
```

AppKit 在同一台 Mac 上对 192 和 193 各预热，之后交错七对。公式回源等待 250 ms，展开折叠行记录直到约 750 ms 后的图文状态。净在用堆也包含同一进程的布局缓存。第二次回源恢复一套横滚视图及滚动条，原有可见控件在两次交互中都按相同规则统计。

| 构建 193 减构建 192 的 AppKit 配对中位差 | 同步派发或首帧 | 含延迟布局 | 净在用堆 | 可见控件 |
| --- | ---: | ---: | ---: | ---: |
| 公式本体回源 | +0.083 ms | +9.059 ms | −19,760 B | 0 |
| 公式编号回源 | +0.248 ms | +0.381 ms | +48,000 B | +2 |
| 半露折叠行 | +0.194 ms | +3.418 ms | −22,592 B | 0 |
| 完整可见折叠行 | −0.351 ms | +2.144 ms | −5,328 B | 0 |

Chromium 同样以 780 × 727 视口运行七对。真实鼠标触发两次折叠展开及从公式本体、编号各回源一次，记录事件后两动画帧和可见控件。另进行七对回收前后采样，区分临时字形和 DOM 工作与保留下来的对象。 [Chromium 原始读数](chromium.json) · [回收后读数](chromium-retained.json)

Chromium 四种交互的两帧耗时配对中位差为 −0.1、−0.3、+0.1、+0.3 ms，可见控件数均无差值。公式本体回源第一次的两帧净堆增加约 70 KiB，回收后配对中位差为 −3,241 B。恢复公式选区只记录对象位置、TeX 和输入光标，按需创建一个原生范围，从公式回源时直接取公式行坐标。完整折叠行展开的回收后增量为 320 至 508 B。该操作复用现有轮次元素定位，并保留提问的布局边距，没有新增控件或计时器。
