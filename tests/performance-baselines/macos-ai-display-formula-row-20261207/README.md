# 行间公式的占位字形、行框及冷重开校正

macOS 0.6.21 构建 145；与 [KUMA 原版](kuma.json)进行对照。Windows 行间公式分为整行、左侧公式容器、公式控件与右端编号。原生文字引擎保持源码关联、选择和复制；公式和标号不以层叠的图片或额外按钮替代。布局中的矢量绘制不随栅格或屏幕缩放损失轮廓。

以编号的 `z=a+b` 为夹具，在 876／520 DIP、深浅主题，实际框以正文起点为横轴。下列量的 Windows 与 Mac 差小于 0.08 DIP：

| 观测 | 等待 LaTeX | SVG 完成 |
| --- | ---: | ---: |
| 公式实际宽 × 高（不含外层） | 19.060 × 23.077 | 85.262 × 18.100 |
| 公式局部基线 | 17.560 | 15.375 |
| 整行高（公式框加上、下各 6） | 35.077 | 30.100 |
| 公式相对整行顶边的基线 | 23.560 | 21.375 |
| 13 DIP Times New Roman 编号相对行顶的基线 | 21.923 | 19.435 |
| 前一段基线 − 公式行顶 | −15.95 | −15.95 |
| 后一段基线 − 公式行底 | +32.175 | +32.175 |

公式向内缩四个 18 DIP 正文字宽；编号的右端仍在原阅读栏的公式辅助线上。编号独立在本身的 14.95 DIP 行盒内居中，盒内基线 11.86 DIP；不再随公式自己的基线。浅色编号 `#656D76`，深色 `#C3B7B8`，与公式预览编号共用阅读灰色。较宽公式在内部横滚；横向滚动不改变相邻文字、右端编号或阅读位置。[宽公式命中、滚动、复制和宽度探针](wide.json)

- WPF 的占位 `⋯` 请求 Consolas，但实绘字形经回退取自 Segoe UI Symbol，记录 glyph 890、font 文件摘要及实际墨线。匹配字面来自 KUMA，经私有连接传入 Mac，仅随当前用户本地使用。AppKit 直接从该文件构造字体描述符和矢量字形，不全局注册、不随应用分发；没有该文件时，等位的三圆矢量保持布局。实际错误仍提供原 TeX 文本，不显示永远等待的占位。
- 示范冷开：轮顶下 16 DIP 恢复，窗口尚未执行新手势；LaTeX 就绪后行高实测降低 4.976683 DIP。补偿量由实际重排和视口中部文字算出，下方同一段落在屏幕上的位置不变。构建 143 的保存格式不变，没有加入固定滚动差。
- 原型使用 72 DIP 前内缩、各 6 DIP 容器上下留白、10 DIP 相邻段距和独立居中的衬线编号。Chromium 的数学预览即时排版，不把 AppKit 的异步占位画成假的网络等待。在两档栏宽检查递归内边距、左右定位、纯文本草稿和预览编号颜色。

## 同机数据

Apple M6、macOS 27.2.1。构建 144 与 145 在同一窗口、夹具和 TeX 渲染器下七对交错；含一个额外热身。冷开到占位可见、到 SVG 排版完成分别采样，进程净堆不等于累计分配。[原生前后与两档主题样本](native.json)

| 指标的配对差中位数 | 占位可见 | SVG 完成 |
| --- | ---: | ---: |
| 冷开到实际画面 | −1.251 ms | +0.550 ms |
| 净在用堆 | −33,936 B | +1,872 B |
| 可见控件 | 0 | 0 |

同字号和颜色的占位共用按需生成的至多八份矢量表面；普通行只使用附件，不额外挂视图，溢出行复用原有滚动体。带第二层垫边图像的初版曾测得 SVG 就绪净堆 +8,400 B；正式版由一个矢量绘制面同时处理图形和留白。PDF 检查确认待排版的省略号、完成的公式及滚动公式均有路径且没有位图图像。[绘制证据](vector.json)Chromium 159.0.8154.6 的 18 行公式缩栏测试七对同步约 0、含后续两帧 +5.700 ms（−8.8～+6.7）、CPU +0.154 ms、V8 采样差 −5,232 B；新行框使同屏少一个公式行。[原型测量](browser.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_formula_placeholder_native/run.py --bridge "$bridge" --baseline f785ee26 --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_display_formula_native/run.py --bridge "$bridge" --wide
python3 tests/TeXeed.Mac.Tests/ai_formula_vector_native/run.py --bridge "$bridge"
node --test prototypes/ai-chat-v02/{display-formula-row,equation-reference,inline-math-wrap,reading-reopen,revision-history-equation}-browser.test.cjs

mkdir -p artifacts/display-before
git archive f785ee26 prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts | tar -x -C artifacts/display-before
node prototypes/ai-chat-v02/display-formula-row-performance.cjs \
  artifacts/display-before/prototypes/ai-chat-v02/index.html artifacts/display-browser.json
```
