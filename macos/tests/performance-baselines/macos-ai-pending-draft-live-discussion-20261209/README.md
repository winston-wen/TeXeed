# 新讨论生成期间编辑旧待答题

KUMA 使用 Windows 0.6.29 `07173444` 的实际 WPF 主窗口。隔离回环扣住新讨论时，旧题文字框和单选仍可编辑，「确认并继续」和「结束本轮」都禁用。在最后一个字写入后约 0.15 ms 放行应答，完整回复出现后焦点仍在同一个旧题文字框。另一组在最后一个字写入后约 0.29 ms 点击停止，只有新讨论标记为用户中止。重开后，两组均保留最后一个字、选中项和旧轮等待状态。正常完成组还从旧题的文件选择器上传测试文本，附件归属于旧题字段及题面段，未进入新讨论的请求。原始记录位于 KUMA 的 `artifacts/ai-pending-input-edit-during-discussion-0629-kuma-20261209/`，成功与停止分别见 `pending-complete-verified-main-window` 和 `pending-stop-main-window`。

Mac 构建 231 `3bfb924d` 在同一阶段的文字框不可编辑，单选不可用。构建 232 允许编辑旧待答轮的字段，确认与结束命令仍禁用。保存旧题可以在等待期间独立完成，读回回复时核对同一份已保存的草稿与该次回复。回复完成和用户停止的 AppKit 探针分别覆盖回环释放前最后一次编辑及关闭重开。前台文件选择器实际选择 `during-proof.txt`，返回项目窗口时焦点回到旧题文件按钮。已存文件和本次选中的文件都归属原轮的 `proof` 字段和 `first-question` 题面段。两文件均未作为新讨论的附件传给回环服务。夹具文件在项目目录中，因此首个请求的项目清单仍列出它们的路径与大小。

Apple M6、macOS 27.2.1，876 × 727 点 AppKit 面板，同一桥接、两对预热和七对交错样本。开始发送到回环扣住响应的配对耗时中位差为 +1.107 ms，净在用堆差为 −34,368 B。两版均有 28 个可见控件。完成阶段由放行回环至画面稳定，配对耗时中位差 +299.171 ms，范围 +182.624 至 +608.240 ms。净在用堆多 +184,608 B，范围 +20,480 至 +344,240 B。两版尝试同一组操作，231 的字段锁住，232 先在等待期间保存一组新答案，再在释放回环时保存最后一次变更并合并已落盘的答复。额外时间与内存包含这次草稿写入、保住的输入焦点及其 AppKit 编辑缓存。若桥接的表单写入已读到相同的终态答复，直接使用该快照。若回复本身已包含最新草稿，沿用回复快照。确认两者均没有最新值时才补读存档。 [逐对样本](appkit-paired.json)

Chromium 151.0.7922.34、876 × 727，同一份 40 轮历史和一个待答题，二次预热后交错七对。完整回复渲染时，原型复用旧题的编辑控件，保留原焦点及第 2 至第 5 个代码单元的选区。同步渲染的配对中位差为 +3.7 ms，含随后的两帧为 +2.4 ms。两版旧题均有 3 个控件，V8 采样分配配对中位差为 +8,404 B，范围 −56,488 至 +42,080 B。 [逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --discussion-editing
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --discussion-stop
TEXEED_PRACTICE_FOREGROUND=1 python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --discussion-files
```

文件场景在原生「选择要上传的文件」中选 `during-proof.txt`。文字场景运行状态、焦点及落盘检查均可自动复测。
