# 行内公式、代码与正文基线

KUMA Windows 0.6.39（300c159f）与 AppKit 使用 876 × 727 面板。原生探针为 [ai_cold_reader_native](../../TeXeed.Mac.Tests/ai_cold_reader_native/run.py)，使用与正式版一致的 IBM Plex Sans 与 Cascadia Mono。旧探针缺少后者时会回退到系统等宽字体，第 27 段公式左侧会从 245.46 变成 252.17。两版均用补齐字体的探针复测。

- `--mode mixed` 沿用[短文及点击顺序](../macos-ai-reader-mixed-20261214/)，相对阅读口测第 27、28 段全部字符及段尾的横坐标，第 27 至 31 段取首个正文字符的基线。WPF 读取 GetCharacterRect 和 GlyphRun，TextKit 读取行片段与字形位置。54 个横坐标最大差 0.0044 点以内。
- `--mode math-lines` 把前 199 段都换成上述第 27 段，末段为「阅读段落 200」。从阅读口顶部测全部基线。KUMA 两轮采样中前 198 次前进均为 38.123333 点，最后一次为 41.85 点。第 200 段基线由 7686.283667 调整为 7685.620333，Windows 为 7685.62。
- [KUMA](kuma.json) 的 long 列是段号与基线对，backgrounds 是代码底色左、上、宽、高。[306](306.json) 和 [307](307.json) 的 long 按段号顺序存储全部基线。
- [原生计量](metrics.json) 用 math-lines 加 `--measure 7 --baseline-executable <旧探针>`，旧版 8f12362c。预热后交错七对，列为从末尾回到开头的同步毫秒、含 850 毫秒等待的总毫秒、堆净变化字节、可见视图数与控件数。计时从首次加载后开始，不覆盖初次打开的排版成本。
- [浏览器计量](browser.json) 使用[相同的 34 组点击和指标](../macos-ai-reader-mixed-20261214/)。Chromium 中 14 px Cascadia Mono 的字框高 16 px，代码上下内边距分别为 5.90625、6.21875 px，保持基线，底色高度由 24.71875 增至 28.125。相对段顶的位置由 1.09375、4.8125 调至 −0.453125、3.265625，WPF 为 −0.4641、3.2625。[浏览器测试](../../../prototypes/ai-chat-v02/reading-mixed-browser.test.cjs)核对两处底色和所在段落的高度。
