# macOS AI 审批窗激活与取消

在真实前台应用中，使用生产 AppKit 审批窗和两个原生项目窗口记录 key window、main window 及 first responder。依次试验项目中继续输入、回到原审批控件、同意、拒绝、标题栏关闭、最小化再恢复，以及项目窗口、另一窗口或另一应用有焦点时取消请求。测试恢复原前台应用。

KUMA 的 Windows 0.6.24 复测运行实际 WPF 主窗口，记录审批窗与编辑器的焦点。批准、拒绝及关窗时，焦点从审批窗回到项目窗口，项目内没有获焦的输入控件。当前为另一个窗口时，取消审批后它仍是活动窗口。KUMA 的隔离桌面可查询线程活动窗口和 WPF 控件焦点，全局前台窗口由系统返回空值。记录位于 KUMA 的 `artifacts/ai-approval-focus-0624-kuma-20261208/activation-verified-main-window/activation-only.json`。

## 复测

```sh
python3 tests/TeXeed.Mac.Tests/ai_related_revision_native/run.py --activation
```

对照构建 188 时，用 `--activation --build-only --source-root <构建 188 的源码目录>` 取得基线探针。复测加 `--baseline-binary <基线探针绝对路径> --samples 7`，同一宿主交错运行，首对预热排除。原型通过 `prototypes/ai-chat-v02/related-revision-browser.test.cjs` 测试原控件恢复和项目输入框选区保留。

## 结果

构建 188 的七次取消均把已有焦点移到项目窗口本身。构建 189 的七次取消均保留项目输入框及选区，仍有焦点的审批窗关闭后将焦点交回项目窗口。重新激活审批窗保留原控件，后台取消保留另一窗口或应用的焦点。

从取消请求到收到拒绝结果的中位数为 16.90 → 17.13 毫秒，含探针每 15 毫秒一次的状态检查。取消区间的净在用堆中位数为 127,584 → 109,664 字节。全流程的配对堆差中位数为 31,200 字节，单次差异为 −2.11 至 +2.11 MB。两版均出现约 8 MB 和 10 MB 的进程净在用堆样本，差值方向随冷启动样本变化。末次场景的可见控件数均为 10。 [七对样本与窗口事件](appkit.json)

另用本地模型夹具走原生改稿流程。同意连带改稿后保存新版本，拒绝或关窗后保留连带轮次正文，选择方向和提交意见后仍继续同一任务。各流程保留无关轮次及追问快照。 [改稿流程记录](workflow.json)
