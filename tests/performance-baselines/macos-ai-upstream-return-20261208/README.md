# AI 上游会话的回源定位

在 479 DIP 宽的 KUMA 主窗口会话栏中，通过「↑ 上游会话」回到 33 段长答复的第 17 段。WPF 暖载入将来源首字符的前向插入点框顶部对齐视口中线，字形基线在中线下 18.450 DIP。在 0、750、1500 ms 均得到相同坐标。读取提示为空，原有选区和两边草稿保留。两次冷载入分别从已保存和已清除的视口位置开始。初次滚动到 870.325 DIP 后，WPF 重排将滚动总长从 3490.140 改成 2326.760 DIP，最终偏移为 580.217 DIP，来源首字低于视口底边 19.753 DIP。 [KUMA 实测](kuma.json) · [共同夹具](../../performance-fixtures/ai-upstream-return.json)

Mac 在 478.5 点宽的会话栏重放同一来源和操作。构建 195 冷载入先按 490 点高的视口定位，读取提示收起后视口增高至 508.5 点，来源偏高。构建 196 在待定位的冷载入中先收起提示，再用来源行的实际字形基线计算首字符位置。冷、暖载入均把来源字形基线放在稳定视口中线下 18.450 点，符合 Windows 暖载入的读数。首字符边缘对齐中线，首次出现、750 和 1500 ms 三次读数相同。暖载入保留独立选区，冷载入保持无选区，两端草稿保留，AppKit 项目主窗口持续拥有键盘焦点。KUMA 暖载入首样本仍在刚按下的上游按钮，之后焦点也在主窗口。公式和媒体沿用各自的定位框。

AppKit 探针在 Apple M6、macOS 27.2.1 使用带 IBM Plex Sans 的原生窗口、同一 TeX 编译结果和保存的两条会话。用构建 195 `f542974c` 与候选各热身一次，再在新进程交替运行七对。每次执行原生导航按钮的 action，记录同步派发、首次可读正文、稳定后可见控件和 malloc 净在用字节。首次可读正文的条件按 25 ms 间隔检查。750 和 1500 ms 采样包含这段时间内延迟执行的布局与清理。净在用字节会受系统缓存及释放影响。 [AppKit 样本](appkit.json)

原生可见控件均为 21。冷载入的派发和首次可读时间配对中位差分别为 +0.580 和 −82.320 ms，后者在 −284.246 至 +251.132 ms 间波动。首次可读和稳定后的净堆配对中位差分别为 +26,768 和 +6,592 B，两项单对测量均有增有减。只有待回源的冷载入会显式完成一次视口布局。暖载入派发和首次可读时间配对中位差为 +0.940 和 +0.948 ms，首次可读和稳定后的净堆差为 −23,104 和 −11,616 B。源码显示暖载入新增一次现有行的字形基线查询，采样无法独立量出该步成本。

Chromium 159 使用 479 × 795 px 视口，测同一 DOM 按钮的同步执行、两帧后的墙钟时间、主线程任务时间和 V8 采样分配。两次热身后交替七对，可见控件均为 18，正文首字框距中线均为 −0.375 px。同步时间和主线程时间的配对中位差分别为 −0.100 和 +0.057 ms，两帧墙钟为 +5.700 ms（−6.100 至 +8.900 ms）。采样量配对中位差 −27,704 B（−120,148 至 +142,508 B）。页面选区和草稿通过独立的真实点击复测。 [Chromium 样本](chromium.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
runner=tests/TeXeed.Mac.Tests/ai_relations_native/run.py
mkdir -p artifacts/upstream-before
git archive f542974c src/TeXeed.Mac/Sources/TeXeedMac prototypes/ai-chat-v02 | tar -x -C artifacts/upstream-before
python3 "$runner" --bridge "$bridge" --record-upstream --output artifacts/upstream-before \
  --sources artifacts/upstream-before/src/TeXeed.Mac/Sources/TeXeedMac
python3 "$runner" --bridge "$bridge" --output artifacts/upstream-after
# 交替用 --probe 指向各输出目录中的 TeXeedRelationsProbe，基线同时传 --record-upstream。
node --test prototypes/ai-chat-v02/upstream-return-browser.test.cjs
TEXEED_UPSTREAM_BASELINE=artifacts/upstream-before/prototypes/ai-chat-v02/index.html \
TEXEED_UPSTREAM_EVIDENCE=artifacts/chromium-upstream.json \
node prototypes/ai-chat-v02/upstream-return-browser.test.cjs
```
