# 右键菜单接收焦点前的按键

KUMA 的 Windows 0.6.29 正式主窗口在隔离桌面重放正文、表格、主输入框和答复时间的右键操作。交互会话锁定，按键投递给当时持有焦点的 HWND。20 个用例的首键都由主窗口接收，菜单保持打开且没有菜单项高亮。正文和表格的选区范围保留。Tab 和 Shift+Tab 沿用原控件的遍历，主输入框的两个 Tab 方向都用制表符替换选区，Enter 用换行替换。指针移进启用项后的焦点交接沿用原先的行为。

AppKit 构建 246 的本机前台夹具中，菜单接收首次 Down、Tab 和 Shift+Tab，首次 Esc 关闭菜单。构建 247 对右键打开的普通菜单保留原控件的按键路径。指针进入可用项后，菜单取得键盘焦点。Esc 从菜单退出时，焦点回到移入菜单前的实际控件。浏览器原型用同样的来源、实际右键和按键复测。

同一 Apple M6、macOS 27.2.1 和桥接器上预热一对，再交错测七对。正文 Down、表格 Shift+Tab、主输入框 Tab、页脚 Esc 的同步派发配对中位差分别为 +0.138、+0.330、+3.455 和 −0.021 ms。包含 70 ms 观察后的差分别为 +0.065、−0.401、+3.382 和 −1.038 ms。菜单项数相同。主输入框 Tab 的净在用堆配对中位差 +24,800 B，包含插入制表符、更新选区和重新排版。 [原生配对样本](appkit.csv)

Windows 主批次完成 20 个首键用例并保存日志，后续 Shift+F10 设置阶段超时，四个 Shift+F10 场景已分别补测。普通键消息更新段落目标，系统键消息打开菜单并沿用上次目标。物理键盘在解锁桌面上的消息类型仍待核实。此次改动覆盖右键路径。KUMA 原始日志在 `C:\Users\winst\Desktop\texeed\artifacts\ai-menu-first-key-0629-kuma-20261209`，首键记录见 `first-key-main-window/menu-first-key.json`，验证及 Shift+F10 索引见 `verified-key-matrix.json`。

```sh
python3 tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --output artifacts/ai-menu-first-key --cold-menu-keys --before a9479327 --before-owned --pairs 7
node prototypes/ai-chat-v02/reply-footer-browser.test.cjs
```
