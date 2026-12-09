# 发起新讨论时的解锁提示

KUMA 用 Windows 0.6.29 `07173444` 的 WPF 主窗口和本地回环先提交两份普通练习，再打开乙题已启用的解锁浮窗。辅助功能调用发送后，焦点留在原 `B-note`。浮窗及按钮实例、可见和启用状态均保持。浮窗为屏幕物理像素 `[1250, 776, 416, 81]`，源框 Y 坐标从 703 移到 362，回复结束后移到 293，浮窗始终留在原位。投递原生鼠标消息发送后，主窗口获得焦点，浮窗保持相同状态。隔离桌面未接入系统物理指针，该路径首次点击移焦、第二次才发送的结果不代表实际鼠标时序。

生成中移入旧按钮未移焦，点击后焦点移入辅助窗命令，按钮及浮窗保持原状，乙题仍锁定。另一组暂扣真实 WPF 公式控件的排版完成通知，在浮窗显示「取消」时发送。发送关闭浮窗。放行通知后未触发解锁，也未重开浮窗。四组均保留两份历史提交、乙题的空值及新写入的未发送主草稿，没有重复提交练习。原始记录位于 KUMA 的 `artifacts/ai-enabled-form-unlock-on-send-0629-kuma-20261209/`，见 `send-uia-verified-main-window`、`send-pointer-main-window`、`send-attempt-main-window` 和 `send-render-main-window`。

Mac 构建 234 `438bb48c` 发新讨论时关闭原浮窗。构建 235 保留原浮窗、坐标及命令显示状态。源框仍可用 Tab 重新触发，根据生成状态显示禁用按钮。保留的旧按钮接受点击和逻辑焦点，执行时核对当前回复状态，生成中不写入解锁。发送取消尚未完成的解锁排版等待。AppKit 使用按钮常规发送路径以及指针按下和松开事件，核对首包扣住和回复完成。排版回归以真实桥接公式的可控完成通知检验发送状态与排版回调的交错。原型同步保留发送前的普通提示，实际解锁仍检查运行状态。

Apple M6、macOS 27.2.1，876 × 727 点 AppKit 窗口。两版共用相同桥接、项目和回环。两对预热后，七对交错样本从发送到回环扣住首包的耗时中位差为 +4.359 ms，范围 −16.323 至 +11.538 ms。放行至布局稳定的配对中位差为 −9.416 ms，范围 −64.756 至 +28.436 ms，该阶段包含共同等待的 120 ms。两阶段的净在用堆配对中位差分别为 +22,384 B 和 +39,760 B，范围均跨过零。主窗口可见控件同为 27，构建 235 另保留既有浮窗的一个按钮。测量包含保留浮窗和在浮窗上点击后焦点交接的内存。 [AppKit 逐对样本](appkit-paired.json)

Chromium 151.0.7922.34，1000 × 800，两对预热、七对交错。在旧浮窗打开时发送并进入模拟生成，两版同步耗时中位数为 0.6 ms，含两帧的配对中位差为 +0.2 ms。采样分配配对中位差为 −1,488 B，范围 −18,260 至 +31,500 B。旧版发送后没有浮窗按钮，新版复用一个。 [原型逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --unlock-at-send
python3 tests/TeXeed.Mac.Tests/ai_practice_unlock_native/run.py --bridge "$bridge" --cases send-during-layout --output artifacts/unlock-at-send
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
```
