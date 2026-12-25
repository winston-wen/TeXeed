# macOS 源码设置检查

Apple M6、macOS 27.2.1、Apple Swift 6.4.2。两版使用同一个 Release 桥接及 1110 × 720 点离屏原生窗口。设置存放于独立域。Windows 参照为 TeXeed 0.6.20 的 `2235abb`，按原生按钮保存并确认提示。

```sh
python3 tests/TeXeed.Mac.Tests/source_font_settings_native/run.py \
  --bridge "$CANDIDATE_BRIDGE" --measure 7 --baseline 310e3dc
```

`native.json` 记录七对独立进程，另有一对预热。两版使用相同的源码和 Markdown，打开排版设置并等待 80 ms，输入 Menlo 24，再保存并等待 100 ms。堆数据取 AppKit 进程的原生分配区在用字节差。

`warning.json` 记录 Mac 原生保存按钮到提示附着到设置窗口的时间和在用堆变化，含 AppKit 的按钮触发及表单显示。字号输入为 `9`、`31`、`abc`，延迟输入为 `10001`。验证说明、默认确认按钮、原设置表单和原输入保留、返回对应编辑框以及取消。复测也覆盖旧版已保存的 `250` 毫秒、允许保存的边界 `400` 与 `10000`、PDF 无效宽度。
