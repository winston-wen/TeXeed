# AI 会话导航和下游弹层

macOS 0.6.21 构建 126。[KUMA 原版数据](../windows-ai-composer-2235abb6/branch-navigation.md)。导航的三个控件按窗口右、左、左停靠，行下保留 4 点。禁用时保留边界、不命中；紧凑分栏先收缩末个左侧项，不盖住右停靠的会话关系。「下游会话」使用非激活子面板；单击打开时焦点留在触发按钮，按方向键或按住条目后进入条目，此后 Esc 才关闭并还给触发钮。选择条目、上游回源及双击关系节点最终都回工作区主窗口。回源定位不夺正文或输入框焦点。原型同步导航及关系图，保留已有本地会话、草稿和历史批注入口。

AI 栏 876×727：AppKit 导航停靠容器 `(20,7,842,25.5)`，阅读视口 `(8,39.5,832,566.5)`，搜索打开后 `(8,77.5,832,528.5)`，关闭后复位。来源文字中心在视口 y=283.25（KUMA 283.355）。单项和双项弹层大小 118×36／118×61 为离屏探针经 AppKit WindowServer 对齐后的外框，和 KUMA 35.24／60.48 的高差分别为 0.76／0.52；内部第一项实测 `(5,5,108,25.24)`。原型正常栏宽检查导航四层几何、焦点与搜索，240 点宽检查按钮互不相盖。原生用真实 AppKit 鼠标事件检查按下、松开与会话切换，同时覆盖键盘、圆角命中及草稿复读。关系图在原型测试中另覆盖单击、双击和有环布局；现有原生图、书签浮层不改布局。

macOS 上可从用户专属应用资料目录 `~/Library/Application Support/TeXeed/Fonts/WindowsUI/` 直接读取用户提供的 `segoeui.ttf` 和 `msyh.ttc`，不注册系统字体、不随包发布；缺少时使用可用字体。对 KUMA 私下传来的文件核对 SHA-256 后，原生测试实际从 Core Text 排字中取得 `SegoeUI` 与 `MicrosoftYaHeiUI`。

## 性能

Apple M6、macOS 27.2.1，Release 探针，隔离五会话、每个会话 25 段。对相同夹具先预热一对，构建 125（`d7d6ca96`）与构建 126 交错记录七对。旧版从旧菜单命令直接选择；新版操作实际面板、键盘及鼠标。搜索往返含打开和关闭各 75 ms 的实际排队；表中减去这 150 ms 固定等待。堆是净在用量，不是累计分配。

| 指标 | 构建 125 中位 | 构建 126 中位 | 配对差中位 |
| --- | ---: | ---: | ---: |
| 初次挂载同步 | 39.02 ms | 38.93 ms | +0.22 ms |
| 首挂至分支往返后净堆 | 9,959,120 B | 10,632,448 B | +659,088 B |
| 搜索开合含排队 | 25.29 ms | 22.77 ms | −3.47 ms |
| 搜索开合净堆 | 1,002,032 B | 924,256 B | −76,768 B |
| 工作区内实际可见 NSControl 数 | 24 | 21 | −3 |

两次单独、非配对反事实：改用现有可用字体时分支往返后净堆中位 10,560,080 B；保留匹配字面但不实际打开弹层、直接执行条目时为 10,155,632 B。增长的大头与实际创建、使用和关闭子面板的路径相关；字面文件增加约 72 KB，余量含主导航及采样波动。弹层关闭后不在主窗口的子窗口列表；本方法不能证明剩余内存都是必要成本。未覆盖全量 WPF 集成、真实模型或所有网格。构建 125 是当前相同夹具可复核的旧基线。

[原生几何](native-geometry.json) · [配对样本](native-paired.json) · [缺少专用字面](native-no-transferred-fonts.json) · [不实际打开弹层](native-no-popup.json) · [原型几何](browser-geometry.json)

```bash
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_branch_navigation_native/run.py --bridge "$bridge" --baseline d7d6ca96 --pairs 7 --output artifacts/macos/branch-navigation
node prototypes/ai-chat-v02/branch-navigation-browser.test.cjs
```
