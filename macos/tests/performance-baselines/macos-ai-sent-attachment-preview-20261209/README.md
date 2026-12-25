# 已发送附件的原文预览

Windows 0.6.29 在 KUMA 的原生项目窗口以真实鼠标和按键操作已发送的上传快照及文件路径。预览容器在编号列表和发送时间之间。标题横向填充，关闭按钮停靠在右侧，正文区没有可显示内容。原生布局的标题行高 18.90 DIP，关闭按钮宽 17.80 DIP、高 18.90 DIP，距预览右缘 3 DIP。整个区块上、下方分别留 8、10 DIP。打开后下方正文比收起时低 36.90 DIP，前面编号和滚动偏移保持。 [KUMA 布局及焦点状态](kuma.json)

编号链接取得焦点后可用 Enter 打开或收起。预览打开时，Tab 到关闭按钮。Esc 在同轮阅读区收起预览，链接或正文的焦点保持。关闭按钮将焦点交回项目窗口。再次点击同一编号收起，点击另一编号切换，折叠轮次也会收起。AppKit 同时核对收窄至 550 点后关闭按钮完整落在视口。KUMA 的这次收窄保留了旧内容宽度并裁切关闭按钮。Mac 以当前栏宽计算右边界。

同一 970 × 710 点 AppKit 夹具预热两对，再交错采七对。打开预览至控件挂载的中位配对差为 −3.53 ms，计入 160 ms 布局后的差为 −0.23 ms。结束时可见控件从 25 个增至 26 个，新增编号链接的键盘焦点目标。AppKit 净在用堆的中位配对差为 −0.57 MB，样本范围跨零。下方正文的位移从 38 点调整为 36.9 点。

改稿共用发送入口另用真实滚轮和文字选区复测。原轮和连带轮各增加十四段，在两次写入之前和结束后测后文同段的屏幕位置。构建 228 与 229 都保留选区和阅读焦点，位移小于 0.01 点。 [AppKit 原始读数](measurements.json)

```sh
app=artifacts/macos/TeXeed.app/Contents/Resources
python3 tests/TeXeed.Mac.Tests/ai_revision_send_bridge.py \
  "$app/Runtime/TeXeed.Mac.Bridge" artifacts/ai-sent-attachment-preview \
  --resources "$app" --scenario files --scenario mixed --scenario viewport
node --test prototypes/ai-chat-v02/{turn-revision,related-revision}-browser.test.cjs
```
