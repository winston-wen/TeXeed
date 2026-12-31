# macOS 0.7.182（443）追平清单

比较范围为上次合入的 068cfc9f 至 ff1d600c。bf83eb10 改动 Mac CI；之后五个 Windows PR 分别对应下表。共用提示词、Core、Markdown、聊天解析和公式库无改动。两端分别使用 [平台工程](../../docs/platforms.md)中的存储实现。验收基于隔离项目，原始截图和日志放在 artifacts/p182。

| Windows 基准及行为 | Mac 0.7.177 实现与缺口 | 实现与验证 |
| --- | --- | --- |
| f01e1a3d 公式直接输入，离开恢复，中文粘贴原样 | 仅转换上屏标点，未闭合数字按货币处理，源码跨行不足 | 正文与源码的合成按键、跨行、切换、失焦、中文粘贴通过。表格、第三方输入法待测 |
| 9c6df28c 普通编辑框使用系统光标 | CurrencyTextView 绘制独立粗光标，整理区另有实现 | 已删除普通光标覆盖层。窗口焦点与撤销通过，组合输入待测 |
| 9c6df28c 标签独立呼吸灯 | 有轮内灯，需核对后台处理和等待的存活期 | 待测多会话、中止、续答和原型 |
| cceef056 动图按延时、次数及局部画布播放 | 需核对静态图片缓存及放大路径 | ImageIO 合成。双主题编辑说明、缩放、局部恢复、有限循环、隐藏和卸载通过 |
| f2632cc2 列表退出后不影响下方公式 | Mac 解析器仍计入已关闭列表，另有容器剥离逻辑 | 两处只处理仍打开的列表项。Bridge 四种容器、AppKit 首帧和连续采样通过 |
| 5ace084e 玄凤图标 | 旧绿芽图标与独立打包脚本 | 已同步透明玄凤 PNG 和 ICO，待验安装及程序坞 |
| 5ace084e TeX 源码右键预览 | 已有标签预览及多入口定位 | 原生右键分别显示和重开 TeX 预览，Markdown 不显示入口，草稿和磁盘原文保留 |
| 5ace084e 行内代码各行字形中线和背景 | AppKit 排版独立 | 修复 TextKit 合并多行背景导致的缺行，双主题短行、折行、缩窄、选区、撤销通过 |
| 5ace084e 顶栏书签 | 有单独浮球及键盘遍历 | 待测搜索、跳转、快捷键及原型 |
| 5ace084e 项目目录身份 | 已有按目录恢复，需查写前校验 | 跨语言设备号、inode、出生时间一致。改名跟随，原路径替换后七类旧请求被拒绝 |
| 5ace084e 多窗口保存 | Mac 使用 JSON 会话和独立布局 | 进程竞争、草稿副本、批注及附件版本、布局冲突重开通过，待补多窗口 UI |
| 5ace084e AI 连接及恢复 | Bridge 和连接界面各自处理异常 | 待测临时失败、登录、分类提示、中止重试、旧数据 |
| 5ace084e 共用历史观察过滤失败记录 | Bridge 编译同一源码，需核实请求调用链 | 待测请求及压缩，不改变审计历史 |
| 5ace084e PDF 批注与改稿 | 已有分项探针，缺少完整链路实证 | 待测真实编译、撤销重做、跨入口重开 |
| 既有差异复查 | 上次首条排队耗时和分配波动，其他旧行为按本次实测补充 | 待复测 |

## 复测入口

从 macos 目录运行 bash scripts/ci-macos.sh 和 bash scripts/package-macos.sh。参照[上次记录](parity-177.md)、[阅读与编辑](../../docs/ui-layout-and-performance.md)、[会话](../../docs/ai-workspace.md)与[双端发布](../../docs/ci.md)。安装前检查主线及 PR 状态。

## Markdown 原生回归

参照 Windows 的 MarkdownFormulaTests、MarkdownInlineMathWordTests、InlineCodeInkTests 和 GifPreviewTests。Mac 在输入事件到达时检查当前第一响应者和单光标，已开始组词、粘贴及快捷键继续由 AppKit 处理。没有更改用户的输入源。编排完成前及源码模式可从 NativeAOT 读取代码与跨行公式范围。保留原公式定界符、正文和源码偏移。普通编辑框沿用系统插入点及节奏，行号焦点背景及回答整理光标各自保留。

