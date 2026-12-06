# 加号与附件：Mac 构建 115

基线为构建 114 `cad17aa1`。Mac 上按旧版相同条件交错运行一对预热、七对采样；这里的差为逐对后减前的中位数。净堆测量不是累计分配量。

- [AppKit 原始样本](native.json)：同一 A/B 目录、双会话和桥接，首次打开「+」快 8.69 ms，8 项不变；打开、关闭并等待 250 ms 后少 1,554,544 B。随后收窄到相同的 568 点分栏时，稳定延迟 −2.54 ms，单测此阶段的净堆 +499,552 B。合并开关和收窄两个阶段仍少 1,057,552 B，表明分阶段的新增成本不能等同于总退步；两个阶段的堆差受 AppKit 浮窗和文字缓存落点影响。未从这些数据推断单个缓存的大小。
- Chromium 700 × 544、2×，等待两帧。[首次打开](browser-menu.json)的同步时间 +0.10 ms、两帧 −0.30 ms，净堆 +52,211 B，条目由 6 增至 8（新增两个引用入口）。[相同新菜单去掉弹层和主动焦点的诊断](browser-top-layer-diagnostic.json)仅相差约 1.3 KB，不能把冷开差归给原生弹层。[同页预先开关一次再测](browser-warm-menu.json)后，净堆配对差 +20 B，两帧 −0.70 ms；主要差异在冷开，交互热路径没有同量级的持续分配。
- [KUMA 原版几何与焦点](../windows-ai-composer-2235abb6/add-menu-and-pickers.md) · [AppKit 菜单与回环测试](../../TeXeed.Mac.Tests/ai_composer_models_native/run.py) · [原型菜单及文件路径复测](../../../prototypes/ai-chat-v02/composer-attachment-options-browser.test.cjs)。

三种选取器的原生复测只在临时项目下启动，验证标题、单选／多选、所属窗口和取消，不阅读用户目录：

```sh
probe="$(mktemp -d)"
mkdir "$probe/project"
swiftc -parse-as-library src/TeXeed.Mac/Sources/TeXeedMac/AIComposerAttachmentPicker.swift \
  tests/TeXeed.Mac.Tests/ai_composer_attachment_picker_native/Probe.swift -o "$probe/check"
"$probe/check" "$probe/project"
```
