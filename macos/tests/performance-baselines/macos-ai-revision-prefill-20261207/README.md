# AI 答复菜单与改稿入口

[KUMA 实测](kuma.json)：正式 Windows `2235abb6`、192 DPI、876×727 DIP 的合成会话，无模型请求。完成轮的答复时间打开 149.07×85.72 DIP 菜单，左上与点击点重合，顺序为「整理这一轮」「请 AI 改这一轮」「编辑历史」；用户中止的轮不显示此菜单。初开时无高亮，不夺取原有的主窗口、正文或者主输入框焦点。移入第一行后，该行高亮并接收菜单键，主窗口仍为活动窗口；此时 Esc 关闭菜单并回到原控件。隔离运行中菜单初开尚未进任何行时的 Esc 不用来断言前台的物理键盘行为。

选择「请 AI 改这一轮」，程序聚焦主输入框并在草稿开头加「请改写第 N 轮：」，或仅替换同格式的旧前缀；其它行和句中提到的轮次不变。光标前进到末尾，撤销恢复原文和原光标。只有用户随后按发送才进入现有改稿流程，读取、判断和提交的权限不变。AppKit 菜单用父窗拥有的非激活面板；鼠标或键盘可以在面板内部聚焦菜单行，不需要用另一窗口取代主键窗。

- 原生：`python3 tests/TeXeed.Mac.Tests/ai_revision_prefill_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/revision-prefill --undo`
- 原型：`node --test prototypes/ai-chat-v02/{revision-prefill,reply-footer,turn-revision,table-origin,related-revision,composer-undo}-browser.test.cjs`

构建 147 `c070d6d1` 与 148 的原生、Chromium 均以相同菜单行和已有其它轮前缀的同一草稿预热一对、交错七对。AppKit 从该菜单项激活到返回、再等待 130 ms 后续布局的配对中位差 −293.226／−292.103 ms，净在用堆 −3,328,176 B，可见控件 −6。主要变化是不用创建和激活另一个窗口；测量不包含任何网络请求。真实 AppKit 探针对普通及有前缀的草稿均验证一次撤销恢复原光标；独立笔记本确认没有新增轮次或改写原答。

Chromium 的同步／等待两帧中位差 −0.300／+0.500 ms，可见控件少 3。净堆中位差 +12,156 B，但范围跨零；显式回收诊断中位差 −1,015 B。原型沿用原生撤销栈，仅为最多八次菜单前缀编辑保留原选区；会话重载时清除这些临时记录。
