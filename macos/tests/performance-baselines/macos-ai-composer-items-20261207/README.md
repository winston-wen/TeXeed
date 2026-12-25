# AI 引用、附件浮窗

基准为 Mac 构建 111（`cf72fd18`），候选为构建 112。使用同一 850 × 650 点 AppKit 会话、空引用和空附件，保留合成草稿。Apple M6、macOS 27.2.1，优化编译，交错七对，预热一对。快照包含 36 ms 后的布局。按 AppKit 内容布局的 alignment rect 验收文字控件。扫描可见控件排除按钮自身的私有文字呈现子视图。

[原生焦点与位置](native-geometry.json) · [原生性能](native-paired.json)：开引用／开附件／改宽的同步配对中位差为 −1.58／−2.48／约 0 ms，稳定后为 −2.04／−2.11／+0.80 ms。空引用、空附件可见控件分别由 3→1、4→2。开引用净堆配对中位差 −1,840,176 B，开附件 +1,913,216 B；两次打开各自增量相加的配对中位差 +88,320 B（七对 49,280–126,720 B），不含中间关闭动作的堆变动。两步的增量方向相反，读数包含首次建窗和 AppKit 布局缓存，无法分离各自成本。改宽净堆配对差 −1,625,328 B。

[Chromium 原型性能](browser-paired.json)：首开引用／附件同步配对差为 −1.50／−0.40 ms，两帧后为 −0.60／约 0 ms；可见输入控件为 1→1、2→1。净 JS 堆配对差为 +2,123／+49,908 B。将尺寸观察从四个对象减少到两个的中间对照，附件增量仍约 50 KB，未观察到该差异随观察对象数减少而消失。此读数包含打开 top layer、焦点及定位所保留的 Chromium 状态，不是总分配。

[Windows 真机参照](../windows-ai-composer-2235abb6/windows-popup-focus.json) · [非空列表焦点及条目矩形](../windows-ai-composer-2235abb6/items-popup-rows.md) · [AppKit 复测](../../TeXeed.Mac.Tests/ai_composer_items_native/run.py) · [浏览器复测](../../../prototypes/ai-chat-v02/composer-items-browser.test.cjs)。附件功能另经桥接实测整组勾选、按项移除、旧记录持久性、上传快照和按当前路径读取。
