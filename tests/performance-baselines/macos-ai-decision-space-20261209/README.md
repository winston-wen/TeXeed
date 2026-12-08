# AI 决策窗的空格键

独立决策窗、改稿审批及命令审批共用按钮。WPF 的普通按钮在空格按下时进入按压态，松开时执行，其他按键或失焦可取消按压。TeXeed 的主题为按压态使用 70% 透明度。AppKit 以同样的按键阶段绘制按钮，按住时的重复事件不执行命令。Tab、Shift+Tab、Esc 或离开窗口都取消尚未执行的空格。Enter 仍在按下时执行当前按钮。 [WPF ButtonBase](https://github.com/dotnet/wpf/blob/main/src/Microsoft.DotNet.Wpf/src/PresentationFramework/System/Windows/Controls/Primitives/ButtonBase.cs#L535)

Mac 前台隔离项目以本机回环服务触发长题面。验证从项目窗到决策窗、空格按压与松开、切回项目窗时取消按压、关闭和中止后焦点还给项目窗。意见写入两行后选中五字，最小化期间任务仍等待，还原后保留同一编辑框、正文及选区。AppKit 另测两次改稿审批展开和收起全文，以及两轮编辑历史。原型复测决策、命令审批和连带改稿。 [前台读数及配对样本](appkit.json)

KUMA 0.6.29 的长题面客户区为 687 × 319 DIP，展开意见后为 687 × 452.5 DIP。AppKit 分别为 687 × 319 和 687 × 452 点。KUMA 用两处隔离项目验证还原保留原意见和选区，后台中止后键盘仍留在第二个项目的源码编辑器。标题栏关闭后回到原项目窗，回环服务收到未作决定。最小化时，Windows 隔离桌面的原项目未接管键盘焦点。Mac 前台由原项目窗接管键盘，两端的最小化观察环境不同。 [KUMA 读数](kuma.json)

## 复测

```sh
TEXEED_DECISION_FOREGROUND=1 python3 tests/TeXeed.Mac.Tests/ai_project_decision_native/run.py \
  --app artifacts/macos/TeXeed.app --output artifacts/decision-foreground
node --test prototypes/ai-chat-v02/{project-decision,command-approval,related-revision}-browser.test.cjs
```

原生配对使用构建 224 `fbd9f9e3` 和 225，传入同一个已构建的桥和 `--baseline-has-decision --pairs 8`。`TEXEED_DECISION_MEASURE_SPACE=1` 以一组真实 AppKit 空格按下、松开事件选择原定选项。普通答复对照保持无决策窗。两套探针用同一个 Mac 与同一前台状态，交错执行并弃用第一对预热。计时从发送到实际原轮保存，净在用堆为保存后等待 520 ms 的 `malloc_zone_statistics`。Chromium 使用相同三选项题面，以真实按键选第一项，计入两个帧回调，并以 CDP 强制回收后的 JS 在用堆比较窗口关闭后的留存。 [Chromium 数据](chromium.json)

从 224 到 225，AppKit 打开决策窗和保存原轮的配对中位差分别为 −2.985 和 −14.584 ms，净在用堆差 +160 B，可见控件均为四个。普通答复的配对差为 −4.152 ms 和 +128 B。各项差值范围均跨零。Chromium 打开窗、按键完成及两帧后稳定的配对中位差为 +0.1、0、−0.1 ms，净在用堆和可见控件的中位差均为零。按压状态仅存于当前窗，等待过程中没有轮询。
