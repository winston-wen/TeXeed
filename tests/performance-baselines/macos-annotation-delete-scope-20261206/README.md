# 批注删除的来源与确认

用同一份已有回答批注「甲」激活垃圾桶，再输入「乙」，然后继续操作垃圾桶。首次激活显示「再点一下删除」，输入取消确认，下一次激活重新提示。「✓ 完成」的两行提示为「保存并关闭浮窗」和「Ctrl+Enter」，该键仅保存当前批注。空白回答批注、键盘长按、移出浮窗和受保护的追问出处另有原生对照。

对 `main.tex` 和 `main.pdf` 的批注各做两次间隔长于系统双击时间的单次激活。构建 90 两处均删除了批注，候选两处均保留。送入同一按钮的 AppKit 双击事件各删除一次，连按两次允许的键也可删除。Windows `2235abb` 的 [AiAnnotationLayer](../../../src/TeXeed.App/Controls/AiAnnotationLayer.cs) 对回答使用确认态，输入和离开会取消确认，对源码及 PDF 使用鼠标双击或系统双击时间内的两次键盘激活。本条新夹具的实测环境为 Mac。

运行 [原生复测](../../TeXeed.Mac.Tests/ai_annotation_pins_native/run_delete.py) 加 `--baseline bdcfbee`。探针在不激活的 AppKit 窗口中通过按钮激活动作、实际文本编辑及合成的原生键鼠事件运行。性能口径为同一条回答批注从首次点删除到输入一个字后的同步布局，并在等待 40 ms 后取时间与净在用堆。暖身一对后交错七对，配对中位差为 +0.002 ms、+0.331 ms、−18,704 B。 [原始样本](native.json)

原型保留键盘两种兼容按法，「✓ 完成」统一显示同样的两行提示。[确认动作复测](../../../prototypes/ai-chat-v02/annotation-confirm.test.cjs) 核对点击或按键仅保存现有批注及恢复原文焦点，主输入框仍控制本轮发送。整页 [Chromium 浮窗复测](../../../prototypes/ai-chat-v02/annotation-popup-browser.test.cjs) 验证了删除、键盘、受保护的来源及重开草稿。本机测试用 Chromium 的进程内 GPU 恢复离屏绘制。
