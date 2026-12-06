# macOS 主窗口内容尺寸

`NSWindow` 已负责主内容视图的尺寸。窗口调整大小时保留项目视图恢复状态的写入调度，不再二次设置根内容视图的尺寸。欢迎页和工作区仍通过其在根视图中的原有约束调整。参考 [Apple 的 NSWindow.contentView 文档](https://developer.apple.com/documentation/appkit/nswindow/contentview?changes=_4%2C_4)。

## 原生尺寸实测

在 arm64 macOS 27.2.1、Swift 6.4.2、2× AppKit backing 下，对同一构建 105（`9be7bb53`）优化源和仅删除四行后的优化源运行同一个原生驱动。两版用同一个签名发行的 Bridge 和同一份临时 3 页 PDF。应用使用禁止激活策略，窗口不加入桌面，项目配置、稿件、工作区状态及捕获文件均隔离。所有窗口尺寸均由真实 `NSWindow.setFrame(_:display:)`、原生布局及生产回调产生。普通保存记录和全屏保存记录按实际 schema 分别预置到临时配置，再冷开该项目。

| 操作 | 外框 pt | AppKit 根内容 pt | 界面子控件（相交数） |
|---|---:|---:|---:|
| 欢迎页窄窗 | 640 × 500 | 640 × 468 | 9 |
| 欢迎页宽窗 | 1280 × 800 | 1280 × 768 | 8 |
| 恢复项目和 PDF | 1147 × 764 | 1147 × 732 | 35 |
| 工作区拉宽 | 1280 × 800 | 1280 × 768 | 35 |
| 工作区拉窄 | 640 × 500 | 640 × 468 | 29 |
| 工作区还原 | 1147 × 764 | 1147 × 732 | 35 |

以上每个状态两版一致，PDF 页数始终为 3。六次隐藏功能运行共收到 34 次原生 resize 回调，旧实现未触发一次手动改尺寸，候选相同。四张 2294 × 1464 的 AppKit 缓存 PNG 字节一致。录入全屏记录时恢复普通外框后恰发送一次原生全屏请求，普通记录发送零次。此处的测试窗口截获请求避免切换实际 Space，不等于实测全屏动画、WindowServer 合成或用户物理画面。实屏问题仍未复现，也未证明改动能阻止此问题。六次功能互不更改前台。

本机事发时段的统一日志显示，TeXeed 在照片菜单时钟 16:07 之前，于 16:06:50 建立了 SkyLight 主连接和 Dock 的全屏连接。日志没有记录与错层直接对应的合成报错，连接建立本身不证明完成了全屏切换。实际画面以用户拍屏为证。[类似的实屏与截图差异报告](https://www.reddit.com/r/MacOS/comments/1pos0t3/annoying_spacesmission_control_bug_on_m1_mbp/) 的触发场景和系统版本不同，不能用于判定 TeXeed 的根因。

## 文件和复测

- `native-content.patch` 仅删除手动设置根视图尺寸的一处，不影响全屏菜单、数据 schema 或窗口恢复决策。
- 当前功能证据见 `trial-60786ffe/results.json` 与相应的原始标准输出和 AppKit backing 图。
- `Probe.swift`、`run.py` 是离屏验证驱动。两版生产快照在 `base/src/`、`candidate/src/`，均加完全相同的离屏隔离与观测代码。用 `xcrun swiftc -swift-version 5 -O -parse-as-library -j 4 VERSION/src/*.swift Probe.swift -o VERSION/probe` 分别编译。运行 `/usr/bin/python3 run.py REPO` 或加 `--pairs 7`，输出到新建临时目录。桥在 `B105-Runtime`。禁止激活策略不可取得时直接退出。

## 全屏菜单核查

`FullscreenMenu.handle` 只对全屏工作区为当前键窗口、未打开 sheet 且命中菜单助记键的单一 Option 按键使用原生子菜单。它既不安装覆盖整个顶部的视图，也不把原对象重新挂到另一项，更不改源码选择和第一响应者。[AppKit 对 popUp 的说明](https://developer.apple.com/documentation/appkit/nsmenu/popup%28positioning%3Aat%3Ain%3A%29?changes=_8)定义的是把调用对象以弹出菜单显示在指定视图坐标处，调用对象是「排版」而非根菜单。生产「排版 → 设置…」为直接发送到 AppDelegate 的原动作。旧/新菜单探针验证无悬浮视图、原对象仍归系统菜单、实际 NSWindow 内源码第一响应者和选区保持；其 `popUp` 是测试替身，不能替代真实系统追踪、Esc/方向键和物理刘海屏的一次实测。因菜单选项确实会运行对应动作，启动设置 sheet 本身的获焦属正常行为。

## 同机七对

每种保存状态各一对预热后交替七对。时间从三次实际宽窄还原开始，分别记录同步布局结束及生产 350 ms 延迟保存结束。堆取 `malloc_zone_statistics` 的净在用变化，包含 AppKit 和 PDFKit 的期间工作量，不是总分配。

| 保存状态 | 同步配对差中位 | 完成含延迟配对差中位 | 净在用堆配对差中位 |
|---|---:|---:|---:|
| 普通 | −0.87 ms | +0.83 ms | +91,680 B |
| 全屏 | +1.42 ms | +3.98 ms | +38,560 B |

净堆配对差的范围分别为 [−2,802,912, +1,189,792] B 和 [−2,700,608, +2,606,688] B。首次与别的编译重叠的预演不作为正式结果，且两组净堆中位差方向不同。没有观察到稳定分配差，也不能把这项包含 PDFKit 的净堆测量当作根尺寸回调的独立测量。正式 38 进程均保持前台、258 次实际 resize 的前后坐标完全一致。原始七对和原生尺寸见 `paired.json`。

复测时从 `9be7bb53` 分别归档 `src/TeXeed.Mac/Sources/TeXeedMac/` 到两个临时目录，对两份应用 `offscreen-instrumentation.patch`，仅对候选应用 `native-content.patch`（前后顺序不限）。把相应 Swift 源放在验证目录的 `base/src/` 和 `candidate/src/`。将已验证构建 105 的桥 Runtime 副本放入 `B105-Runtime/`，按上面的命令编译后做同样测量，不需要打开实窗。
