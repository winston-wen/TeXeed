# 编辑历史的版本键盘与长列表

KUMA 从 Windows 0.6.29 正式版 `0717344` 的真实会话打开编辑历史。在隔离的 WPF 窗口分别记录闭合选择器和展开列表的候选、已选值、焦点及阅读正文。闭合时 Home／End 直接换版，Alt+↑／↓ 与 F4 打开，Space 留在闭合状态，Tab 和 Shift+Tab 到阅读正文，Esc 回到最新版。展开时，Tab 只移焦点，Enter 提交的仍是高亮项；Esc 保留已选版本。闭合 Esc 的行为另用三扇新开的历史窗口复测。 [KUMA 矩阵](kuma.json)

Mac 构建 211 将闭合与展开的按键分开处理。原型同步保留独立的高亮、选中和键盘焦点。三版的 AppKit 探针实测打开及关闭、键盘移动、提交、取消和 Tab 后提交，候选由原生辅助窗处理，主窗保持键盘焦点。原有历史图片检查重开旧稿与异步图片的版本归属。 [Mac 三版按键](native-keyboard.json)

48 版时，两端下拉外框高 320，裁剪区高 318，容得下 11 个完整的行框。打开索引 0、24、47 时，首个完整可见索引为 0、24、37。按页从索引 24 到 34 再回到 24，已选值始终为 24。以 27.29 点行高定位滚动端点；末尾也保留完整行。本机按相同夹具交错七对比较构建 210 与 211。预热结果不计入配对。 [AppKit 长列表](native-long-paired.json) · [浏览器长列表](browser-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
runner=tests/TeXeed.Mac.Tests/ai_revision_history_picture_native/run.py
python3 "$runner" --bridge "$bridge" --keyboard-matrix --verify-keys
python3 "$runner" --bridge "$bridge" --keyboard-matrix --keyboard-rows 48 --verify-keys --before a1f51e4f --pairs 7
node --test prototypes/ai-chat-v02/{revision-history-window,revision-history-equation,revision-history-image}-browser.test.cjs
```

浏览器性能脚本接收改前、改后两个 `index.html` 路径与输出路径。浏览器用实际按键触发 F4、PageDown 和 PageUp，记录 DOM 中可见的完整行、焦点、采样分配和两帧后时间。 [复测脚本](../../../prototypes/ai-chat-v02/revision-history-keys-performance.cjs)
