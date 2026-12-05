# 高级打印的 PDF 纸张尺寸

Apple M6、macOS 27.2.1，用同一份 Windows 三页 PDF 和同一套桥接程序对照构建 29（`8e997e9`）。PDF 的 SHA-256 为 `52ccb9b631d1de0ae034699d45d0bfacfc9e28898af7e9546971d38719dfce3f`，源页为 612×792、792×612、288×432 pt。

```sh
python3 tests/TeXeed.Mac.Tests/print_entry_native/run.py \
  --compare-source-paper 8e997e9 --samples 7 \
  --fixture /绝对路径/print-source.pdf --bridge /绝对路径/TeXeed.Mac.Bridge
```

每版预热一个进程，随后交错运行七对。使用优化版离屏 AppKit，依次勾选 PDF 纸张尺寸，切换每张多页、小册子、海报及单页。动作单独计时。栅格计时从动作分发结束至新栅格和视图布局完成，包括 130 ms 的合并刷新。净在用堆包含栅格及 AppKit 缓存。使用同一窗口对照禁用选项、输出尺寸和回到单页后的原勾选。试验只读取 PDF 并显示预览。

[逐次 Mac 样本](native.json) · [Windows 原版的原生控件与纸面读数](windows-2235abb.json)
