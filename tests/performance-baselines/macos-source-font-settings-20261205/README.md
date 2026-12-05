# macOS 源码字体设置样本

Apple M6、macOS 27.2.1、Apple Swift 6.4.2。两版使用同一份 Release 桥接及 1110 × 720 点的离屏原生窗口。实验中采用单独的设置域，冷重开时由第二个进程读回。正式版的「排版 → 设置…」菜单打开 AppKit 设置表单，使用实际字段编辑器输入字号和名称，使用表单按钮提交或取消。

```sh
python3 tests/TeXeed.Mac.Tests/source_font_settings_native/run.py \
  --bridge "$CANDIDATE_BRIDGE" --measure 7 --baseline 7383fe3
```

`functional.json` 记录同一份中英文混排里的 Arial 15.5 字距，并验证设置取消、大小范围、两栏和后台标签、Markdown 排版、草稿与撤销、冷启动及默认恢复。Mac 使用 Menlo 24 完成等宽字体案例，Windows 原版使用 Consolas 24，Arial 可在两端选用。Mac 的 Markdown 默认字号仍为 15 点。手动调整时保留原位排版的字体，字号跟随源设置加一点，最小为 12 点。

`native.json` 记录七对独立进程，另有一对预热。两版均打开相同 120 行源码和 Markdown，通过排版菜单打开表单，等 80 ms 后数控件。旧版直接保存原设置，候选先用实际编辑框输入 Menlo 和 24，再保存并等待 100 ms。堆变化采用 AppKit 进程的原生 `malloc` 在用字节，保存阶段包含表单关闭释放的字段缓存。候选单独记录首次聚焦并录入字体和字号的耗时与在用堆变化。

`eager-catalogue.json` 是中间版本将字体目录直接载入表单的同场景对照。最终版本在文本框接收焦点、点击或通过辅助功能打开列表时加载字体，一般的排版设置打开无需枚举系统字体。
