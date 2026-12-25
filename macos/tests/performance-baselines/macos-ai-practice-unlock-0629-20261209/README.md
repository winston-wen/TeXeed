# AI 练习的解锁提示

Windows 0.6.29 正式版 `0717344` 在 KUMA 隔离桌面的真实 WPF 主窗运行。AI 面板为 876×727 DIP，屏幕为 192 DPI。输入通过独立按键消息投递。Space 按下显示按压状态，松开才触发命令。Enter 按下即执行。按住 Space 时用 Esc 关闭，再松开 Space，锁定和历史均保留。[KUMA 读数](kuma.json)

提示在源框左下方。标签和按钮水平排列，外边框包住整行。单行的提示为 208×40.5 DIP，多行为 208×43 DIP。按钮和标签分别从 28.5 和 22.5 DIP 增至 31 和 25 DIP。上下各有 5 DIP 内容边距及 1 DIP 边框。Windows 滚一格时，正文和源框移动 48 DIP。源框滚出视口后，提示仍保留打开时的屏幕坐标。

Windows 多行提示以 81 DIP 高的 `TextBox` 为锚。同级行号和文本框由 `Grid` 持有，1 DIP 外边框包住二者，整框高 83 DIP。提示相对外边框左上角为 `[18, 82, 208, 43]` DIP，打开到解锁后重新进框期间输入框和两级容器位置不变。构建 208 以带行号的外框为锚。构建 209 与浏览器原型改为在内层文本视口下方定位，测试同时核对外框和内层的坐标。

AppKit 用离屏主窗测试真实应用事件的按下与松开。文本源的原生焦点一直在主窗。Esc 从解锁命令回到单行或多行框，Tab 可重开；从锁定单选的命令按 Esc 回到工作区根，已选项保持。成功保存后关闭提示并交还焦点。测试桥可阻塞解锁写入并模拟失败，此时按钮先停用，失败后恢复原入口，重试成功后只留下新的开放状态，原提交和独立草稿原样保存。另用延迟公式验证取消、排版失败和成功，字段位置连续 15 帧漂移约 0.125 点。[原生功能记录](native-functional.json)

浏览器原型用相同的菜单几何和输入阶段，验证单行、多行、单选返回焦点及历史存储。功能回归另覆盖长会话阅读区、解锁队列和判题后再次提交。

## 复测

原生在 Apple M6、macOS 27.2.1，用相同桥接器和 900×700 点的 14 轮夹具，对比构建 207 与 208。预热一对，交错测量七对。计时和净在用堆覆盖打开、命令、可靠保存和延后的定位。浏览器以 1000×800 视口运行七对，计入取消、重开、确认和两帧等待，同时记录主线程任务和采样分配。[原生样本](native-performance.json) · [浏览器样本](browser-performance.json) · [更早的 134／135 历史快照](../macos-ai-practice-unlock-focus-20261207/README.md)

同机用相同桥复测历史构建 134。与 134 相比，208 的打开并执行、存盘、含延后布局的配对中位差为 +1.75、+22.61、+24.89 ms，净在用堆 +162,512 B，可见输入仍为 2。构建 134 使用 `NSPopover`，构建 135 改用独立 AppKit 辅助窗时测到约同量级的堆增量。当前 207 至 208 的堆差为 +560 B。两组历史和当前对照的耗时差未按桥接进程和界面刷新分别归因。浏览器在标签行高微调前后的两次配对中，计入两帧的墙钟差方向相反，主线程差分别为 +0.23 ms 与 +0.02 ms。[历史七对样本](native-historical.json) · [浏览器初测](browser-initial.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_practice_unlock_native/run.py --bridge "$bridge" --baseline 7852c91b --cases keyboard-space keyboard-enter cancel fail success --pairs 7 --output artifacts/practice-unlock
node --test prototypes/ai-chat-v02/{forms,form-viewport,form-unlock-queue,forms-grading,form-grading-queue}-browser.test.cjs
```

浏览器性能脚本接收原型改前和改后的 `branching.html` 路径，以及输出文件。原型 HTML 从各自版本的目录加载其 CSS、脚本和字体。[浏览器复测入口](../../../prototypes/ai-chat-v02/practice-unlock-performance.cjs)

构建 209 的多行原生对照用 `--baseline 54aa4faf --measure-multiline --pairs 7`。两端同用以空多行框为目标的已排版夹具，纳入文本框、选项与可见辅助控件。浏览器同用多行框取消并重开的轨迹。[209 原生功能](native-b209-functional.json) · [原生初测](native-b209-multiline.json) · [原生复测](native-b209-multiline-repeat.json) · [浏览器初测](browser-b209.json) · [浏览器复测](browser-b209-repeat.json)
