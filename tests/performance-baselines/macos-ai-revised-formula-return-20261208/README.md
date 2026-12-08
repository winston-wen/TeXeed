# 修改行间公式后的追问回源

KUMA 运行 Windows 0.6.29。在短会话里修改原轮公式后，追问预览保留 `x=1`，返回后显示原轮最新版 `x=2`。短会话没有纵向滚动余量。为核对居中位置，在公式前后各加十四段，冷、暖回源的源链接行顶边均落在视口中线。公式行顶边在中线上方 28.013 DIP。主窗口保持激活。 [Windows 读数](kuma.json)

AppKit 复测用同一短会话对比构建 200 与 201。Mac 测试窗口较矮，仍有可滚动余量。源链接顶边从中线下 28.125 点移到中线，公式行顶边在中线上方 28.125 点。重开追问后，原始引文、主会话和子会话草稿均保留。原生回环还覆盖关联改稿、用户草稿和执行前询问中的改稿方向。 [AppKit 成对读数](appkit-paired.json)

热身后交错测七对，每次恢复同一份已改稿会话和桥接程序。冷回源耗时包含打开父会话并等待最新版公式就绪，配对中位差 +1.282 ms，净在用堆 −155,760 B，可见控件均为 22。定位读出链接的行框，沿用原公式的滚动入口，省去单独滚动到链接产生的布局分配。

Chromium 151 用同一 23 轮会话，分别从公式本体和公式编号发起追问。热身后交错测七对。主线程配对中位差 0.0 和 +0.2 ms，含延迟定位的中位差 −1.3 和 +8.4 ms，V8 分配采样中位差 −53,868 和 +48,892 B，控件数未变。原型在横轨影响行高后定位一次，编号场景的完成时间随之延后。 [Chromium 成对读数](chromium-paired.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_related_revision_native/run.py --bridge "$bridge" --phase full --phase draft --phase direction
node --test prototypes/ai-chat-v02/{draft-origin-formula,cross-branch-link,display-formula-row,branch-navigation}-browser.test.cjs
```
