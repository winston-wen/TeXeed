# AI 宽表格的滚动方向

使用 [同一份六列表格会话](../../TeXeed.Mac.Tests/ai_resize_native/conversation.md)，在 645 点窗宽和 510 点阅读宽度下选中左列的 `LEFT-EDGE-0620`。从左右位移占主的触控板输入转为上下位移占主，再发送停手与惯性事件。重新开始横向惯性及 Shift 滚轮。两个版本表格 X 依次实际到达 75、159、189 点，横向步骤的阅读区 Y 保持 135.875 点，表格文字选区保留。

构建 86 的外层只收到一次纵向变化。候选还接收同一纵向手势的结束及三项惯性阶段，第二次独立横向手势留在表格。离屏窗口把同一纵向事件直接送给外层也未移动视口，因而核对外层实际收到的事件。Windows 原版的现有夹具核对了横向滚到最右列、阅读区 Y 保留及缩放，在本轮没有同一触控板惯性事件的采样。 [基线](appkit-baseline.json) · [候选](appkit-candidate.json) · [七对](appkit-paired.json) · [原版宽表对照](../../../docs/macos.md#宽表格横向滚动)

Chromium 在相同阅读宽度的嵌套表格上执行原型实际滚轮处理逻辑。横向、等量斜向和 Shift 滚轮保留阅读锚点，纵向为主取消旧锚点。原型完整页面的导航在本轮候选和构建 86 均超时，方向断言使用独立的浏览器夹具。 [浏览器复测](../../../prototypes/ai-chat-v02/table-wheel-browser.test.cjs) · [方向读数](chromium.json)

`python3 tests/TeXeed.Mac.Tests/ai_resize_native/run.py --app ~/Applications/TeXeed.app --table-wheel` 复测。使用 `--source-dir` 指向基线源码，追加 `--allow-old-table-wheel` 保留旧版事件记录。 [性能读数](../../../docs/ui-layout-and-performance.md#macos-ai-宽表格的滚动方向)
