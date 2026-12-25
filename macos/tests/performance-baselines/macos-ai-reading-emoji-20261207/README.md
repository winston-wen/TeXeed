# AI 阅读 emoji：原生文字与矢量路径

[KUMA 记录](../windows-ai-composer-2235abb6/reading-emoji.md)验证了正式版 `2235abb6` 同时使用彩色图集和单色系统字形。Mac 不复用图集：从未改动的 [Noto COLRv1 2.048](https://github.com/googlefonts/noto-emoji/releases/tag/v2.048) 按完整字素布局；无法找到时尝试 [Mozilla Twemoji 0.7.0 的矢量转换](../../../scripts/convert-twemoji-vector.py)，不回落到 Apple Color Emoji 的位图。引文本身使用 [单色预览字形](../../../scripts/convert-emoji-preview.py)，按文字前景着色；不把 Noto 轮廓称作 Segoe UI Emoji。所有转换只改字体表和名称，保留图形；预览字体还补了显式变体符的映射，防止浏览器跳到系统位图。字体文件、许可证和来源随源码交付。

| 资源 | SHA-256 |
| --- | --- |
| `Noto-COLRv1.ttf` | `94c6c870925aaafd3fdda338fc4b2e4dfb74260c9aefa87d4aa8a145a993a5a2` |
| `TeXeedTwemojiVector.ttf` | `332dfe8a27be8aafca086d204d41f6e74b70a18b29142f35475607d93f207b42` |
| `TeXeedEmojiPreview.ttf` | `33cd168ba9652c1e2dc9aa6806d3c8170a1d1f30766c2d5b7b6da13391b90cdc` |

## 验收

- [原生着色与 PDF](../../TeXeed.Mac.Tests/ai_reading_emoji_native/run.py)：真实 AppKit 文字绘制输出的 PDF 不含图像 XObject；检查 Noto 和仅有 Twemoji 两种资源场景、未收录字符的轮廓占位、Unicode 逐字保留、前景色及三种中轴。正文前缀以 18 点进位，可见 Noto 轮廓约 17.17 × 16.26，和 WPF 18 × 17.50 的图集像素边缘不同。引文样本高度 15.21、中轴 6.336 点，Noto 单色轮廓宽 16.23，未冒称等于 Windows 的 19.05。参见 [Noto 墨迹](noto-ink.json) 和 [Twemoji 墨迹](twemoji-ink.json)。
- [原生按键与视口](../../TeXeed.Mac.Tests/ai_revision_viewport_native/run.py)复测两条被保护追问、拆段、合段、撤销、显示行箭头、引用归属和保存。40 轮夹具第 44 段进入编辑时位移 0.125 点，保存与稳定后未再位移。
- [浏览器字形](../../../prototypes/ai-chat-v02/reading-fonts-browser.test.cjs)使用 Chromium 的实际字体绘制记录验证 file 和本地 HTTP 的彩色、单色及正文字形，并分别跑内联公式混排、引用复制及回源。图标前缀的原型资源为原版轮廓 SVG，不是 PNG。

## 对照性能

同一 510 点宽、160 段夹具，构建 115 `6f465358` 与候选交换次序，预热一对再记录七对。时间均为后减前的配对中位数。净堆不是累计分配。

- [AppKit](native-paired.json)：纯文字稳定后 −0.13 ms、+1,408 B；密集混排（每段六个 emoji）稳定后 +1.97 ms、+308,160 B，控件和字形数不变。[初步同时装载主／备字体的诊断](native-eager-diagnostic.json)为 +6.48 ms、+545,632 B；仅在需要时调入备用字体并跳过无 emoji 的普通文本后降低此额外开销。剩余增量包括首次装入轮廓和逐个字素的排版属性。
- [Chromium](browser-paired.json)：在 820 × 720 视口中，密集段落首次打开的同步 +0.10 ms、含等字体和两帧 +17.60 ms、净堆 +2,440 B；同页字体就绪后重新布局 −0.20 ms、两帧差 0、净堆 +12 B，阅读控件数不变。冷开等待包含首次解码本地字体，不会在每行重复。
