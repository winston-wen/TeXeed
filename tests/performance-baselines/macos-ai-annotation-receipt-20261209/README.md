# 批注改稿的发送与回执

夹具有两个会话，活动会话保存在子会话。用户在另一分栏的会话勾选两条批注，留空主输入框后发送。公式批注要求把 $x=1$ 改成 $x=2$，正文批注只要求解释。回环服务在读到本次模型请求后暂停回复，探针在等待期间写入新草稿。

KUMA 的 Windows 0.6.29 在回复前把两条批注从待发送区移入同一新轮。两条都参与讨论，公式批注才绑定改稿工具。新轮答复引用最新公式，原稿保存在被改轮次的历史。重开后，编号引文指向最新正文，已更新的公式仍可查看发送时的引文。 [KUMA 结果](kuma.json)

AppKit 探针通过会话原生发送按钮操作。构建 226 在回复前和写回后都保留两条待发送批注，模型读取一条绑定批注。构建 227 在回环服务回复前存入同一新轮，连带改稿复核再排除这条回执自身。新草稿在完整改稿后保留。配对使用相同夹具、内容、AppKit 探针和两版各自的桥接程序，先预热两对，再交错采七对。等待阶段从按下发送算到回环服务收到请求且预期的界面布局已出现。

等待阶段耗时配对中位差 +260 ms，原轮在阅读区显示最新稿 +259 ms，整个任务 +502 ms。构建 227 在开始请求模型和结束连带改稿时新增两次桥接调用，分别保存已发送引文和追加结果。两段延迟尚未拆出进程启动、落盘和重排各自耗时。等待阶段可见控件从 23 增到 24，结束并等待 520 ms 后均为 23。探针测得等待阶段和结束后的净在用堆分别减少约 11.7 和 22.2 MB。这是整个 AppKit 进程的净读数，包含两版进入不同阅读排版路径后的缓存和异步工作，未测累计分配及桥接子进程。 [原生实测读数](measurements.json)

```sh
app=artifacts/macos/TeXeed.app/Contents/Resources
python3 tests/TeXeed.Mac.Tests/ai_related_revision_native/run.py \
  --bridge "$app/Runtime/TeXeed.Mac.Bridge" --resources "$app" \
  --phase annotation --phase full
node --test prototypes/ai-chat-v02/{turn-revision,related-revision}-browser.test.cjs
```
