# 编辑历史与批注原文的窗口焦点

KUMA 在锁屏后的隔离桌面使用校验过的 Windows 0.6.29 官方包，在同一正式主窗依次打开两个窗口。两种顺序关闭前窗后均激活剩余窗。最后一窗关闭后回到主窗上次操作的位置，先开历史时回到「原文已更新」，先开原文时回到右击的回答正文。原始焦点日志位于 KUMA 的 `artifacts/ai-history-excerpt-focus-0629-kuma-20261209`。

夹具保留三版答复，其中旧批注的选区在前两版相同，最新版已有修改。通过会话的历史命令和「原文已更新」先后打开两种窗口，分别测试两种顺序。首窗的焦点预先落在版本选择器或原文正文。关闭次窗，待 AppKit 完成后续工作后核对实际键窗和原焦点控件。最后关闭首窗恢复项目窗口。会话、旧锚点和草稿均通过磁盘数据往返检查。

Apple M6、macOS 27.2.1，同一桥接器，预跑一对后交错测七对。构建 248 的十四次关闭均返回项目窗口。构建 249 的十四次关闭均激活仍打开的窗，原控件继续保持焦点。两个顺序的可见控件均为 6，关闭同步派发的配对中位差为 +0.218／+0.188 ms。120 ms 后默认 malloc 区净在用堆的配对中位差为 −41,360／+34,784 B。打开顺序改变了被重新激活的控件和发生的 AppKit 操作。焦点恢复复用已有窗口和控件，未创建新视图。净在用量包含后台布局且未按调用点分解。 [原生读数](native.json)

原型覆盖两个打开顺序、已打开的版本下拉收起后恢复选择器焦点，以及关闭最后一窗后恢复项目中的来源焦点。已发送引文和原草稿仍可用。

```sh
python3 tests/TeXeed.Mac.Tests/ai_captured_excerpt_native/run.py \
  --bridge "$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge" \
  --baseline 2bd9d40f --mixed-focus --pairs 7 --output artifacts/history-excerpt-focus
node prototypes/ai-chat-v02/captured-excerpt-browser.test.cjs
node prototypes/ai-chat-v02/revision-history-window-browser.test.cjs
```
