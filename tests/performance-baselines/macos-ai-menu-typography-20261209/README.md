# AI 右键菜单字形与基线

在 KUMA 的 Windows 0.6.29 `0717344` 正式版、192 DPI 下测真实 WPF 主窗口。主输入框、答复正文、已发送提问、轮尾四类菜单均使用 Microsoft YaHei UI Regular 12 DIP。中文、括号内字母、英文和快捷键字形使用同一字面。KUMA 矩阵、矢量字形读数和截图位于 `artifacts/ai-menu-glyph-focus-0629-kuma-20261209/`。

AppKit 使用 TeXeed 私有字体目录中的匹配字体，无此字面时使用可用的系统后备。菜单按行定位字形，以矢量方式绘出标题和快捷键。以首行外框上沿计，普通菜单基线为 22.1867 点，主输入框为 19.9933 点。普通标题从外框左侧 33 点起排，输入框从 39 点起排。答复「复制所选」的快捷键与标签同基线，快捷键的字形起点 x=105.59 点。提问菜单快捷键起点与 KUMA 差 0.2 点，主输入框快捷键起点差 0.04 点，符合半点的背板像素取整范围。浅色和深色各复测同一份夹具。原型按相同的字族和快捷键宽度排版，浏览器负责提供可用字体。

Apple M6、macOS 27.2.1。以构建 214 `a6faeac1` 为对照，预热一对后交错七对独立进程。截图与字形读取单独运行。首次打开主输入框菜单的配对中位耗时差为 +1.33 ms，关闭 50 ms 后净在用堆中位差为 +222,848 B，逐对 −2,987,872 至 +434,320 B。该场景包含首次解析菜单字面与渲染缓存的开销，净堆读数未单独归因。再次打开时复用行和字面，三个输入框复用场景的净在用堆中位差为 −25,392 至 −2,432 B。所有场景的主视图及可枚举菜单视图中位数相同。

```sh
bridge="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
probe=tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py
python3 "$probe" --bridge "$bridge" --output artifacts/menus-paired --before a6faeac1 --before-owned --pairs 7
python3 "$probe" --bridge "$bridge" --output artifacts/menus-ink --menu-typography
python3 "$probe" --bridge "$bridge" --output artifacts/menus-ink --menu-typography --light
```

KUMA 的 `keyboard-summary.json` 记录了真实 WPF 菜单在隔离桌面上的焦点和选区。初开时焦点在来源控件，无高亮菜单项。鼠标移到启用项后，该行取得焦点，Down 和 Tab 前进一项，Shift+Tab 后退一项。输入框菜单跳过禁用的粘贴。Esc 从菜单项关菜单并返回来源，对照场景中的原选区和草稿保持。Windows 控制台锁定，前台打开瞬间的键盘交接仍待核实。

[KUMA 字形坐标](windows.json) · [Mac 深浅主题字形](appkit-typography.json) · [AppKit 逐对样本](appkit-paired.csv)
