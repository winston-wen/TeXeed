# AI 会话历史管理标签

Windows 基准为 KUMA 的正式 WPF 0.6.20 `2235abb6`，192 DPI。使用深、浅主题和 876、450 DIP 的历史宿主宽度，客户区高 727 DIP。结果为 [kuma.json](kuma.json)。Windows 名单用随机合成 ID；Mac 和原型保留相同标题、发送日期、问题、回答和未送出草稿，按索引用固定 ID 表达。[共用夹具](../../TeXeed.Mac.Tests/ai_history_workspace_native/fixture.json)；未读个人对话及未发模型请求。

- 搜索框、搜索按钮、批量工具条、提示、列表和分页分别在自己的容器内停靠。15 行可见，首行是打开中会话，「已打开」占独立列；没有窄栏横向剪掉操作按钮。标题长时显示省略号。
- 双击第 07 条只进入行内改名，选中全文；取消和提交分别验证。参照版提交钮的外框宽 30 DIP，13 点左右外加边线使内容槽只有 2 DIP。与显示原版的状态一样，命中和无障碍名称仍覆盖整枚按钮。
- 搜索 `needle42` 查标题、问题和回答共四条，不查未发送草稿；过滤到零条时原来选的三条仍在。打开中的会话不能勾选。原版直接删除明确勾选的第 08 条，鼠标松手才执行，未另开确认窗口。原生、原型只对合成测试数据执行删除。
- AppKit 测量实际容器、前后 Tab、改名选区与窗口焦点；Chrome 使用真实鼠标／键盘，从历史菜单进入。现有 75 条 AppKit 验证另测缩放时的分页锚点、保存改名和草稿。KUMA 的精确字族未记录；两端坐标、视觉色值和键盘路径不等同于逐字像素验证。

## 复测

- `python3 tests/TeXeed.Mac.Tests/ai_history_workspace_native/run.py --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --output artifacts/macos/history-workspace --baseline 0067d4d9`。同一台机器分别冷开，每侧使用独立数据库和临时用户目录；首对预热，后七对交错，新旧使用同样的采样点。进入和删除都含实际桥接等待，右栏排版延迟计入稳定时间。默认 malloc 区净在用量包含原生控件与测试探针，不含桥接进程，也不是累计分配。可见控件按 AppKit 视图树计数。
- `python3 tests/TeXeed.Mac.Tests/ai_history_bridge.py --native artifacts/macos/history-legacy`。验证 75 条会话虚拟分页、跨项修改和关闭会话保护。
- `python3 prototypes/ai-chat-v02/build.py && node --test prototypes/ai-chat-v02/history-workspace-browser.test.cjs`。浏览器配对用 `TEXEED_HISTORY_WORKSPACE_BASELINE` 指向旧 `index.html`，用 `TEXEED_HISTORY_WORKSPACE_REPORT` 保存 JSON。可见数量为搜索四条时的可见操作和行内控件；性能夹具不会删除内容。

## 构建 152 → 153 的同机样本

| 指标 | 成对差中位（153 减 152） | 配对差范围／说明 |
| --- | ---: | --- |
| AppKit 冷开至首屏有结果／含延迟布局 | −5.782／−7.060 ms | 两项范围跨零；耗时含进程启动 |
| AppKit 键入标题／提问／回答匹配词至四条结果 | −27.494 ms | −132.719 至 −15.288 |
| AppKit 删除后稳定 | −19.548 ms | −98.790 至 −0.662；包括可靠落盘和刷新，不计用户等待 |
| AppKit 净在用堆 | −3,470,160 B | −3,540,864 至 −2,841,856 |
| AppKit 可见控件（含原生内部控件） | 85 → 45 | 可见标题 16 → 15；由原版视口高度决定 |
| Chromium 初次打开同步／稳定 | +2.200／+3.800 ms | 两项范围跨零；包括计算依赖实际高度的分页和控件样式 |
| Chromium 同场景查找、可见控件 | 0.000 ms；18 → 18 | 查找差 −0.100 至 +0.100 ms |
| Chromium 净在用堆 | −3,744 B | −14,312 至 +18,588 |

[AppKit 原始样本与四档控件坐标](appkit.json) · [Chromium 原始样本与四档键鼠数据](chromium.json)。
