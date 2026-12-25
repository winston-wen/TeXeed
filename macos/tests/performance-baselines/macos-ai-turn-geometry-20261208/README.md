# AI 阅读区的轮次边距和基线

KUMA 在已安装的 Windows 0.6.24、192 DPI 下运行真实 WPF 主窗口。AppKit 使用同一练习内容和 780×700 点面板。两端在最上方记录实际容器坐标。Windows 的装载程序集通过 SHA-256 与已安装版匹配。 [KUMA 原始层级和坐标](kuma.json) · [Mac 构建 183、184 的行框和基线](native-layout.json)

| 面板坐标 | Windows | Mac 184 |
| --- | ---: | ---: |
| 第一轮发送时间顶边 | 70.690 | 70.625 |
| 前置输入框顶边 | 116.190 | 116.125 |
| 第一轮表格顶边 | 162.690 | 162.625 |
| 多行输入框顶边 | 298.187 | 298.125 |
| 答复时间顶边 | 419.313 | 419.250 |
| 答复分隔线底边 | 462.813 | 462.750 |
| 第二轮问题顶边 | 500.813 | 500.750 |
| 第二轮发送时间顶边 | 524.213 | 523.875 |
| 第二轮回答前分隔线顶边 | 558.713 | 558.375 |
| 第二轮表格顶边 | 607.840 | 607.500 |

答复分隔线之后保留 30 点轮次外边距，下一轮问题在所属轮次内留 8 点顶边距，两者合计 38 点。问题最后一行占用高度扣除 WPF 问题框的 5 点负边距。回答的前分隔线有上下各 8 点边距，回答容器再向下 2 点。普通段落或单独输入框后接表格时，两段自己的边距取较大值。已确认的引用和附件继续属于问题区。

第一轮问题墨迹顶边在 Windows 为 y50.0，Mac 从 y55.5 调到 y50.0。多行框后正文在 Windows 为 y398.5，Mac 从 y401.0 调到 y398.0。答复时间的基线和 Windows 相差约 0.064 点，墨迹顶边仍低约 1 点。Mac 在 2× 画面阈值化读取墨迹，记录范围由每行所在容器限定。 [Windows 首轮读数](../macos-ai-practice-vertical-20261208/kuma.json) · [Mac 实际墨迹](ink.json)

## 复测

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
  --bridge "$bridge" --full-practice-panel --practice-focus normal --practice-layout
python3 tests/TeXeed.Mac.Tests/ai_turn_fold_native/run.py --bridge "$bridge"
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
```

原生配对用相同 AppKit 探针、桥接程序和双轮夹具。每次打开隔离会话，沿同一顺序派发按键，包含后续滚动和布局稳定时间。一对热身后交错采七对。浏览器用 `practice-turn-focus-perf.cjs` 运行相同的原型焦点序列，包含两次动画帧。 [原生样本](native-paired.json) · [浏览器样本](browser-paired.json)

构建 184 相对 183 的原生配对中位差为同步派发 +7.43 ms、含后续布局 +10.99 ms、净在用堆 +397,072 B，末次可见视图和控件同为 37 和 9。堆差为 +238,240 至 +538,416 B。初稿同步差 +14.54 ms，净在用堆 +380,784 B。最终复测同时复用了固定留白的富文本并调整了普通正文基线。TextKit 仍需要存放轮次留白的行片段、查询每行的基线属性。重复创建留白字符串已经移除，行片段和其他堆增量尚未拆分。浏览器中位差为界面稳定 −0.30 ms、V8 采样堆 −7,728 B，可见控件数相同。 [初稿逐对样本](native-initial-paired.json)
