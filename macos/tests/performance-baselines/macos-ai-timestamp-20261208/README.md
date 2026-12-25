# AI 轮次时间和等待状态的字形

KUMA 使用已安装的 Windows 0.6.24，在双轮练习的 WPF 绘制树中读出发送时间、答复时间和实时等待状态的 GlyphRun。实时流程使用隔离的回环响应。三行均为 13 DIP，基线距文字行顶约 20.893 DIP。实际字体为 IBM Plex Sans Regular 和冬青黑体简体中文 W3。继承的 `ss04` 把时间里的数字 0 映射到字形 57。 [KUMA 绘制读数和字体哈希](kuma.json)

AppKit 归档时间现沿用活动轮次的字体描述，正常和中止轮次共用 13 点字面。对同一发送时间和「未记录 答复」，按字符比较两端使用的字形索引、字体和前进宽度。发送行总宽由 190.653 点变为 186.680 点，答复行由 68.074 点变为 68.068 点。两个时间行的容器位置和基线保持不动。 [AppKit 各字形和行坐标](macos-runs.json)

192 DPI／2× 截图用距前景色最大的通道差 70 作统一阈值。发送和答复时间的墨迹顶边在 Mac 分别由 81.5、430.0 点移到 81.0、429.5 点，在 Windows 为 80.5、429.0 点。两端的栅格化墨迹仍差半点，字形度量与屏幕取样分别记载。 [Mac 墨迹](macos-ink.json) · [KUMA 墨迹](kuma.json)

## 复测

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
  --bridge "$bridge" --full-practice-panel --practice-focus normal --practice-layout
python3 tests/TeXeed.Mac.Tests/ai_live_status_native/run.py --output artifacts/ai-live-status
python3 tests/TeXeed.Mac.Tests/ai_footer_context_native/run.py \
  --bridge "$bridge" --output artifacts/ai-footer
node --test prototypes/ai-chat-v02/turn-metadata.test.cjs \
  prototypes/ai-chat-v02/reading-live-status-browser.test.cjs
```

配对沿用构建 184 的 780×700 点双轮练习和按键顺序。一对热身后交错采七对，进程、夹具及桥接程序与前次方法一致。原生布局回调把问题、末行边距和时间基线的属性合为一次查询。原型沿用阅读字体变量及 `ss04`。 [原生逐对样本](native-paired.json) · [浏览器逐对样本](browser-paired.json)

构建 185 相对 184，原生同步派发中位差 +0.77 ms，含后续布局 +1.83 ms，净在用堆 −21,280 B，范围 −165,040 至 +144,064 B。浏览器稳定时间中位差 −0.48 ms，V8 采样堆 −11,396 B。两端的可见控件数差均为 0，各项时间与堆差的范围均跨零。
