# AI 紧凑模态窗

KUMA Windows 正式版 0.6.20 在 192 DPI、深色 Ristretto 主题，以隔离项目、回复选区和两条测试连接复测三个原生窗口。坐标从整窗和客户区各自左上角计，控件边界以 [KUMA 记录](kuma.json) 为准。调用重命名所用的 WPF 双击路由事件由夹具注入；隔离桌面的物理双击未验证。添加标签从实际回答选区打开。删除连接在 KUMA 只验证取消，不删除用户配置或测试配置。

构建 168 的 AppKit 窗使用同一外框，三个视口分别约为 320×116、367×131、370×147.5 点。窗口服务器可能将半点的总高度取整；内容栈、输入、标签和按钮的坐标仍分别断言。重命名窗跟随实际单行文字宽，输入起点容纳至少 280 点，窗口上限随所属屏幕工作区变化；添加标签和删除连接使用固定宽度，后者说明行按内容换行。

- [原生模态回归](../../TeXeed.Mac.Tests/ai_fixed_prompt_native/run.py) 可用 `TEXEED_FIXED_PROMPT_FOREGROUND=1` 复测实际激活。覆盖初始焦点和全选、Tab/Shift+Tab、文字上限、空白、保存期间禁止重复提交和焦点归还，以及删除默认取消。
- [标签重命名](../../TeXeed.Mac.Tests/ai_tab_rename_native/run.py) 在真实分栏的标签上重放鼠标事件，确认只有目标会话改名，另两份草稿不变并可冷启动恢复。
- [实时提问](../../TeXeed.Mac.Tests/ai_live_question_native/run.py) 验证给已落盘的实时内容添加标签仍保留其原选区和未发送草稿。[应用设置](../../TeXeed.Mac.Tests/workspace_native/run.py) 的 `--settings-only` 对自己的隔离配置执行 Enter 取消和明确删除。
- [原型回归](../../../prototypes/ai-chat-v02/fixed-prompts-browser.test.cjs) 核对窗口尺寸、持久数据与默认动作。[配对脚本](../../../prototypes/ai-chat-v02/fixed-prompts-perf.cjs) 在 Chromium 对构建 167 与 168 的原型使用同一夹具、两帧稳定点和 GC 后 JS 堆；它不代替 AppKit 实测。
