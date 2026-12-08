# AI 阅读区选区绘制

KUMA 使用 TeXeed 0.6.29 的实际 WPF 阅读区和隔离会话，按 192 DPI 记录深浅主题的原始画面。普通正文单行及跨行沿用同一 28.125 DIP 行框，选到行尾换行时在文本后绘制半字高亮框。提问、已发送引文和行内公式按自然行框高亮。行间公式高亮矩形覆盖缩进、公式、编号和溢出时的横轨与滑块，横向滚动只改变矩形内的公式内容。原回复菜单接收键盘焦点后，高亮仍在。移入答复时间菜单或转入主输入框后隐藏高亮，选区仍可恢复。 [KUMA 像素与几何读数](windows.json)

AppKit 沿用 TextKit 选区和复制，按 WPF 行框和公式行绘制矢量矩形。TeXeed 窗口用 sRGB 合成主题半透明色。超宽公式单独投影公式墨迹和滚动轨，选中时由同一层颜色覆盖两者。原型用阅读区颜色及同一行间公式边界，并在主输入框获得焦点时隐藏高亮。

Mac 探针用应用配套的 IBM Plex Sans、620 × 850 点窗口和同一桥接程序。普通部分覆盖正文、提问、引文、链接和三行选择。公式部分等待 SVG 就绪，再测行内、带编号的行间公式和超宽公式。超宽公式检查最左和中间位置。像素读取用 sRGB，容许每个颜色通道最多两级取整差。

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py
check=tests/TeXeed.Mac.Tests/ai_footer_context_native/check_paint.py
python3 "$probe" --bridge "$bridge" --selection-paint --before 111dcd36 --before-owned --pairs 7 --output artifacts/selection-paint-paired
python3 "$probe" --bridge "$bridge" --selection-paint --foreground --output artifacts/selection-paint-dark
python3 "$probe" --bridge "$bridge" --selection-paint --foreground --light --output artifacts/selection-paint-light
python3 "$check" --foreground artifacts/selection-paint-dark/footer-*/00-candidate
python3 "$check" --foreground --light artifacts/selection-paint-light/footer-*/00-candidate
```

前台探针在正文和轮尾菜单内投递鼠标移入事件，逐像素核对选区。主输入框获得焦点后逐像素核对原背景，再检查选区范围。性能测量单列设选区的同步时间，完整时间包含随后布局和画面绘制。PNG 编码在计时外。

Apple M6、macOS 27.2.1。构建 217（`111dcd36`）和 218 预热一对后交错采七对。各场景同步时间的配对中位差为 +0.003 至 +0.074 ms，含布局和绘制的差为 −0.179 至 +0.209 ms，净在用堆差为 −22,064 至 +4,160 B。超宽公式在可见时投影一层透明绘制视图，选中时覆盖公式及其滚动轨。两种横向位置的可见视图数各多一，其他场景相同。 [完整配对读数](appkit-paired.csv)

前台深色底由 `#2C2525` 变为 `#585E70`，浅色底由 `#FFFFFF` 变为 `#A9CBF2`，普通字形的代表性读数亦与 KUMA 相同。超宽公式选区为 485 × 42 点，在最左和中间位置同宽同高。三个公式资源逐个检查均为 SVG 路径。 [前台像素读数](foreground.json)
