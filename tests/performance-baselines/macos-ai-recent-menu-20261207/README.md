# AI 菜单：最近会话

[KUMA 的 WPF 正式版实测](kuma.json)来自 0.6.20 `2235abb6`、192 DPI 的深浅主题运行。八条合成会话安排了最后更新与最后发送顺序不一致、15 字边界、组合家庭 emoji、仅草稿和空会话。菜单显示最近发送的五条，然后是分隔线与管理入口。KUMA 上一级向下、二级向右；二级 303.39×179.68 DIP，菜单行高 27.78。实测五条均在悬停后显示两行提示；配置的延时为 1,000 ms。二级打开后，Esc 逐级退出，先到「AI 历史」、再到「AI」、最后回到源码；点菜单外输入框一次关闭两级并进入该输入框。选最近会话时按下只聚焦菜单项，松开才切换，最后焦点为主窗口。

AppKit 保留 macOS 系统菜单栏及其原生文字、定位和跟踪，不在窗口中复制一层。原生探针从实际系统菜单树取项，验证跟踪回调期间异步改名不会替换现有条目、关闭后再应用新标题、实际命令调度切换到正确工作区和主窗口焦点。没有用模拟 AppKit 回调证明系统外框尺寸、三级 Esc 或系统实际提示延时；这些与原型的浏览器验证分开记录。原型实测应用内菜单按键、鼠标和约一秒悬停。

## 复测入口

- `python3 tests/TeXeed.Mac.Tests/ai_recent_menu_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/recent-menu --baseline a494f832`。真实 TeX 项目和菜单命令均在临时目录启动，桥接改名只涉及夹具，不连模型。
- 生成原型后运行 `node --test prototypes/ai-chat-v02/ai-recent-menu-browser.test.cjs`。配对模式设置 `TEXEED_RECENT_MENU_BASELINE` 和 `TEXEED_RECENT_MENU_REPORT`，分别指向旧版页面和 JSON 输出路径。

## 相同夹具的构建 153 → 154

首对预热弃用，后七对交错。原生冷开包括读取项目及会话簿；跟踪窗口含故意安排的 320 ms／240 ms 观察时间，差值不等同于菜单绘制时间。两端的堆数是进程净在用量的样本，不代表累计分配或外部进程用量。

| 指标 | 成对差中位（154 减 153） | 范围或说明 |
| --- | ---: | --- |
| AppKit 项目打开至最近菜单可用 | +1.096 ms | −120.076 至 +90.287 ms |
| AppKit 跟踪期间刷新／两次刷新稳定 | +4.085／+24.023 ms | 两项范围跨零；新版本七对均保住原条目 |
| AppKit 净在用堆 | +63,568 B | −589,504 至 +696,016 B |
| AppKit 可见菜单项（含分隔线） | 0 | 两版均 7 |
| Chromium 开两级菜单同步／稳定 | +0.100／−0.100 ms | 两项范围跨零 |
| Chromium 菜单净在用堆 | +912 B | +476 至 +13,356；五条分别保存提示的两项文字，三个截断标题各多一个省略号容器；使用委托事件与共用提示，不逐行常驻计时器 |
| Chromium 可见命令 | 0 | 两版均 6 |

AppKit 实际菜单项的家庭 emoji 来自 `NotoColorEmoji` 的 COLR 字体，不含 sbix 或 CBDT 位图表。原型使用同一款矢量字体。系统工具提示本身由 macOS 绘制。

[AppKit 逐对原始样本](appkit.json) · [Chromium 逐对样本及实际坐标](chromium.json)。
