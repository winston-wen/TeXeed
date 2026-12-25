# AI 设置标签的生命周期

以同一份 TeX 项目、一个已激活的合成 Magpie 连接及未保存的连接表单测试。在同一 AppKit 窗口从真实 AI 菜单打开设置，填写名称、地址和测试密钥，通过标签 ×、文件菜单及 ⌘W 关闭，随后重开。另移动设置到另一分栏后检查相同流程。AppKit 当前输入框中的文字与整个表单一同保留。显式返回向导上一步及返回列表仍分别沿用其行为。测试比对原有活跃连接配置字节，未保存输入从未写入磁盘。

OAuth 试例不打开外部浏览器。真实桥接程序启动回环监听，浏览器打开请求交给试例。关闭标签后重开时，等待中的授权保留同一回环监听，仍可在设置里取消。另在标签隐藏期间向监听提交模拟拒绝回调，重开后看到同一次授权的错误和原表单。欢迎页返回及随后打开项目的路径原来就保留表单及监听，继续复测。退出应用会取消等待，并等该监听确实释放。真实提供商登录、令牌下发需要另在交互环境复测。

Windows 原版 `2235abb` 关闭标签时保留同一个 `AiSettingsPanel`。显式返回、取消和退出分别取消表单请求；退出路径还等待 `StopAsync`。这次核对限于 Windows 源码，未能进入来宾系统运行同一夹具。 [Windows 标签](../../../src/TeXeed.App/MainWindow.Tabs.cs) · [Windows 显式取消](../../../src/TeXeed.App/Controls/AiSettingsPanel.Connections.cs) · [Windows 退出](../../../src/TeXeed.App/MainWindow.xaml.cs)

构建 97 `c86c878` 和候选共用同一桥接程序、窗口、项目与配置。每次在新的离屏优化 AppKit 进程运行，记录关闭处理、重新调出表单的同步耗时及两步完成后 100 ms 的净在用堆和可见控件。构建 97 重开显示连接列表，候选显示实际未保存的连接编辑器，控件和堆读数包含这一差别。 [功能记录](appkit-functional.json) · [逐对读数](appkit-paired.json) · [原生复测](../../TeXeed.Mac.Tests/ai_settings_tab_lifecycle_native/run.py) · [浏览器原型复测](../../../prototypes/ai-chat-v02/settings-login-browser.test.cjs)
