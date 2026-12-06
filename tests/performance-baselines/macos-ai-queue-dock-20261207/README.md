# 待处理消息区

macOS 0.6.21 构建 130；[KUMA 正式版对照](../windows-ai-composer-2235abb6/queue-operations.md)。待处理区在主编辑框同一栈、置于编辑框上方；标题、独立纵向列表、行以及行内右停靠按钮各自管理一层间距。主输入框与底栏不随队列长度移动。排队命令用字体轮廓和矢量边框，左标签单行省略。在有溢出时才显示列表滚动轨，阅读区的轨道与队列分离。

在 876×727 点面板测量一条、两条和一条暂停的队列。输入框始于 `(21,607,840,81)`。用同一夹具复测 390 点窄窗，全部按钮可见，输入框行号和独立草稿仍在。原型中的页面试验栏另占高度，纵向位置对照编辑框上边而不是页面顶边。

实测移到队首、队尾的无操作焦点、Tab 从右向左遍历、向上／向下交换、原位编辑和保存、暂停后继续、正在发送的引导禁用删除、旧版未知交接、离开与重开。合成会话先从阅读区顶部开始，原轮引导交接和可靠完成都不移动视口；自动派发与手动恢复在第一个流片段前已进入新轮。保存独立草稿和可靠队列身份后，在用户显式继续之前不重发。原生使用回环假端点，原型使用本地回放。

## 复测

```bash
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_queue_native/run.py "$bridge" --output artifacts/macos/queue
python3 tests/TeXeed.Mac.Tests/ai_queue_native/run.py "$bridge" --steering --output artifacts/macos/queue-steering
python3 tests/TeXeed.Mac.Tests/ai_queue_native/run.py "$bridge" --benchmark f01f60d6 --shared-bridge --rounds 7 --output artifacts/macos/queue-benchmark
node --test prototypes/ai-chat-v02/composer-queue-browser.test.cjs prototypes/ai-chat-v02/composer-grid-browser.test.cjs
```

在同一套桥和合成手记上交错测量构建 129（`f01f60d6`）和 130。独立回环响应受进程启动、桥接磁盘保存和 25 ms 探针采样间隔影响。内存指在用堆净变化，不是累计分配。

### 性能配对

Apple M6、macOS 27.2.1，Release 探针；两对热身后七对交错，两个版本调用相同的未改动桥。原先独立框架构建的桥产生过一次自动交接配对差 +52.71 ms，使用同二进制重测后为 −5.20 ms。未调阈值。可靠落盘前后都保留在测量窗口内。

| 指标 | 构建 129 中位 | 构建 130 中位 | 配对差中位 |
| --- | ---: | ---: | ---: |
| 首次加入待处理项 | 544.22 ms | 544.06 ms | +0.64 ms |
| 首次加入的净在用堆 | 1,541,040 B | 915,024 B | −615,520 B |
| 两条待处理时的可见控件 | 47 | 37 | −10 |
| 成功上移 | 274.53 ms | 269.17 ms | −6.37 ms |
| 编辑并保存 | 269.10 ms | 270.60 ms | −0.56 ms |
| 自动派发：上轮假流结束至新问题出现 | 702.44 ms | 696.70 ms | −5.20 ms |
| 手动恢复：点击至新问题出现 | 579.80 ms | 568.62 ms | −9.86 ms |

用有限的行容器替代多层自动布局和重复创建，未显示消息时不分配队列面板。自动派发成对差范围 −109.3～+77.0 ms，只有新版本同时实现异步结果到来前的显式定位。空闲可见控件中位数均为 23。新旧各自每次的数值与环境见[配对样本](performance.json)；浏览器文档位置见[原型几何](browser-geometry.json)。

### 实际几何与字形

AppKit 的最外框由系统按 0.5 点对齐，待处理区的一条、两条和暂停样本分别为 `(21,557.50,840,49.50)`、`(21,535.50,840,71.50)` 和 `(21,552.50,840,54.50)`。以内层的下边辅助线对齐后，标题、列表和各行的原点与 KUMA 表中相同；暂停按钮为 `(794,557.42,64,21.29)`。旧版行向内缩 10 点，高 16 点。以实际截图在 2× 测边：标题从 x21 开始（旧排版还叠加了 2 点输入型文本控件内缩），新版一／二行标题首个像素 y565.5／543.0，KUMA 为 565.5／543.5；首字符排队标签为 x21，行内 y 相差半点以内。两端对笔画边缘的抗锯齿覆盖像素数不同。对照原生项目中的 72 段正文，旧版自动派发和继续时偏移仍是 0，新版在新问题出现时已达 3885.5／3960.5 点；同轮引导仍为 0。

[新原生几何](native-geometry.json) · [原生构建 129 几何](native-previous-geometry.json) · [原生同轮引导](native-steering.json)
