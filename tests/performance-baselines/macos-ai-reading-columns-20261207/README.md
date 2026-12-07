# AI 回答的自定义分栏

[KUMA 原版参考](kuma.json)来自正式 WPF 0.6.20（`2235abb6`），192 DPI；同一个离线合成项目，真实分隔线改宽、选择并用 Ctrl+C 复制，没有模型请求。按 MarkdownView 的宽判断是否分列：夹具在会话栏 651 DIP 时仍分列，650 DIP 时改为顺序段落。跨阈值清除选择，同侧改宽保持。整段按源文顺序复制；仅选两栏时，宽版保留末尾换行，窄版不追加。

[AppKit 复测](../../TeXeed.Mac.Tests/ai_reading_columns_native/run.py)在七种宽度状态核对首字基线、选区和复制；短夹具基线坐标与 KUMA 比对，而不是截图相似度。缩小源文容器不会改写已保存答案及草稿。窄版沿用 Markdown 源位置，宽版以同一 TextKit 文本容器容纳等宽列。`--edges` 另检查空列、窄版的直属段落、列内标题标记及嵌套；未作为基础 KUMA 夹具的逐点测量。配套[浏览器夹具](../../../prototypes/ai-chat-v02/reading-columns-browser.test.cjs)覆盖宽窄切换、折叠恢复和草稿保留。
