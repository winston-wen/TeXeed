# AI 会话的菜单键

KUMA Windows 0.6.29 `07173444` 的真实 WPF 主窗口对照了菜单键和两种 Shift+F10 消息。`Key=Apps` 无修饰，首次打开菜单时捕获当前段。右击甲段后把光标移到乙段，键盘菜单复制乙段。进入表格后，同一命令复制当前单元格。选中三个字时，「复制所选」启用并只复制选中的三个字。空选区时「复制所选」禁用，整理、AI 改稿及编辑历史可用。正文与表格的焦点分别由外层和嵌套的 MarkdownView 持有，阅读偏移一直为 519.65 DIP。测试从真实复制命令取得载荷，取消了系统剪贴板写入。

隔离窗口收到 `Key=System, SystemKey=F10, Modifiers=Shift` 时会打开菜单，段落目标沿用原值。收到 `Key=F10, Modifiers=Shift` 时会更新段落目标，菜单未打开。两类投递都保留可见文字位置。前台物理键盘会选择哪条 Windows 路径仍待验证。原始记录位于 KUMA 的 `artifacts/ai-answer-context-keys-0629-kuma-20261209/`，分别见 `apps-main-window`、`shift-system-main-window` 和 `shift-normal-native-caret-main-window`。

构建 235 `e411cd2a` 的 AI 阅读菜单接收 Shift+F10。构建 236 同时接收 macOS SDK 的 `kVK_ContextualMenu`，从现有焦点走同一菜单入口。AppKit 探针用真实菜单控件读取命令状态，并通过复制命令传入的参数核对甲乙两段和表格单元格。探针不写系统剪贴板。Mac 的 Shift+F10 仍按当前光标取段。原型用浏览器的 `ContextMenu` 键回放段落和表格，并核对实际复制载荷。

Apple M6、macOS 27.2.1，同一 AppKit 970 × 900 点窗口、桥接器和短答复夹具。预热一对后交错测七对。菜单键在新构建首次打开正文菜单的相对派发中位差为 +2.393 ms，含关闭和 75 ms 延迟的配对中位差为 +2.819 ms。首次菜单显示时的净在用堆配对中位差为 +732,336 B，关闭稳定后为 +675,072 B。后续正文及表格菜单的派发配对中位差为 +0.434 至 +1.063 ms，菜单显示时净在用堆多 +73,232 至 +80,624 B。这些比较包含旧版菜单键不绘制菜单、新版首次创建并在后续复用辅助窗及其控件的差异。主界面可见视图中位数均为 66。新版的答复菜单为八项，主输入框为三项。 [菜单键配对样本](appkit.json)

用 Shift+F10 在两版重放相同的六次开合，两版都实际绘制菜单。首次正文开启时的配对净堆差中位数为 0 B，关闭稳定后为 −288 B。后续各场景的净堆差范围均跨过零。表格光标场景的派发和稳定配对中位差分别为 +0.110 和 +1.577 ms，稳定阶段的范围为 +0.043 至 +3.596 ms。主输入框添加菜单和既往轮次段落整理也验证了菜单键、Esc 及焦点回交。 [Shift+F10 对照](shift-control.json) · [添加菜单与整理回归](appkit-actions.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py --bridge "$bridge" --output artifacts/ai-menu-keys --menu-key --before e411cd2a --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py --bridge "$bridge" --output artifacts/ai-menu-keys --shift-control --before e411cd2a --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_context_native/run.py --bridge "$bridge" --output artifacts/ai-menu-keys --menu-key --keyboard-actions
node --test prototypes/ai-chat-v02/{answer-menu,context-parity}-browser.test.cjs
```
