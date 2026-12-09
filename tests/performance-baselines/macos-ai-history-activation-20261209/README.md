# 连续打开编辑历史的窗口顺序

KUMA 的 Windows 0.6.29 正式主窗口在隔离桌面依次通过菜单打开两轮历史。两窗按第 1、2 轮顺序出现并获得焦点。第 2 轮先显示正文。第 1 轮随后显示正文，32 条宽公式继续排版，期间第 2 轮保持焦点。关闭第 2 轮后，第 1 轮恢复焦点。原始记录位于 KUMA 的 `artifacts/ai-history-window-activation-0629-kuma-20261209`。

AppKit 夹具从会话的编辑历史入口依次打开两轮。桥接器先计算第 1 轮长历史，再扣住响应，让第 2 轮的短历史先到。构建 247 在扣住期间没有第 1 轮窗口，两个键窗事件依次属于第 2、1 轮。释放第 1 轮内容时，第 2 轮失去焦点。

构建 248 先打开第 1 轮窗口并暂时禁用版本选择器。随后打开第 2 轮。释放第 1 轮内容后，两窗各显示自己的历史，键窗仍是第 2 轮。关闭活动的第 2 轮会激活第 1 轮，最后一个窗口关闭后恢复项目键窗。切到其他对话标签后，第 1 轮的内容能在原窗口完成载入，项目窗口保持焦点。关闭还在载入的历史窗后，延迟响应不会重新打开它。浏览器原型另测两个不同轮次的独立窗口，并核对切换会话后换版的标题轮号。

同一 Apple M6、macOS 27.2.1 和桥接器上预热一对，再交错测七对。第 2 轮正文可见的耗时配对中位差 +22.33 ms，两窗内容稳定后的配对中位差 +8.21 ms，净在用堆 +30,176 B，可见控件均为 5。测量从第一次打开开始，含创建首窗的工作。首窗在桥接响应返回前已可见。 [七对读数](paired.json) · [切换会话及关闭待载入窗口](lifecycle.json)

```sh
python3 tests/TeXeed.Mac.Tests/ai_history_equation_native/run_window.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --activation-order --before e35c2c65 --pairs 7 --output artifacts/history-windows
node prototypes/ai-chat-v02/revision-history-window-browser.test.cjs
```
