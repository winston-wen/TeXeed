# AI 练习字段在回答和表格内的位置

macOS 0.6.21 构建 137，对照 KUMA 上 Windows 0.6.20（`2235abb6`）原版。复测同一份[合成练习表格与文本框数据](kuma-text.json)，不联网调用模型。

- 句内或表格内的多行标记显示为单行控件，仍按原 `textarea` 类型和字段标识保存。仅独占回答正文一行的多行标记保留行号和独立滚动。
- 句内普通输入框前的实际正文首字通栏 x56，输入框起点 Windows x150.24667、Mac x150.248；相邻正文基线距输入框顶 25 DIP。两态字段都为 36.5 DIP 高，普通边线 `#403838`，键窗口内焦点边线 `#569DE5`；捕获原生实际绘制验证。
- 表格从 x56 起。列的自然宽度是文字量（每个嵌入控件先按一个空格计字）加控件本身和 18 DIP 左右内垫，限制在 80–360 DIP，再按实际表宽同比伸展。孤立文本框随该列宽度变化，混排的文本框始终宽 120 DIP。在同一 KUMA 表格中，876 DIP 面板的独占框 Windows 437.68841、Mac 437.69112；520 DIP 面板 Windows 240.74、Mac 240.744。窄端表格实际可滚内容宽 Windows 420.74、Mac 420.744，均在 385 DIP 视口内。
- 独占框相对表格左边 x9；混排框相对左边 x67.248。三个框相对表格顶部分别在 y54、113.5、173，前后间距一致，WPF 从画面还原的三点分别是 53.997、113.497、172.997。行的 59.5 DIP 包括上下各 6 DIP、字段高 36.5 DIP、段后 10 DIP 与底线 1 DIP。读区仍是横向表格滚动的父容器；改变分栏后更新编辑器的实际宽度，不换掉焦点、已填值或主草稿。表格单元格自然宽度与实际拉伸宽度分开保存，避免收窄时反过来把旧拉伸宽度用作最小宽度。

回答正文里独占的**单行**框仍有段间差异。相邻正文基线相对于该框顶／底分别为 Windows −15.95／+32.177、Mac −30.125／+54.25。该项在[构建 138](../macos-ai-practice-paragraph-gap-20261207/)单独核对；选择控件和文件菜单也不在 137 内。

## 同机性能

Apple M6、macOS 27.2.1，同一 KUMA 合成表格、随应用打包的 IBM Plex Sans 字体，构建 136（`0c2968c1`）与 137 一对热身、七对交错。聚焦、编辑、缩栏，然后等 60 ms 复核；AppKit 内存为进程净在用堆，不是累计分配。测量按布局后的实际可见矩形计数。采用屏幕外的 AppKit 测试窗口，焦点状态可由探针控制；不把它当作原生桌面激活时延证据。

| 指标 | 136 中位数 | 137 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 进入字段和输入 | 10.856 ms | 10.297 ms | −0.661 ms |
| 聚焦、输入、缩栏同步 | 13.461 ms | 12.933 ms | −0.835 ms |
| 含延迟布局 | 74.884 ms | 73.814 ms | −1.039 ms |
| 进入编辑后的净在用堆 | 518,160 B | 518,192 B | −192 B |
| 含后续布局的净在用堆 | 213,024 B | 1,661,360 B | +33,888 B |
| 可见控件数 | 30 | 32 | +2 |

末阶段堆样本的配对范围为 −2,292,448～+2,128,960 B；分别取中位数与逐对相减的中位数不可互换。无字段编辑的单独缩栏样本也有跨零的约 2 MB 波动。同样流程只停用向 WindowServer 排序测试窗口，缩栏净堆配对中位增量缩至 71,728 B（48,368～104,320 B）；表格位置和可见控件差仍相同，说明不能把两百万字节级别的波动全算作表格布局分配。新版所见的输入字段包括先前落在视口外的「table-area」。字段变体不创建无用的多行编辑器。保留同样外观和行为、但额外复制并替换整份表格内容的诊断实现，端到端的净在用堆配对中位差为 +1,247,200 B；实际交付版改为批量更新原 TextStorage 内变化的段落属性，不重复复制表格文字。两批过程调度不同，不能把净在用堆的全部差值归于复制本身。数据见 [原生配对](native.json)、[整表替换诊断](replaced-storage.json) 与[不进入编辑器的复测](resize-only.json)、[不排序测试窗口的复测](resize-without-window-order.json)。

浏览器 Chromium 159.0.8154.6 同一表格字段聚焦、输入及 1000→720 宽度变化，等两帧。七对同步／稳定差为 0.00／−0.10 ms，CPU +0.007 ms，V8 采样分配 +8,664 B（−8,416～+25,368 B），可见控件 3→3。采样不含浏览器原生布局内存；[原型配对](browser.json)。

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_text_placement_native/run.py --baseline 0c2968c1 --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_practice_text_placement_native/run.py --baseline 0c2968c1 --resize-only
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue,composer-grid,branch-media,turn-revision}-browser.test.cjs

mkdir -p artifacts/practice-table-before
git archive 0c2968c1 prototypes/ai-chat-v02 | tar -x -C artifacts/practice-table-before
node prototypes/ai-chat-v02/practice-single-line-performance.cjs \
  artifacts/practice-table-before/prototypes/ai-chat-v02/branching.html \
  artifacts/practice-table-browser.json 0c2968c1 '.exercise input[aria-label="A 的 a"]'
```
