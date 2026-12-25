# macOS 编译错误提示

KUMA 的 Windows 0.6.29 在编译输出按钮末尾留出 16 DIP，包括 4 DIP 空隙和 12 DIP 的警告符号。预留位置在编译成功或失败时等宽。编译出错显示符号，成功清除。编译结果沿用用户之前的输出展开状态。 [KUMA 样本](https://github.com/winston-wen/TeXeed/blob/071734447796fb5ddc3f5a233f7c6531f8758687/tests/performance-baselines/compile-output-on-error-20261208.json)

AppKit 的左右状态栏共用同一种按钮，按钮在预留位置直接绘制应用内的 Noto 彩色矢量字形。按钮保持原有命中区、键盘控制和文字基线，错误状态提供「编译有错误」辅助说明。编译成功且只有警告时不显示错误提示。

```sh
python3 tests/TeXeed.Mac.Tests/workspace_source_chrome_native/run.py \
  --baseline a1a2cab0 --compile-errors --pairs 7 \
  --bridge artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
```

新旧源码在同一台 Mac 上各预热一次，随后交错七对。每次用独立项目，由 XeLaTeX 依次编译深色主题下的闭合面板失败、浅色主题下的展开面板失败，以及只发出警告的成功编译。探针从两个实际按钮读取宽度、辅助说明及符号颜色，比较状态回传到同步布局的耗时、净在用堆和可见控件数。

左右按钮在深浅主题下均宽 84.5 点。编译失败时两边均画出警告颜色。修正后成功编译时警告颜色及辅助说明均清除，输出面板仍保持展开。 [功能读数](functional.json)

| 构建 192 减构建 191 的七对中位差 | 状态派发 | 含同步布局 | 净在用堆 | 可见控件 |
| --- | ---: | ---: | ---: | ---: |
| 深色、闭合、失败 | +0.029 ms | +0.032 ms | +160 B | 0 |
| 浅色、展开、失败 | −0.017 ms | −0.023 ms | +48 B | 0 |
| 带警告的成功编译 | +0.029 ms | +0.026 ms | +176 B | 0 |

三种耗时差值范围均跨零。浅色失败的净堆增量为 48 至 2,544 B。错误状态更新辅助说明并触发既有按钮重绘，共用一份按需生成的矢量文字行。该净堆指标包含状态回调和布局的分配与释放，绘制读数另从按钮区域采样。 [七对 Mac 原始样本](appkit.json)
