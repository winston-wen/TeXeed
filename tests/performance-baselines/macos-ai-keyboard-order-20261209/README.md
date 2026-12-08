# AI 输入栏与查找栏的键盘顺序

KUMA 的 Windows 0.6.29 正式版 `0717344` 在真实 WPF 主窗口中处理键盘消息。Mac 构建 206 和 207 从实际 `TeXeedWindow` 投递 AppKit 键盘事件，维持独立的合成会话和前台应用。两端都使用启用发送的非空草稿，在 970 与 520 的面板宽度测量。 [KUMA 读数](kuma.json) · [AppKit 事件](native.json)

输入栏的正向顺序为加号、权限、引用、附件、模型、推理强度、发送、会话关系和书签。反向回到加号后，再按 Shift+Tab 进入主编辑框。主编辑框内 Tab 与 Shift+Tab 均在光标处插入一个制表符，光标前进一字符。原型也保留制表符。520 宽时仍可聚焦被裁切的附件按钮，Tab 不调整底栏位置。

查找栏按「下一个匹配、上一个匹配、查找框、阅读区」遍历。查找框按 Enter 保持匹配位置，箭头按 Enter 或松开 Space 后切换匹配轮次。从查找框和箭头可关闭查找并返回主编辑框。构建 206 的离屏探针中，底栏按钮间的 Tab 和 Shift+Tab 未推进焦点，查找箭头的 Enter 和 Space 未推进匹配。

附件列表用 Space 或 Enter 打开时，焦点留在附件按钮。打开后可 Tab 到模型，再以 Shift+Tab 回附件，Esc 保留附件列表，Enter 再次激活可收起。独立探针也核实了 Enter 打开加号菜单，Esc 关闭后回到加号。模型下拉另用离线回环模型目录核实打开、取消、选择与各会话草稿。弹层焦点按拥有该弹层的窗口处理。

原生在 Apple M6 上复用同一探针和夹具，预热一对后交错七对。两种宽度的正反遍历和查找键盘流程合计，分发耗时配对中位差 −3.50 ms，净在用堆配对中位差 −7,232 B，结束时可见控件均为 23。Chromium 使用真实键盘消息走相同的底栏序列，包含两帧稳定等待的耗时配对中位差 +0.62 ms，JS 堆净变化配对中位差 +9,912 B，七对有增有减，结束时可见控件均为 17。 [浏览器样本](browser.json)

原生用 [底栏探针](../../TeXeed.Mac.Tests/ai_composer_footer_native/run.py) 加 `--keyboard-order --baseline b3527064 --samples 7` 复测。原型用 [底栏测试](../../../prototypes/ai-chat-v02/composer-grid-browser.test.cjs) 和 [搜索测试](../../../prototypes/ai-chat-v02/conversation-search-browser.test.cjs) 验证。
