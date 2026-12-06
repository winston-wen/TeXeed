# AI 阅读区行内代码底色

KUMA 实测 Windows 0.6.20 `2235abb6` 的阅读区用 14 DIP Cascadia Mono 2407.024 排普通代码与源码链接。两者沿用正文基线并共享 28.125 DIP 高、圆角半径 4 DIP 的底色。Mac 随应用打包同一字节的上游字体。字节核验见 [Windows 夹具记录](../macos-ai-composer-structure-20261206/windows-kuma.json)，许可见 [Cascadia Mono](../../../prototypes/ai-chat-v02/fonts/LICENSE-Cascadia.txt)。上游 ZIP 在 KUMA 和 Mac 均核对 SHA-256；Mac 从微软发行页取得副本，没有复制 Windows Terminal 安装目录。

Mac 的两侧各 4.365 点间距在文字流中独立占位。复制与来源位置略去该间距，指针只命中链接文字。在深色宽栏与浅色窄栏离屏实测绘图，覆盖代码、含下划线的文件链接、全角标点、相邻行内公式与跨行长路径。括号和标点保持普通样式，各行路径可点击。图片证据放在忽略的 `artifacts/`；读取、点击及复制没有改写草稿、源文件或会话。

两版探针使用相同的 Release 桥接、IBM Plex 包、窗口、混排夹具和两倍像素绘制。编译包含 Mac 源码（不含 `AppDelegate.swift`）与 [Probe.swift](../../../tests/TeXeed.Mac.Tests/ai_inline_code_ink_native/Probe.swift)；旧版加 `-D TEXEED_INLINE_BASELINE`，候选把 Cascadia Mono 放入探针包的 `Contents/Resources/Assets/Fonts`。用 `run.py` 传入桥接、探针和 `--capture`；`visual.py --verify` 检查候选像素；`pair.py` 以优化构建预热一对，再交错采七对。测量含一次首绘与八次重复绘制。

| 指标 | B108 中位数 | 109 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 同步打开 (ms) | 19.120 | 19.897 | +0.791 |
| 含公式排队和等待的稳定时间 (ms) | 765.499 | 764.981 | −3.778 |
| 首次 2× 绘制 (ms) | 2.236 | 2.769 | +0.490 |
| 后续绘制 (ms) | 0.712 | 0.753 | −0.031 |
| 进程净在用堆 (B) | 2,816,512 | 3,260,160 | +446,400 |
| 绘制阶段净在用堆 (B) | 77,008 | 93,120 | +16,112 |
| 可见控件 | 26 | 25 | −1 |

候选绘制只检查可见文字，不增常驻视图或计时器。同一候选可执行文件的独立对照只撤去包内 Cascadia Mono（使用系统等宽字体回退），随包字体增加约 308,208 B 的配对净堆，首次绘制配对差为 −0.080 ms。该对照把字体选择及其字形缓存和界面实现分开，较大部分增长来自首开匹配字体而非底色；不能将相互独立的两个配对中位数相减后当成精确分配。

[像素和基线数据](appkit-functional.json) · [构建配对数据](appkit-paired.json) · [同一实现的字体成本配对](font-cost-paired.json)
