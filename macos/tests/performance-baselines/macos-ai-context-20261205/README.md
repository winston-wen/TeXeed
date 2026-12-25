# macOS AI 右键菜单

夹具沿用 Windows TeXeed 0.6.20 原版 2235abb 的三个轮次与 970 × 900 窗口。分别点击行间公式编号、编号前空白、公式字形和同文的完成／等待答题正文，再按主键和辅键打开加号菜单。空白只定位段落，编号和公式字形均选中同一条 TeX 公式。等待答题正文保留选段命令，隐藏整理、改稿和编辑历史。加号两种操作共享菜单。草稿与阅读位置保留。

传入 `--actions` 重放 Windows 单独验证的「等待答题」选区。AppKit 保存批注、标签并创建追问，回源重新选中同一四字短语，保留主编辑框及未确认练习稿。额外检查来源过期、继续生成、等待期间提交整理的请求均被拒绝。该回放保留性能夹具中的两个对照轮次。

Windows 私有窗口实际执行了两轮独立复验，包括点击公式编号、字形和间隙，以及给等待轮次添加标签、保存批注、建立追问和返回原文。 [原版公式右键事件](windows-2235abb-formula.json) [原版等待答题操作](windows-2235abb-waiting-actions.json)

同一 Apple M6、macOS 27.2.1 机器使用编译参数相同的两份 AppKit 探针及同一桥接程序。等待布局 300 ms 后开始输入，预热一对，再交错采七对。同步耗时从输入到 NSMenu 开始跟踪。净在用堆在菜单跟踪结束后读数，包含 AppKit 原生视图和缓存。逐对样本按 `native.json` 的 `fields` 排列。每个位置均显示 86 个视图，视口无移动。

首击相同编号时，配对中位差为 +2.816 ms 和 +881,392 B。原版 Mac 此时没有选中公式。让原版 Mac 首击公式字形、候选首击编号，得到相同的选区和启用状态，差值降为 −0.347 ms 和 −1,824 B。稳定后的实际公式字形首选步骤在该组的配对中位差为 +0.001 ms 和 −5,984 B。编号热态开始真实选中公式时增加约 96–103 KB 的净在用堆，耗时在两组均略降；同一空白命中和加号配对接近零。等待答题菜单少了三个动作，净堆减少约 87–94 KB。

```sh
python3 -B tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge "$BRIDGE" --output artifacts/ai-context --before a72f007 --pairs 7
python3 -B tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge "$BRIDGE" --output artifacts/ai-context --before a72f007 --baseline-glyph --pairs 7
python3 -B tests/TeXeed.Mac.Tests/ai_context_native/run.py \
  --bridge "$BRIDGE" --output artifacts/ai-context --actions
node prototypes/ai-chat-v02/context-parity-browser.test.cjs
```
