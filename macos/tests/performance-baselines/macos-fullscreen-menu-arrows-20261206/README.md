# 全屏菜单的方向键

在 TeXeed 的全屏菜单中，左右方向键在顶层标题之间移动。在命令列表中，右方向键进入有条目的子菜单，左方向键回到父项。子菜单的条目全都停用时，列表接收键盘焦点，Left 或 Esc 可回父项。右方向键在普通命令或空菜单上保留当前焦点。回车仍执行定向选择，Esc 逐级返回，最后恢复源码焦点及选区。

Windows 原版 `2235abb` 的 ResearchNote 私有原生窗口记录了点「视图」、Down 聚焦「主题」、Right 进入并聚焦 `One Dark Pro Ristretto`，再用三次 Esc 依次返回主题、视图和源码。原版窄菜单的 `CompactMenuPanel.OnMenuKey` 明确实现了 Left 回父层。 [Windows 原始事件](../macos-fullscreen-menu-20261205/windows-2235abb.json)

原版窄菜单也会展开只有停用项的组。欢迎页的「管理 AI 会话历史」在 Windows 可选择并提示先打开项目，Mac 仍为停用状态。两项取自现有源码。

Mac 两版使用 800 × 580 点离屏 AppKit 窗口、32 点安全区及 UTF-16 `{2,3}` 选区。方向键以实际 AppKit 的功能键字符和键码派发。构建 101 `6a7975e` 的 Right 和 Left 留在原控制项，候选的三个子菜单均支持 Right，主题用 Left 回父项。另复测顶部横向移动、禁用项、空组、普通命令、三次 Esc 与选区。相同的主题往返阶段另外用构建 101 的现有菜单按钮动作与 Esc 对照，核对实现同一结果时的开销。

生产菜单专项通过桥接打开临时 TeX 文稿，实际分发 Right 和 Left 到「主题」「最近打开」和「AI 历史」。三个子菜单均聚焦首个可用项、按 Left 回到原父项，Esc 从顶层恢复源选区。触顶到排版设置、取消和全屏退出回调同次通过。

Apple M6、macOS 27.2.1（26B7131）。预热后交错七对。同步时间含首次布局，复校再等 36 ms。净在用数据包含过程分配器在这段时间的释放。旧版箭头落在原菜单层，候选 Right 进入主题的同步配对中位差为 +1.147 ms。Left 返回主题父层为 +2.084 ms。用相同目标比较按钮动作和 Right、Esc 和 Left，复校时间分别为 +0.279 ms、−0.503 ms，可见控件分别为 18、24，两版相同。 [配对样本](native.json)

等目标开菜单阶段的净在用堆配对中位差为 +96,896 B。该阶段之前，两版在第一次进入主题时用不同方式设置了菜单状态。随后用同一候选二进制、相同的 Option+V 与 Down 前置步骤，交错七对比较按钮动作和 Right。首轮净在用堆配对中位差为 −256 B，逐对为 −5,200 至 +848 B。关到源码后重复一轮为 −1,328 B，逐对为 −12,976 至 +12,768 B。初次测得的堆差在同前置状态下未复现。 [同候选归因样本](same-candidate-attribution.json)

全停用补测以 `0d2724b` 为基线。在同一子菜单放入两个停用项，旧版 Right 保留父项焦点，候选 Right 显示两项并让列表接焦。旧版用原来的按钮动作打开列表后再测 Left，候选与旧版从同一子层发出 Left。候选回父项，重新打开后 Esc 也回父项。实际欢迎页的两项仍停用，真实键盘事件可进出。七对同步耗时配对中位差为 Right +1.554 ms、Left +1.248 ms。可见控件随子层和父层分别由 24 变 18、由 18 变 24，净在用堆配对中位差为 −82,240 B、+280,000 B。普通主题进入和返回的控件数仍相同，净在用堆配对中位差为 −560 B 和 0 B。 [全停用配对样本](disabled-native.json)

```sh
probe=tests/TeXeed.Mac.Tests/fullscreen_menu_native/run.py
python3 "$probe" --baseline 6a7975e --arrow-navigation --pairs 7 \
  --output artifacts/macos-fullscreen-menu-arrows/paired
python3 "$probe" --baseline 0d2724b --disabled-submenus --pairs 7 \
  --output artifacts/macos-fullscreen-menu-arrows/disabled
python3 "$probe" --verify-settings --arrow-navigation \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --output artifacts/macos-fullscreen-menu-arrows/production
```
