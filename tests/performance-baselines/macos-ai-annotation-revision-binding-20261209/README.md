# 批注改稿的轮次和选区

Windows 的共用解析器返回目标轮次及实际参与改稿的批注 ID。原位改稿读取相应批注的指令、发送时引文、段身份和公式编号。Mac 用打开该会话的分栏作为解析范围，并为共享校验把 AppKit 保存的整轮版本换算成来源段哈希。旧批注在能确认捕获版本时沿用同一校验。存档中的批注、选区和版本号保留原值。 [Windows 的目标解析](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/src/TeXeed.App/AI/AiAnswerRevision.cs#L34) · [Windows 改稿读取入口](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/src/TeXeed.App/Controls/AiPanel.RevisionAgent.cs#L80)

在合成项目打开两个会话，第一个会话有两条勾选的旧轮批注。公式批注要求把 $x=1$ 改为 $x=2$，同轮的正文批注要求只解释，主输入框为空，另一个会话是落盘的活动会话。构建 225 在目标解析阶段报告批注出处无法定位。构建 226 在第一个会话的原生阅读区执行发送，回环服务收到一条绑定的公式批注以及精确的引文、段和公式编号。原轮和确实引用其定义的相关轮各留下自己的 AI 修订，独立轮次和分叉快照保留。补测了手动修改无关段落后仍可用原公式批注、意外的批注 ID 在请求模型前被拒绝，以及澄清后重新加载同任务仍沿用原选区。

本地夹具保留了原会话两条批注和另一会话的激活状态。Windows 的待发送批注何时转入新轮引文、改稿回执如何呈现，另以 KUMA 原生发送流程核对。浏览器原型验证了同批的解释性批注不会触发改稿，并保留选区回源及以往版本。

```sh
app=artifacts/macos/TeXeed.app/Contents/Resources
python3 tests/TeXeed.Mac.Tests/ai_related_revision_native/run.py \
  --bridge "$app/Runtime/TeXeed.Mac.Bridge" --resources "$app" \
  --phase annotation --phase full --output artifacts/ai-annotation-binding
node --test prototypes/ai-chat-v02/{turn-revision,related-revision}-browser.test.cjs
```

构建 225 的批注夹具在请求模型前停止。为比较双方都能走完的路径，另以同一不带批注的改稿任务，在 macOS 27.2.1 交错采七对。225 与 226 使用同一份 AppKit 探针源码、相同资源及各自的 AppKit 和核心源码。保存到原轮、完成整个任务的配对中位差分别为 +9.891、−8.905 ms，等待 520 ms 的净在用堆差为 +9,744 B（−67,056 至 +53,552），可见控件均为 23。

先用已编译的 224 AppKit 探针对比曾测到 +1.16 MB。仅换核心并复用同一个 AppKit 探针时差为 +32,304 B，范围跨零。用同一份探针源码及资源重新构建两端后，较大的样本差未再出现。记录同时保留了这两组诊断。 [回环与配对原始读数](measurements.json)
