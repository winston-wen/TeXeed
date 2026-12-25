# 普通练习随消息提交的锁定

KUMA 在 Windows 0.6.29 `07173444` 的实际 WPF 主窗口放入两份普通练习。甲题有已填写答案，乙题的文字和单选均为空。发送前两题都可编辑。回环扣住首个响应时，两题均只读，首个请求及可判题快照中各有一份提交，乙题保留两个空值。实际尝试给乙题输入或改选没有改变字段。点击乙题文字框会显示近旁的「已锁定」和不可用的「解锁本轮题目」。正常完成与手动停止都保留两份提交。结束后再次点击可用解锁命令，重开后原锁仍在。原始记录位于 KUMA 的 `artifacts/ai-ordinary-exercise-submission-timing-0629-kuma-20261209/`，分别见 `exercise-complete-roundtrip-main-window` 与 `exercise-stop-roundtrip-main-window`。两组均无外部模型调用。

Mac 构建 232 `3eddba15` 在请求期间对练习控件统一停止编辑。全空练习未进入实际提交，完成后又恢复可编辑。构建 233 按 Windows 规则为所有本次普通练习保存快照，包括空值。桥接在接受消息时传回受影响题目的实际锁定状态，由 AppKit 更新这些控件。全空练习独自不能触发发送，早期仍待确认的题继续按原轮确认流程处理。原型保留原有的空值提交，并同步回复期间的解锁状态。

Apple M6、macOS 27.2.1，876 × 727 点 AppKit 窗口，构建 232 与 233 使用相同的历史、两份练习和回环，预热两对后交错运行七对。点击发送至回环收到请求的配对耗时中位差为 −4.967 ms，范围 −102.161 至 +105.654 ms。此时净在用堆的配对中位差为 +44,720 B，两版窗口内可见控件的中位数均为 27。放行回环至视图停稳的配对耗时中位差为 −93.566 ms，范围 −106.032 至 +103.208 ms，包含两版共同等待的 120 ms。该阶段净在用堆的配对中位差为 +147,824 B，范围 −71,616 至 +227,024 B。新版在这段操作中多保留一份明确提交及其锁定控件，并实际创建旧版没有打开的解锁浮窗。采样包含这两项开销，无法分出浮窗和锁定快照各自的占用。发送确认只刷新受影响练习，不重排整份会话。 [AppKit 逐对样本](appkit-paired.json)

Chromium 151.0.7922.34，1000 × 800。相同的原型题面随消息锁定，生成中聚焦只读文本框，两次预热后交错七对。触发解锁浮窗的同步耗时两版中位数均为 0.2 ms。含随后两个绘制帧的配对耗时中位差为 −0.1 ms。采样分配配对中位差为 −208 B，范围 −9,420 至 +7,308 B。两版浮窗均为一个按钮，均为 124 × 28.5 CSS 像素，只有新版生成中的按钮禁用。 [原型逐对样本](browser-paired.json)

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --ordinary-exercise
python3 tests/TeXeed.Mac.Tests/ai_practice_native/run.py "$bridge" --ordinary-exercise --discussion-stop
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
```
