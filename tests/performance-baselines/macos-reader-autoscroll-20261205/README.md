# 阅读区中键自动滚动

Windows 原版为 0.6.20（2235abb）。Mac 对照为构建 30（83f7601）。PDF 使用相同的 60 页原档，SHA-256 为 `58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337`，与裁边专项共用。PDF 手动 350%，定位第 20 页，520 × 640 的视口在中心触发中键。移开 8 单位仍停在原处，向右下及左上各移 100 单位，回到中心再按中键。独立步骤复测 12 单位死区、13 单位起动、拖动后松手、滚轮、Esc 和在窗口角落显示标记。

Mac 在同一台机器以相同文件和 AppKit 探针交错跑七对，每版额外预热一次。起动同步耗时从提交 AppKit 鼠标事件到回到调用处。整段耗时包含驻留时间，净在用堆包含 PDFKit 布局和缓存。可见控件以 NSControl 统计。中键指示是临时绘制的一个视图。

- [共用夹具](windows-2235abb-fixture.json) · [Windows 原生输入与捕获](windows-2235abb-events.json) · [Windows 双轴专项](windows-2235abb-diagonal-events.json)
- [Mac PDF 原生七组样本](pdf-native.json) · [Mac PDF 原生复测入口](../../TeXeed.Mac.Tests/pdf_context_native/run.py)
