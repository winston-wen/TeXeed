# KUMA：锁定练习的解锁辅助窗

TeXeed 正式 Windows 0.6.20（`2235abb6`），192 DPI。补测在同一合成项目上重开已锁定轮次，零网络请求，不改正式安装或用户资料。先前提交、重开值和正文坐标见[练习控件](practice-controls.md)。

| 阶段 | WPF 键盘焦点 | 原生激活与键盘焦点 | 提示 |
| --- | --- | --- | --- |
| 提示尚未出现 | 主窗口 | 主 HWND | 未打开 |
| 只读单行框获焦 | 主 HWND 中的该文本框 | 主 HWND | 正下方打开 |
| 按 Tab | 辅助 HWND 中的「解锁本轮题目」 | 主 HWND | 仍打开 |
| 点击解锁 | 主窗口 | 主 HWND | 关闭，旧提交保留 |

辅助 HWND 原生 GW_OWNER 为 0，视觉层绑定 `PlacementTarget`，放置方式为 Bottom。以目标文本框左上角为原点，矩形为 `(0,36.5,208,40.5)` DIP；按钮为 `(73,42.5,124,28.5)`。容器是 PopupRoot、无尖角的圆角 Border，再到横向 StackPanel。边线 1、圆角 4；StackPanel 外边距 7/5/7/5，按「已锁定」、按钮的顺序，文字右留 8、按钮左右各留 3、内部 7/2/7/2。按钮悬停说明「保留已提交的答案，重新填写本轮题目」。

- 获焦到打开采样 14–39 ms；Tab 时先关闭再重开，约 12.5 ms 后按钮接到键盘焦点。松开解锁按钮后，分别在约 21.7 / 32.7 ms 观察到关闭属性与关闭事件。
- 焦点仍在文本框时按 Esc，提示保留。Tab 到按钮后 Esc 在约 8.3 ms 内关闭并回焦文本框，不重新打开。
- 主窗点击正文转移到阅读区、点击空白不转移；两次都保留辅助窗。用隔离桌面原生点击复现，未在用户桌面用实体鼠标重测。
- 只滚主窗时辅助窗保持原屏幕矩形；源控件移过 48 DIP 乃至离开视口时，焦点仍留在源文本框。

完整测量位于 KUMA 的 `artifacts/windows-mac-ai-stream-queue-20261207/exercise-unlock-popup-report.md` 与 `runs/exercise-popup-complete-main-window/unlock-dismiss.json`。对应 [Mac 对照](../macos-ai-practice-unlock-focus-20261207/)。