同机样本使用 Apple M6、Swift 6.4.4、.NET 10.0.404、独立目录、离屏 AppKit 窗口。旧版取自 ff1d600c 的原构建，双方用相同探针和编译选项，交替顺序，第一对预热。时间包含布局和延迟更新。内存为 malloc_zone_statistics 净存活差，缓存释放会使其为负，不能作为累计分配量。两套新场景此前没有同口径历史成绩。

- [列表及代码](../tests/performance-baselines/macos-parity-182/markdown.json)五对。每次插入后查首帧及随后 20 次约 15 ms 间隔的排版。深、浅主题下旧版首个空格后均有中位 9 帧失去原公式，后两次各 20 帧。本版全部 0 帧，下文 y 始终 174.60 点。深色首帧中位耗时依次从 9.51、2.58、4.87 到 10.41、4.89、4.28 ms，浅色从 4.45、2.16、4.80 到 4.44、3.99、3.84 ms。第二次上屏旧版已退回源码，现版有公式排版。两边均有一个可见编辑控件，20 次测量完成的中位时间在 352 至 363 ms。深色三次净存活字节中位数从 149712、206352、24288 到 122912、173088、28496。截图检查 650 和 470 点宽度的长代码，第二行及后续行背景逐行绘制。
- [GIF](../tests/performance-baselines/macos-parity-182/gif.json)三对。256 × 128 三色图挂载至首帧截图，深色中位 255.66 → 253.27 ms，净存活 9750864 → 9873808 字节，增量约为一个 RGBA 画布。浅色 262.90 → 259.00 ms，772528 → −94560 字节，受缓存释放影响。可见编辑控件均为 1。旧版说明编辑期间只有首帧，新版按顺序循环。两像素局部帧设为重复一次，验证像素状态 0、1、2、0、1、2 后停止。
- 预览在 Markdown 中用 ⌘+单击，Ctrl+单击保留系统右键菜单。普通图片与动图复用缩放窗口。ImageIO 的循环计数含首轮。正文只在画面绘制时登记下一帧更新区域，缩放窗口复用画布及计时，解码完成后在普通和模态运行循环提交。

下列命令中的旧版路径指向隔离保留的同基准构建。去掉 --previous 及其参数可只做功能检查。

~~~sh
t=tests/TeXeed.Mac.Tests
bridge="$PWD/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
previous="$PWD/artifacts/p182/base.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
export TEXEED_CI_SWIFT_BATCH=1
python3 "$t/parity_182_native/run.py" "$bridge" --previous "$previous" --rounds 5 --output artifacts/p182
python3 "$t/parity_182_native/run.py" "$bridge" --previous "$previous" --probe GIF --rounds 3 --output artifacts/p182
python3 "$t/markdown_project_workspace_native/run.py" --bridge "$bridge" --directory
~~~

## 目录、保存与恢复

运行 tests/TeXeed.Mac.Tests/workspace_safety_bridge.py，参数为 Bridge 路径。它与 directory_workspace_bridge.py 均在独立目录操作。两份同源保存并行，首次成功后下一份收到原文已变化提示。移动目录并在原处复制相同内容与索引，旧打开、保存、编译、创建、改名、设置标题和草稿请求均失败，新目录内容没有变化。写入锁只协调 TeXeed 进程。外部程序在最后一次核对和实际写入之间移动目录仍有时间窗口。

布局以目录身份命名，保存在应用数据目录 reading-history 下，旧偏好设置可继续读取。布局代次不同时保留先写入的记录，该窗口之后的布局写到 conflicts 下独立 plist。隔离测试验证连续两次冲突写入、原布局重开和改名重定位。聊天沿用 Mac 的笔记本锁，草稿以该编辑器最后一次确认的文字作比较。关闭冲突草稿时保留独立只读会话和未选中的普通待发材料。引用、附件内容或受保护来源不匹配时保留窗口，避免静默合并。测试覆盖重复回执、修改同一批注和上传材料。

原生队列测试首次暴露普通发送完成后旧文字基准残留。现在发送回执与排队保存均推进编辑器自己的比较基准，未替换编辑框的历史刷新不修改该基准。完整本机 ci-macos.sh 复测通过。
