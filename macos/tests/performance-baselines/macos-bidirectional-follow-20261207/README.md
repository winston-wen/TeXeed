# macOS 预览双向跟随

在「排版 → 设置 → 预览跟随」中新增双向模式，原有三个保存值不变。自动跟随不抢键盘焦点、不激活后台标签，不绘制手动 SyncTeX 的高亮。PDF 点按定位编辑光标，PDF 滚动只改变编辑视区。PDF 坐标经裁剪映射还原到原始纸张；后台目标仅在对应标签出现、项目及编译产物仍匹配时应用。

## 复测

```bash
scripts/build-macos.sh
python3 tests/TeXeed.Mac.Tests/pdf_context_follow_native/run.py \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge \
  --baseline 26ea3d56 --bidirectional --pairs 7 --output artifacts/macos/pdf-follow
```

以 [三页夹具](../../performance-fixtures/workspace-entry-routing/B.tex) 补入不改变 PDF 的源码注释行，在同一台 Mac 交错冷启动构建 169、170。两端使用同一个桥接运行时和实际 XeLaTeX、SyncTeX；位置检查以探针独立查询的行号和 AppKit／PDFKit 的可见视区为准。测试使用隔离的后台窗口，真实指针处理及菜单构建照常，菜单阻塞展示改为记录；键盘切换走窗口的 Ctrl+Tab 路由。

[逐对原始数据](native.json) 分别记录输入派发、菜单／源码到达时间、净在用堆及可见控件数。构建 169 没有双向模式，只能按同一输入记录不发生位置更新的对照。等待包含故意穿插的非触发操作（程序翻页及观察反馈回路），不得把整段差值理解为某一次鼠标事件的处理耗时。净在用堆包含框架缓存与桥接之外的进程分配。

Windows 实测在 KUMA 完成：实际点击、滚动、同栏切换、旧设置与独立编译入口走原生 WPF。Windows 0.6.23 的样本及独立回归见 `main` 分支的 `tests/performance-baselines/bidirectional-follow-20261207/`。
