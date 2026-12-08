# 图片预览的最小化、恢复和回焦

KUMA 的 Windows 0.6.29 用隔离桌面的 Win32 系统命令最小化图片预览。项目主窗口仍禁用，键盘焦点为空，正文选区、标签和草稿保留。恢复时键盘焦点回到「100%」，缩放与横纵滚动位置均保留。Esc 关闭预览后焦点回到原图。Windows 记录采用窗口命令，任务栏实体点击待核对。 [KUMA 读数](kuma.json)

构建 203 在 Mac 前台测试窗口中，以 Quartz 鼠标事件命中标题栏的最小化按钮。窗口退出屏幕绘制，项目窗口成为 AppKit 键窗口，预览仍保有模态状态。向项目窗口发送方向键时，项目未收到该键。从程序坞按压预览的缩略项后，预览重新绘制并取得键盘焦点，原先的放大按钮、100% 倍率以及 40／50 点滚动位置保留。系统 Esc 关闭预览后，焦点回到正文的原图。四个阶段的正文选区均保留两个字。普通图片、历史版本图片和浏览器原型另有自动化回归。 [AppKit 前台读数](appkit-foreground.json)

构建 202 与 203 在同一 Apple M6、同一桥接及图片夹具下热身后交错测七对。AppKit 计入原生模态循环、键盘遍历、多步缩放和关闭后的 100 ms 观察期。首个模态回调配对中位差 +4.153 ms，整段 −0.022 ms。关闭前净在用堆配对中位差 +238,464 B，范围 −477,936 至 +1,076,176 B，关闭后中位差 −1,204,992 B，范围跨零。两版均有 13 个可见控件和 38 个可见视图。输入监视器只在当前图片预览存在时注册。净堆样本包含图片和 AppKit 缓存，无法从中单独量出监视器的成本。 [AppKit 七对样本](appkit-paired.json)

Chromium 151 在 1000×800 px 用同一答复中的图片和草稿测七对，包含最小化后一帧和恢复后两帧。恢复派发的配对中位差 +0.1 ms，整段 +1.0 ms，V8 采样 −2,468 B，可见控件数相同。旧版恢复到关闭按钮，新版恢复最小化前的工具栏焦点及图片滚动位置。 [Chromium 七对样本](chromium-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_answer_image_native/run.py --bridge "$bridge" --preview-lifecycle
python3 tests/TeXeed.Mac.Tests/ai_answer_image_native/run.py --bridge "$bridge" --preview-only --measure-pairs 7 --baseline-commit cc0bdf31 --baseline-bridge "$bridge"
node --test prototypes/ai-chat-v02/{image-viewer.test.cjs,revision-history-image-browser.test.cjs}
node prototypes/ai-chat-v02/image-viewer-performance.cjs /path/to/build202/prototypes/ai-chat-v02/index.html artifacts/image-viewer-performance.json
```
