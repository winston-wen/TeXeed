# AI 会话的视口保存与冷重开

macOS 0.6.21 构建 143：与 [KUMA 原版](kuma.json)共用 `ReadingTurnId`、`ReadingTurnOffset`、`ReadingOffset` 三个字段。它们只保存阅读视口，不增加自动书签或阅读进度。

- 锚点取视口顶边所处的投影轮次；轮内偏移从该轮容器顶边算起。用户连续滚动时合并写盘，采用 WPF 的 700 ms 空闲写入；关闭或换会话时先提交当前视口。桥在现有会话锁内只改三个位置字段，不改草稿、分叉、折叠或历史数据。
- 重开时先等阅读栏宽度有效，再根据当前版式计算该轮实际顶边。展开轮按保存的轮内值恢复；已折叠轮一律到行顶，旧档若指向收纳组未单列的成员，则到组代表行，不展开任何轮。只有旧绝对偏移的记录仍可读。
- 恢复工作按项目和会话限定。先到的滚轮、分页、显式回源或阅读区点按使旧恢复失效。TeX 稍后排版时，仅补偿正文锚点实际移动的量；冷重开展开轮选视口中点附近的文字，滚动后按最新操作。稳定时坐标由实际 TextKit 字形和容器算出，不拿上一次的绝对数值覆盖新位置。

KUMA 在 876／520 DIP 对第七个长轮和收纳组实测。例：长轮初次从轮顶下 496 DIP 恢复，在两种宽度都先到正确容器位置。Windows 此后把一个行间公式从占位排成 SVG，整行高度从 35.07667 降到 30.09998 DIP，向上补偿测得的差，稳定的轮内值为 491.02333。Mac 不能把这 4.977 DIP 当成常数；已对齐初始轮次定位和正文锚点的补偿规则，**行间公式加载中与完成的行框还需对齐**。原生复测用可辨认的短轮、长轮和紧邻收纳组分别检查坐标，而不是只看滚动条数值。

## 原生复测与同机性能

- 876／520 DIP 上分别验证轮内 16、496 DIP；稳定后实际轮顶为 −16、−496 DIP。缩栏时相同轮内坐标可以换成另一行真实正文，不依赖像素绝对总高度。收纳组 [2 ~ 4] 从旧档指向第 3 轮时恢复第 2 轮到实际视口零点，既不展开也不丢掉组。
- 原生五次连续滚动到第七轮内 524 DIP；从手势到观察到锁内写盘为 935.719 ms，含 700 ms 合并等待及桥的真实写入时间，未关闭窗口。随后两档宽度均用新进程成功读回。另验证较新的滚轮动作赢过尚未执行的恢复，草稿和会话未知字段不变，失效轮次写入被原子拒绝。
- Apple M6、macOS 27.2.1，比较现有构建 142 与 143 的同一 12 轮夹具、876 DIP、一个热身及七对交错。同步加载／含后续布局的配对差 −3.264／−4.570 ms，净在用堆 +16,896 B（范围 −53,632～+176,656 B）。旧版定位停在会话顶部，新版定位到第七轮且那一屏少一个原生控件，不能据此推断同一视口的控件开销。只为已投影轮次记录文字起点，不测量所有轮次高度，不添加可见控件或常驻定时器。[AppKit 样本](native.json)
- Chromium 159.0.8154.6 对 12 轮同宽下相同视觉位置测量，七对同步／含三帧延迟中位差 −0.100／−22.100 ms，CPU −0.124 ms、V8 采样 −15,464 B；含帧耗时分布有正有负，可见控件数相同。[原型样本](browser.json)

## 复测

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_viewport_native/run.py --bridge "$bridge" --baseline 4b82c15a --pairs 7
node --test prototypes/ai-chat-v02/{reading-reopen,turn-fold,branching-return-fold,two-tables-viewport,form-viewport}-browser.test.cjs

mkdir -p artifacts/viewport-before
git archive 4b82c15a prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts | tar -x -C artifacts/viewport-before
node prototypes/ai-chat-v02/reading-reopen-performance.cjs \
  artifacts/viewport-before/prototypes/ai-chat-v02/index.html artifacts/viewport-browser.json
```
