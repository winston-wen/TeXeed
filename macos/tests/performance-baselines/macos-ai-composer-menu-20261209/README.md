# AI 主输入框与轮尾菜单

Windows 参考为 KUMA 上的 TeXeed 0.6.29，源码 `0717344`。在真实 WPF 主窗口加载隔离的合成会话和草稿。矩阵与截图在 KUMA 的 `artifacts/ai-turn-footer-menu-0629-kuma-20261209/native-01/`。附表摘录了实测事件和几何。

Mac 使用 Apple M6、macOS 27.2.1、相同的 AppKit 夹具和窗口坐标出入点，对照构建 213 `e6af61d4`。窗口缩窄后先等布局和锚点恢复，再将轮尾置于阅读视口内。旧探针在 430 点窗口实际点中了主输入框，曾把其原生菜单在按下时打开记录为轮尾问题。重新命中轮尾后证实两宽度的轮尾均在松开时弹出。继续对照主输入框与正文两个焦点起点，发现旧版在分隔线下方的被动留白清空了正文选区。

```sh
python3 tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --output artifacts/ai-composer-menu-b214 --before e6af61d4 --compare-composer --pairs 7
```

浏览器原型复测四处轮尾落点、两个焦点起点、点击主输入框的原选区内外、无选区及从读区转焦。离线页面中的剪贴板读取沿用浏览器权限。AppKit 的轮尾 Shift+F10 是 Windows Apps 键在 Mac 上的操作入口。KUMA 的隔离桌面用独立进程确认轮尾可用 Apps 键，Shift+F10 没有触发轮尾菜单。弹窗实际取得键盘焦点后的 Windows Esc 仍需在前台验证。

同一原生入口加 `--citation` 可复测已发送引文的选区复制、将选区保存为标签及重开会话跳转。此路径通过实际「添加标签」模态窗口确认，并用 ⌘G 进入标签检索框。

原生探针先预热一对，再交错测七对。打开耗时从右键按下前到旧 NSMenu 开始跟踪或新弹窗布局可读。堆读数在关闭菜单后等 50 ms 采集，包含焦点与布局回调及进程同时发生的分配和释放。主视图树与菜单视图分别计数，旧 NSMenu 自身不在探针可枚举的视图树内。

[KUMA 摘录](windows.json) · [AppKit 逐对样本](appkit-paired.csv) · [AppKit 探针](../../TeXeed.Mac.Tests/ai_footer_context_native/run.py) · [原型探针](../../../prototypes/ai-chat-v02/reply-footer-browser.test.cjs)
