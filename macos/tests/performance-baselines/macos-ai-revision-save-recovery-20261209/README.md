# AI 整理稿保存失败后的重试

KUMA 用 Windows TeXeed 0.6.29 和独立主窗口复测。先自动保存两段整理稿，再锁住测试存档。Ctrl+S 写出包含两段修改的临时文件，替换正式文件时收到 `0x80070005`。失败前后正式文件的 SHA-256 一致，已发布正文和两条历史保持，焦点回到第二段、光标偏移仍为 18。解除文件锁后重按 Ctrl+S，同时保存两段并增加一条用户修订。主输入框草稿保留。打开另一轮整理时，旧轮的编辑器、错误提示和草稿仍在。 [KUMA 实测与存档索引](kuma.json)

Mac 探针使用原生 AppKit 编辑器和真实桥接存档。故障门在桥接写入之前拒绝请求，覆盖前一段尚未成功自动保存的情况。构建 239 在拒绝一次提交后，重试只发送第二段的修改。切换到另一轮时，失败后重试也只保存了第二段。构建 240 在两个动作都获得成功响应后才清除待存段落。关工作区时，等待已开始的写入，重开可以继续同一轮的整理。三种路径均保留主输入框草稿和另一轮正文。原型在 `localStorage` 拒绝写入后复测同轮两段、主草稿和历史。 [AppKit 实测与桥接请求](native.json)

Windows 可同时维持不同轮次的整理编辑器。Mac 在切换时先保存旧轮草稿，打开新轮后可返回旧轮续改。

另复跑长轮次的拆段和视口夹具。构建 239 和 240 都出现初始位置相差 5 点或拆段时相邻正文偏移约 18 点；此问题保留在长轮次定位复验范围。经过拆段、合段、清空与前向删除后的撤销和引用保全均通过。 [长段落复测记录](long-paragraph-check.json)

## 同机性能

Apple M6 和 macOS 27.2.1，使用同一桥接程序、故障门及 AppKit 窗口。构建 239 与 240 交错运行七对，另有一对预热。从发起提交到保存错误稳定出现，配对中位差 +0.370 ms。重试到阅读区重新显示，配对中位差 −18.160 ms。新控制器重开会话的差为 +1.457 ms。净在用堆配对差 +14,496 B，可见控件数量无差值。两版差异包含完整保存第一段所需的数据。 [配对样本](native-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --recovery commit
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --recovery switch
python3 tests/TeXeed.Mac.Tests/ai_revision_viewport_native/run.py --bridge "$bridge" --recovery retire
node prototypes/ai-chat-v02/turn-revision-browser.test.cjs
```
