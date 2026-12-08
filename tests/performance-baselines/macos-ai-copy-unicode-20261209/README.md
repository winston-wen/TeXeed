# AI 阅读区的 Unicode 复制与练习表

Windows 0.6.29 的阅读区把复制所选和复制所在段落送入同一个 Unicode 文本投影。整表按单元格写入 LF，内嵌公式复制 TeX，练习控件写入其原文标记。右键焦点在输入框内时，文本编辑器处理选字和复制。Windows 本轮依据为 WPF 源码，另有先前 KUMA 对应表格右键和横轨的实测。 [WPF 剪贴板实现](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/src/TeXeed.App/Controls/MarkdownView.Clipboard.cs#L76) · [KUMA 表格指针记录](../macos-ai-table-context-20261208/)

Mac 普通阅读文字原先通过 NSTextView 的默认富文本复制。本次用唯一命名的 AppKit 剪贴板测试实际写入的类型与内容。构建 222 同时写入 RTF，构建 223 注册普通 UTF-8 文本和 AppKit 的 `NSStringPboardType` 兼容名称。没有选区时保留剪贴板内容。原生混排表另在前台 AppKit 窗口通过右键事件及同坐标的 Control 点击菜单回调，检查原来的公式、空格、已填写单行框和已勾选复选框。整表复制保留输入框两侧的字面和练习标记，追问仍用原 Markdown。 [混排表剪贴板与焦点](rich-appkit.json)

Apple M6、macOS 27.2.1。两版各预热两次，交错采七对，每次连续写同一选区 80 次。计入 AppKit 剪贴板写入后，每次耗时中位数 0.247 → 0.064 ms，配对中位差 −0.181 ms。每批末的净在用堆配对差 +400 B（+96 至 +720 B），包含 AppKit 写入和格式化的留存。两版均未创建可见控件。 [AppKit 配对样本](appkit-pairs.json)

分支原型的固定练习模板为每个表内字段声明相应 Markdown 标记。复制整表和单格共用单元格文字投影。旧样本的末格「约 （输出）」属于表格单元格正文。新样本复制「约 {{text:Bc}}（输出）」。在同一格填写过答案时，使用阅读菜单复制单格也输出标记和上下文字面。原型回归确认输入框自己的字词选区及重开后的两处草稿。

Chromium 151.0.7922.34，1,000 × 800，两对预热、七对交错，以构建 222 `72b6541c` 为对照。整表和单格的同步菜单派发中位差均为 0 ms，含两帧之后分别为 −0.6、−1.5 ms。两项合计的 V8 采样分配差中位数 +2,084 B，范围 −33,956 至 +10,668 B。每次可见的练习控件均为 10，菜单命令均为 5。序列化直接遍历单元格，按需在复制时读取控件的源标记。 [Chromium 配对样本](browser-pairs.json)

```sh
base="artifacts/ai-copy-b222"
mkdir -p "$base"
git archive 72b6541c src/TeXeed.Mac/Sources/TeXeedMac prototypes/ai-chat-v02 | tar -x -C "$base"
python3 tests/TeXeed.Mac.Tests/ai_clipboard_native/run.py \
  --before-sources "$base/src/TeXeed.Mac/Sources/TeXeedMac" --clipboard-types --samples 7
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --rich-table-copy --output artifacts/ai-copy-rich-table
node tests/performance-baselines/macos-ai-copy-unicode-20261209/measure-browser.cjs \
  "$base/prototypes/ai-chat-v02/branching.html" prototypes/ai-chat-v02/branching.html artifacts/ai-copy-browser.json
```
