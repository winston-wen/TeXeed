# AI 菜单焦点交接

Windows 参考为 KUMA 上的 TeXeed 0.6.29 `0717344`。使用真实 WPF 主窗口、隔离会话和原生消息。控制台锁定期间，截图、输入事件与焦点矩阵来自隔离桌面。前台在未移入菜单项时收到的第一个键仍待核实。原始材料见 KUMA 的 `artifacts/ai-menu-glyph-focus-0629-kuma-20261209/keyboard-summary.json`、`inside-question/menu-matrix.json` 和 `artifacts/ai-heading-pointer-0629-kuma-20261209/native-keys-and-annotation/heading-pointer-matrix.json`。

按下右键时，焦点进入命中的答复、已发送提问或主输入框。轮尾保留按下前的来源。松开打开菜单时，来源窗口保持键窗。鼠标移到启用项时，该项和弹窗取得键盘焦点。Down、Tab 和 Shift+Tab 在启用项之间移动，Esc 将键窗和焦点交回来源。原型的高亮随实际焦点移动，同一时间高亮一项。跨控件打开及退出后，探针检查同一选区、草稿和阅读位置。

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py
python3 "$probe" --bridge "$bridge" --output artifacts/menus-focus-pairs --before 43867f54 --before-owned --menu-focus --pairs 7
python3 "$probe" --bridge "$bridge" --output artifacts/menus-focus-foreground --foreground --menu-focus
```

首次右键、鼠标悬停、键盘导航和关闭使用真正的 AppKit 窗口事件。前台测试使用隔离窗口观察键窗变化，退出时恢复先前活动应用。性能数据从同夹具的离屏进程采集，以避免抢占活动窗口导致样本波动。前台和离屏数据分开记录。

Apple M6、macOS 27.2.1，构建 215 和 216 预热一对后交错七对。启用实际键窗交接后，主输入框的首次悬停配对中位差为 +0.91 ms，两个轮尾来源为 +2.08 与 +2.25 ms。结束导航并收起后，三者的净在用堆中位差为 +26,048 至 +31,440 B，包含键窗切换、焦点恢复和相应绘制。原有答复正文交接的悬停和净堆中位差为 −0.17 ms 和 −256 B。主界面和菜单项可见数量的中位数在两版相同。主输入框首次打开的耗时中位差为 +1.22 ms，两档轮尾首次打开为 +0.02 和 −0.05 ms。

[KUMA 摘录](windows.json) · [Mac 前台焦点记录](foreground.json) · [悬停与导航样本](focus-paired.csv) · [弹出时序样本](open-paired.csv) · [AppKit 探针](../../TeXeed.Mac.Tests/ai_footer_context_native/Probe.swift) · [原型探针](../../../prototypes/ai-chat-v02/reply-footer-browser.test.cjs)
