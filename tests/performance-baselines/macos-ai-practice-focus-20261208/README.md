# 混合练习的键盘焦点

KUMA 正式版 0.6.23 与 Mac 使用同一份练习。780 × 700 的面板中，表格视区宽 645。由原生键盘事件经过窗口分发，逐步记录焦点、输入光标、单选状态和内外层滚动位置。KUMA 在隔离桌面投入 Win32 事件，AppKit 探针构造 NSEvent 并交给真实窗口。

Tab 依次进入表前单行框、表内文本框、附件、远端文本框、甲、乙和表后多行框，然后到本轮答复状态。Shift+Tab 反向遍历，在表前单行框之前回到答复正文。单选虽然写在表内文本框之前，其顶边略低，按实际摆放位置排在该行其他控件之后。甲和乙之间用左右键移动时保留所选值；在乙按右键会进入表内文本框，附件的左右键分别进入相邻的文本框。文本框方向键使插入点沿 2、1、2 移动。 [KUMA 读数](kuma.json)

远端框超出右边时，两端均让它的右边缘贴齐表格视区，横滚位置分别为 477.560 和 477.563。右侧裁切 26 点时，两端再移动 26 点；左侧裁切的附件获焦后，表格回到左端。阅读区内已经可见的控件切换时，纵向阅读位置保持稳定。纵向完全越界的目标贴齐视区边缘，上下部分裁切的夹具分别移动 −16.5 和 +15.5 点。锁定的文本框按 Tab 进入解锁命令，Esc 关闭辅助窗并回到原框；Shift+Tab 返回前一项可聚焦的只读文本框。

纵向验证以目标框和实际阅读视口边缘为基准。夹具中的 Mac 阅读视口高 539.5 点，KUMA 高 571 DIP，绝对纵向滚动偏移和单选顶边的数值仍有差异。 [正常遍历](native-normal.json) · [远端表格](native-distant.json) · [锁定练习](native-locked.json)

```sh
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
for scenario in normal distant locked; do
  python3 tests/TeXeed.Mac.Tests/ai_reader_interactions_native/run.py \
    --bridge "$bridge" --practice-focus "$scenario"
done
node --test prototypes/ai-chat-v02/forms-browser.test.cjs
```

## 性能

在 Apple M6、macOS 27.2.1 上，对构建 179 `d6ebdd86` 与 180 预热一对、交错测七对。相同按键序列覆盖焦点、裁切边界和插入点，每步等待 60 ms。构建 179 在部分路径保留原焦点，构建 180 会实际切换控件和显示目标。同步按键派发配对中位差 +9.77 ms，含延迟布局的整段 +20.59 ms，净在用堆 +128,096 B，范围 −315,920 至 +434,416 B。末次采样可见控件同为 8，可见视图从 32 增到 33，新增该轮答复状态的焦点视图。 [逐对样本](native-paired.json)

Chromium 原型另以九个实际键手势测选项，预热两对并交错测七对。两帧稳定时间配对中位差 −7.3 ms，浏览器 CPU −0.175 ms，V8 采样分配 +16,364 B，可见选项同为 4。新路径在按键时读取实际控件矩形来确定可聚焦的项及其顺序。 [原型样本](browser-paired.json)
