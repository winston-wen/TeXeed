# AI 输入栏：滚动条与焦点边框

参照 [Windows 原版滚动条模板](../../../src/TeXeed.App/Theme.xaml)、[滚动状态规则](../../../src/TeXeed.App/Controls/ScrollActivity.cs) 和 [KUMA 实测的输入栏层级](../macos-ai-composer-structure-20261206/windows-kuma.json)。输入超出视口时显示 14 点滚动轨道；实际滚动后改变滑块颜色，在最后一次移动后 500 毫秒恢复静止状态。未溢出不显示轨道。拖动按完整轨道计算，不受 macOS 全局滚动条设置或原生窗口缩放控件内边距影响。按住轨道按系统按键延迟重复翻页。深浅主题沿用 Windows 模板各自的静止、移动、悬停与按住颜色。

激活边框匹配输入栏容器的键盘焦点。键盘焦点在同一输入栏的子控件间转移时不清除边框，离开输入栏或窗口失去键盘激活时恢复静止色。原生回归向独立窗投递键盘激活与第一响应者回调，不改变系统前台应用；不以此替代实际弹窗所有权与激活顺序的双端测试。

[原生输入栏](../../../tests/TeXeed.Mac.Tests/AIComposerNative.swift) 使用 `--numeric-wrap --capture-viewport --rail` 验证实际可点区域、拖动、颜色恢复、折行、轻重主题及保留草稿。长草稿计时使用 `--numeric-wrap --record-numeric`，参考版与候选复用同一夹具。七组交错配对中，连续位置变化的同步耗时差为 −0.045 ms，含静止颜色恢复的总耗时差为 +0.815 ms，净在用堆差为 −16,352 B，可见控件保持 28。41,600 字长稿插入净在用堆配对中值增加 43,632 B，包含显示自绘轨道时的 AppKit 绘制与事件缓存；滚动阶段没有同向增长。保留全部原始样本以区分各交互的波动。

[原生焦点与底栏](../../../tests/TeXeed.Mac.Tests/ai_composer_footer_native/run.py) 对照构建 109 测首次布局和改宽，含等待的同步/稳定耗时配对差均在 0.4 ms 内。单行草稿不再露出滚动条，可见原生控件由 28 减至 27。[浏览器原型](../../../prototypes/ai-chat-v02/composer-grid-browser.test.cjs) 核对 14 像素滚动条和滚动前、滚动时、恢复静止的实际样式；打开、改宽与改窄的可见控件均为 13。

[Mac 输入栏原始测量](native-numeric-paired.json) · [Mac 底栏原始测量](native-focus-paired.json) · [浏览器原始测量](browser-paired.json)
