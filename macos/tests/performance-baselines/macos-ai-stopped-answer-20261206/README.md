# 已中止的 AI 回答右键菜单

以独立项目、本地 Responses 和四条预存轮次复测。模型输出「先给中止内容，选这几个字。」后等待。客户端此时出现实际正文，用户另输入「保留这份主草稿」，再点击原生「停止」。等待会话落盘并重开，选中「中止内容」，读取右键菜单。构建 74 的前 3 项禁用。候选可在原生编辑器写入批注，使用原生标签对话框保存标签，创建追问后点「追问出处」回原位。界面与项目文件都保留另一主草稿、旧轮及本轮正文。追问原始快照含此回答，三项整理菜单在中止轮均隐藏。 [预存夹具](fixture.json) · [AppKit 构建 74](appkit-build-74.json) · [AppKit 候选](appkit-candidate.json)

已保存的旧「程序中止」段同样可作来源，包括由会话加载迁移为有结束时间的旧练习续答。 [桥接状态对照](bridge-guards.json)仍在生成、缺结束时间、继续练习仍有处理中标记、旧选区版本均被拦截。真正的网络请求只发往本机回环，试验未激活测试程序。批注和标签通过生产编辑器及确认控件操作，批注编辑器从控制器的隐藏浮窗取得。

Windows 0.6.20 `2235abb` 的 `AiPanel.xaml.cs:570,581–593` 写入用户或程序中止的正文及结束状态。`AiPanel.Annotations.cs:74–107,208–226`、`AiPanel.Branches.cs:59–68,132–159`、`AiPanel.Bookmarks.cs:60–78` 允许已有回答视图从可选段建立批注、分支或书签。`AiModels.cs:187` 仍禁止中止回答整理。此项的 Windows 证据为原版源码，尚未运行本夹具。

可运行 [原生探针](../../TeXeed.Mac.Tests/ai_stopped_answer_native/run.py) 并加 `--bridge <TeXeed.Mac.Bridge>`，加 `--baseline-bridge <构建 74 对应桥接程序>` 同时验证旧版。复用已编探针可指定 `--probe` 和 `--baseline-probe`。 [浏览器同菜单复测](../../../prototypes/ai-chat-v02/stopped-answer-menu-browser.test.cjs)

性能夹具将相同的终态正文直接写入两版各自的隔离项目。两版预热后交错七对。从构造实际 AppKit 右键事件到返回菜单测量同步菜单构造，之后读取进程净在用堆和窗口中可见的输入控件数量。运行 `--pairs 7` 复测。 [原始七对数据](appkit-paired.json)
