# AI 练习附件按钮、菜单和文件选择器

macOS 0.6.21 构建 140。对照 [KUMA 原版 0.6.20（2235abb6）](kuma-file.json)，Ristretto、192 DPI、876×727 DIP 的合成对话。Windows 不在其他主机运行。

- 附件按钮在正文行内占自身大小及左右各 3 DIP 外边距。按钮 1 DIP 边线、4 DIP 圆角，内横垫 8、竖垫 2；18 DIP 正文合成字体。合成标签「合成证据 · 添加附件」的 KUMA x 为 207.24667，框为 176.36×29.4，Mac 为 x207.248、176.364×29.4。Mac 捕获得到透明底及展开时的 `#4B4242`。未改变附件计数、提示路径、已提交／待发送／上次提交的不同状态及锁定。
- 菜单用 130×85.72 点的矢量辅助窗，跟随点击点向右下展开，屏幕空间不足时避让。左右及上下内容起点距外框 5 点，三个命中行各 120×25.24 点，顺序为上传文件、引用文件、引用文件夹。行内保留 20 点空图标槽与 8 点文字前垫。初始无高亮；源按钮保留原生焦点，菜单逻辑选择仅在导航后出现。
- 选择命令后菜单先关闭，再交给主窗拥有的原生选择器。上传和引用文件允许多选，引用文件夹单选；取消不改附件和草稿，返回该按钮。AppKit 上实测三种原生 sheet 的父窗和取消后的第一响应者，并复核选择菜单项引发的请求种类。系统选择器的外观由 macOS 提供，不复刻 Windows 文件浏览器；用途文案同时设为标题和 AppKit 可显示的说明。
- Mac 和浏览器的菜单按 Esc 返回按钮。KUMA 的私有桌面没进入 WPF 菜单模式，Escape 未关闭，不把该结果当作普通 Windows 桌面的行为。KUMA 原版上传选择器实测取消回源，未实测引用文件与引用文件夹系统对话框的取消。
- 原型同步指针定位、三行矢量菜单、关闭与焦点。浏览器取消使用输入的 `cancel` 事件验证，不能代替原生系统选择器测试。桥的独立回环夹具覆盖附件状态切换、上传快照、路径引用、取消勾选、提交/解锁与重开。

## 同机性能

Apple M6、macOS 27.2.1。构建 139（`88e370c0`）使用实际旧 NSMenu，与 140 的自有矢量菜单在同一屏幕外 AppKit 窗口、同一指针位置交错七次。打开由旧 NSMenu 的打开通知或自有窗已建立标记；两端均在约 25 ms 后关闭，再等 60 ms 校正。旧菜单在自身跟踪循环内由计时器关闭。AppKit 数据为进程净在用堆；不用于推断系统前台切换时延。

| 指标 | 139 中位数 | 140 中位数 | 配对差中位数 |
| --- | ---: | ---: | ---: |
| 放入练习：同步 | 25.545 ms | 24.223 ms | −1.427 ms |
| 放入练习：净在用堆 | 2,365,984 B | 2,191,072 B | −149,952 B |
| 菜单打开 | 17.639 ms | 2.341 ms | −15.308 ms |
| 菜单打开到关闭（含停留） | 38.869 ms | 29.785 ms | −9.086 ms |
| 开合后含延迟校正 | 101.248 ms | 91.627 ms | −10.379 ms |
| 菜单开合净在用堆 | 1,138,000 B | 190,048 B | −942,336 B |
| 关闭后可见主界面控件 | 25 | 24 | −1 |

辅助窗在用户第一次打开时才创建，随后在同一字段复用。显示期间才监听鼠标和键盘，菜单关闭后摘除；改宽不重复构造菜单。见 [AppKit](native.json)。

Chromium 159.0.8154.6 七对点击与 Esc，开合后各等两帧；打开、完全结束的配对差分别 −0.10／+0.40 ms，CPU +0.138 ms，V8 采样净分配 +26,816 B（−31,728～+80,248），菜单三行均可见。见 [浏览器测量](browser.json)。

```sh
python3 tests/TeXeed.Mac.Tests/ai_practice_file_menu_native/run.py --baseline 88e370c0 --pairs 7
python3 tests/TeXeed.Mac.Tests/ai_practice_bridge.py
node --test prototypes/ai-chat-v02/{forms,forms-grading,form-viewport,form-unlock-queue,form-grading-queue,composer-grid,branch-media,turn-revision}-browser.test.cjs

mkdir -p artifacts/practice-file-before
git archive 88e370c0 prototypes/ai-chat-v02 src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf | tar -x -C artifacts/practice-file-before
node prototypes/ai-chat-v02/practice-file-menu-performance.cjs \
  artifacts/practice-file-before/prototypes/ai-chat-v02/branching.html artifacts/practice-file-browser.json
```
