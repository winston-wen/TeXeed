# 练习解锁等待公式排版

两端采用 Windows 原版 `2235abb` 的 `AiFormUnlockViewportTests.cs` 同文夹具。首轮含 25 段前文、行内公式 `$z^2$`、两格表单和 60 段后文，第二轮提交第一格「保留答案」。视口先把第一格定位到 180 点，等待期间再向下滚动 50 点。`windows-2235abb.json` 摘录原版正式专项和实际视口补测，`native-functional.json` 保存两版 AppKit 的桥接与逐帧结果。

原生验证在禁止激活的 AppKit 窗口进行。探针把鼠标事件交给真实锁定字段，读取弹窗的 AppKit 控件，再触发按钮动作。TeX 渲染与解锁均使用同一份桥接二进制，只有夹具中 `z^2` 的请求经过可控延迟。取消与公式错误后检查零次解锁调用、题目继续锁定及原提交记录；成功后检查一次调用和实际落盘。Mac 基线为构建 47（`a433aca`），共用构建 48 的桥接程序集，SHA-256 为 `d070864131e43ffc524e60164730f01e13157030246a57e89317ddd61c1d9798`。

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_unlock_native/run.py --bridge /绝对路径/TeXeed.Mac.Bridge --output artifacts/ai-practice-unlock --pairs 7
node prototypes/ai-chat-v02/forms-browser.test.cjs
```
