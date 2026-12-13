# 对话标题与书签标签输入

[KUMA 实测](kuma.json)使用 Windows 0.6.39（300c159f），192 DPI，Ristretto 和 GitHub Light。重命名由已聚焦的会话标签调用，添加标签由真实回答选区的菜单项触发。两端均未操作系统剪贴板。KUMA 原始数据在项目 artifacts/mac-handoff-wpf-ai-name-dialogs-20261213 的 menu-action 与 client-layout 目录。

## 尺寸与交互

控件按 WPF 布局坐标，客户区及外框按 Win32 实际像素换算。两框的输入行高 13 × 1.25，加上下各 6 点和两条 1 点边线，得到 30.25 点。字形从内边距后再缩入 2 点。控件内部坐标相对输入框左上角，按钮坐标相对客户区。输入框和按钮行相隔 12 点。标签名称行高 17.29 点，向下留 8 点再开始输入框。按钮高按同一行高加垂直内边距和两条边线算，重命名为 33.29，添加标签为 27.29。

两框打开后全选，Tab 和反向 Tab 检查焦点循环。Home、End 时 KUMA 的长串实测改名框宽 750、偏移 0，标签框宽 331、末端偏移 419。粘贴 abc 后接换行和 def，只插入并选中 abc。Esc 后重命名回到原标签按钮，添加标签回到 MarkdownView 并保留原选区。KUMA 没有验证物理右键菜单关闭时序。

## 验证

[原生数据](native.json)同时记录控件框、字体、首字、基线、行高、长串、切焦后的水平位置和替换选区粘贴。clip 为 AppKit 按像素对齐的外层容器，drawClip 由导出 PDF 中的裁切命令校验。检查编辑中和失焦后的文字变换、不含图像对象或内联位图。[前台测试](foreground.json)另外核对模态窗与所属窗口的 key 状态和归还原控件焦点。原生夹具以合成按钮作为原控件。真实标签双击、取消、确认及冷启动恢复见[项目测试](reopen.json)。

在项目根目录运行以下命令。对照版为 ef9ce398，使用同一探针源码和当前应用资源。前台测试用 TEXEED_FIXED_PROMPT_FOREGROUND=1。每版交错预热一对再记录七对，进入包括正反 Tab，等 60 ms 后交替替换长短文字十次，再等 60 ms 取在用堆净差。对照组删除窗仍沿用旧尺寸记录。

```sh
app=artifacts/macos/TeXeed.app
python3 tests/TeXeed.Mac.Tests/ai_fixed_prompt_native/run.py --app "$app" --output artifacts/prompt-check
bridge="$app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
python3 tests/TeXeed.Mac.Tests/ai_tab_rename_native/run.py --bridge "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_live_question_native/run.py --bridge "$bridge"
python3 tests/TeXeed.Mac.Tests/ai_history_workspace_native/run.py --bridge "$bridge" --output artifacts/history-check
```

[分栏双击性能](rename.json)使用 ai_tab_rename_native 的 --paired-baseline、--baseline-has-rename 及两次 --build-only 的可执行文件。另运行完整 sample，预热后交替四对，比较同一进程先双击后台标签留白、取消再双击标题的差异。书签跳转核对[主窗口焦点](../macos-ai-bookmark-keyboard-20261209/)、引文实际可见及草稿。历史页命令行探针保留窗口事件分派和首击焦点断言。隐藏的 .app 包会吞掉注入的搜索按钮首击，同一可执行文件脱离包后首击生效。

[浏览器性能](browser.json)以 Chromium 交错七对，参照 fixed-prompts-perf.cjs。原型目录执行 python3 build.py、node fixed-prompts-browser.test.cjs、node fixed-prompts-perf.cjs 加旧版 index.html 的路径。旧版需保留同目录脚本和样式。
