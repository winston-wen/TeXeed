# 批注历史原文 AppKit 样本

环境为 Apple M6、macOS 27.2.1、Apple Swift 6.4.2。基线为 macOS 构建 20 的 `efb33bc`，候选为引入此样本的提交。每个样本单独启动离屏 AppKit 进程，首对预热。样本运行时使用生产桥接、相同资料和已缓存的两条 TeX SVG。读取当前版本后等待 180 ms，读取焦点、布局和公式延迟任务都在观测窗口内。脚本独立于真实账号、网络、剪贴板和用户保存目录。

```sh
python3 tests/TeXeed.Mac.Tests/ai_citation_history_native/run.py \
  --bridge "$CANDIDATE_BRIDGE" --measure 7 \
  --baseline-sources "$BUILD20_SWIFT_SOURCES" --baseline-bridge "$BUILD20_BRIDGE"
```

`native.json` 使用两版各自的生产 Release 桥接，构建 20 self-contained，候选 framework-dependent。耗时包括把新版本放入本机夹具及桥接进程启动、读入和重排。净堆取 AppKit 的 `malloc_zone_statistics.size_in_use` 差值，不记录桥接进程分配或累计分配。

`quote-render-diagnostic.json` 的三版共用候选桥接。用同一运行器测试构建 20 的 Swift、候选，以及候选去掉一次 `appendQuotedPreview` 调用并回退到 `append(String(snippet.prefix(120)), link)` 的对照。保留同一引文文本、历史入口和复制规则。第三种仅用于判断原生堆变化是否由新增引文公式附件造成。七次净堆中位数依次为 1,201,056 B、1,600,752 B 和 1,598,928 B。
