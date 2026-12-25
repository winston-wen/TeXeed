# KUMA：阅读区 emoji 的实际绘制

Windows 11 Pro 26H2、192 DPI，TeXeed 0.6.20 `2235abb6fdc1bee8175420078b3f5ffaff6cbe6a` 正式 DLL，核对 SHA-256 `0E69ECEACAA4BFA3E95C4546A4EBFE92BA34F3C5E77A18E04569B02CD13C63B1`。在独立 Win32 桌面使用合成会话，测 820 和 345 DIP、深浅色，模型请求为零。

| 位置 | 实际视觉路径 | 几何及配色 |
| --- | --- | --- |
| 回答正文 | `MarkdownView → InlineUIContainer → Image → CroppedBitmap` | 18 × 18 DIP 的 Noto Emoji 2.048 图块；深浅同原色。宽窗正文两种气泡可见中轴位于文字基线上方 2.94 DIP，窄窗为 3.80 DIP。 |
| 追问和同会话链接 | `InlineUIContainer → Button → EmojiTextBlock → InlineUIContainer → Image` | 前缀 `1F5E8 FE0F` 的同一 Noto 图块；同会话前缀中轴在来源基线上方 6.78 DIP，距来源字形中轴约 0.25 DIP。按钮内无额外留白，左右各留 3 DIP，标题／轮次文字使用深 `#C9798C`、浅 `#0969DA`。 |
| 分支原文／已发送引文 | `MarkdownView` 的 `Run`（已发送引文外包 `Hyperlink`），由 Segoe UI Emoji 生成 `GlyphRunDrawing` | 不是 Noto 图块。18 DIP 字号，气泡可见框约 19.05 × 15.21 DIP，中轴在同一基线上方约 6.34 DIP；跟随前景色（原文深 `#FFF1F3`，已发送引文深 `#F9CC6C`，浅色各按主题取色）。 |
| 待发送引用中「查看上下文」 | `TextBlock → GlyphRunDrawing`，同一 Segoe UI Emoji | 13 DIP 字号，可见框约 13.76 × 10.99 DIP，中轴在基线上方 4.58 DIP；深色实绘随文字前景。 |

发布索引 4,809 个序列全部选第 0 页（Noto）；第 1 页的 Twemoji 资源存在但无索引项。Noto `1F4AC` 对应 28,34；`1F5E8 FE0F`（包括无变体符别名）对应 32,38；采样也涵盖 `1F600`、`1F469 1F3FD 200D 1F4BB`、旗组及文本／emoji 变体。`00A9 FE0E` 实际用 IBM Plex Sans，`00A9 FE0F` 才走 Noto 图块。Mac 使用同版本的矢量 Noto，不复制图集。

实际点击验证同会话跳轮、跨会话打开及返回原文。前缀图片自身不命中，父按钮包含前缀和标题。窄窗里的跨会话长标题排成 4 行；宽窗为一行。正式复制处理实际生成的原生 `CF_UNICODETEXT` 保留正文 Unicode、ZWJ／肤色／变体符与公式，不复制自动插入的链接标题。独立剪贴板工作站建立被 Windows 拒绝，测试在写入系统剪贴板前截止，未声称跨应用粘贴实测。

原始控件、像素、字体及复制日志位于 KUMA 忽略目录 `artifacts/windows-mac-ai-emoji-20261207/` 的 `report-capture/emoji.json` 和 `windows-emoji-report.md`。这里记录实际显示，未依赖资源目录是否存在来推定。
