# AI 草稿中的按词键

## 场景

[按键与期望值](words.json)按 KUMA 的 Windows 0.6.39（300c159f）深色原生 WPF 结果整理。每组使用独立输入框。start、length、expected 中的起点与长度按 UTF-16 计数，Windows CRLF 在 AppKit 与浏览器夹具中换为 LF。每个按键都有 Ctrl 修饰，Undo 为 Ctrl+Z。未单列文字时应保持原文，null 表示 Windows 的这次撤销只核对恢复的文字。literal 额外检验 Mac 输入 ASCII 引号、双连字符和三点时不会自动改写草稿。

- mixed 逐步前进到末尾再后退，覆盖汉字、英文、数字、连续空格、下划线、连字符和中文标点。extend 先向右扩选三次再回退两次。backwards 和 forwards 各连续删除 14 次后撤销一次。
- symbols、han、lines、tex、unicode、operators、quotes、tabs、scripts 分别检查标点连写、中英文相接、缩进与空行、TeX 命令、表情与组合重音、运算符、撇号、Tab 及多种文字。operators 中的 `&amp;` 是五个字面字符。边界依据这些实际停靠点归纳，未穷举 Unicode。
- 选区 [1,6) 两种删除键都只删除该范围。向左移动从选区左侧取目标，向右从右侧取目标。起始端恰在目标方向的边界时就地收起。
- scrollWrap 是连续 1100 位数字，560 × 727 的面板中实际文字区 426 × 60，20 个显示行。scrollLines 和 scrollTall 的 12 行均为 aaaa bbbb，分别实测 60、100 点高视口。两端从末尾 Ctrl+Home，再前进到末尾、后退到开头。KUMA 两次稳定采样间未发现回弹。按词滚动时，按插入符盒与编辑区上边距计算触发点，向移动方向留四分之一视口。该规则由两档高度的实测结果归纳。

## 验证

运行 [AppKit 探针](../../TeXeed.Mac.Tests/ai_composer_undo_native/run.py)，传入 --words、--bridge 和 --output。探针通过窗口派发按键，检查选区、草稿、落盘、焦点和另一栏草稿。先保留旧版自动替换后的插入结果，再用原文比较导航。自动替换还可能在插入回调之后触发，因此也逐键核对原文。滚动组在普通功能复测中每次派发后额外等 120 ms。测试环境为 2× 屏幕，原生偏移容差 0.251 点。窗口内派发不覆盖桌面环境截获按键的情形。浏览器复测使用 [原型测试](../../../prototypes/ai-chat-v02/composer-undo-browser.test.cjs)。

## 计时

使用 --pairs 7 交替运行 296（6030d7ea）和候选程序，先预热一对。两组探针均用 Swift 5、-Onone 编译，共用 296 桥接程序。每次按键后等待 8 ms。可能修改文字的操作结束后至少等 380 ms 并核对实际写入。净在用堆含缓存分配和回收，不能表示累计分配。部分采样与本机低优先级的 PDF 探针编译或 Chromium 测试同时进行。旧版的 Ctrl+左右键常跳至整行边界，Ctrl+Backspace 只删单字，Ctrl+Delete 在该测试里未删除。两版按键相同，工作量不同。

[初测](initial-performance.md)用 620 点宽的左栏，未加入三个滚动组。[完整测量](performance.md)将两栏都设为 560 点。该组按词场景首次测量。

## 浏览器

[初测](initial-browser.json)与[复测](browser.json)用同一份 Chromium 页面、560 × 727 视口和 KUMA 按键。每对交替加载 6030d7ea 与当前版本，预热一对再测七对。每个数组依次为操作全程毫秒（含最后两帧）、TaskDuration 增量毫秒、JSHeapUsedSize 净增字节、可见元素数、与预期不符的按键序号、强制垃圾回收后的净增字节。每组开始前和结束计时后均请求回收。

对连续 ASCII 直接步进，对组合字符和代理对使用 Intl.Segmenter。跳到末尾时复用滚动区域高度。scrollWrap 的主线程配对差中位数由 +11.08 ms 降至 +1.35 ms。复测该组堆差 +310,860 B，回收后 +540 B。首个 mixed 组回收后差 +53,116 B，包含首次执行新增分词、正则及选区操作的成本，未跟踪分配调用栈。其余三组回收后差为 backwards −11,120 B、forwards +3,880 B、scrollLines +8,824 B，可见元素数均相同。

forwards 包含 14 次 Ctrl+Delete 和一次撤销，旧版没有逐次修改文字，主线程中位数 20.73 ms。新版执行实际删除、编辑区重排、保存和撤销，中位数 144.31 ms，backwards 为 146.81 ms。两组均检查各步文字和最终一次撤销结果。

## 发布复测

[296 原生按键](296.json)与[297 发布桥接复测](297.json)中，inserted 为插入后读到的文字，ranges 依次记录选区，edits 仅在文字变化时记录从 0 开始的步骤与全文，saved 为落盘草稿。297 的 23 组共 417 步均通过，焦点及另一栏草稿保持不变。滚动组分别等待 8 ms 和 128 ms，两次测得的文字、选区及滚动位置一致。

[PDF 与会话 12 次快速切换](pdf.json)另用多页文稿检查切回后的预览位置，包括后台预览被强制翻回首页的情形。
