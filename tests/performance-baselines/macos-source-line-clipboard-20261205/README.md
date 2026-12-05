# 源码整行剪贴板 AppKit 样本

基线为 macOS 构建 22 的 `ecfd5a9`，候选为引入此样本的提交。测试在 Apple M6、macOS 27.2.1、Swift 6.4.2 的 850 × 650 点离屏 AppKit 窗口运行。两版共用同一 Release 桥接。夹具含 CRLF、emoji、制表符、空行和无终止符的末行，UTF-8 SHA-256 为 `8a04c57068a01acbcad7971e153b33dee4c10a66c7b1bc8ffadccab0cc849e47`。

```sh
python3 tests/TeXeed.Mac.Tests/source_clipboard_native/run.py \
  --bridge "$BUILD22_BRIDGE" --baseline ecfd5a9 --measure 7
```

无选区时用定向 AppKit 事件打开中间行的文稿菜单，请求「复制」，关闭后等 28 ms。首对独立进程预热，七对依次交换顺序。样本包含菜单出现、动作和关闭等待时间。净堆是 AppKit 的 `malloc_zone_statistics.size_in_use` 差值，不含累计分配或独立桥接进程。探针只在冻结的测试源码中把显式剪贴板访问改为独立命名 AppKit 剪贴板。基线按原行为保留预先放入该剪贴板的测试文字。夹具不接触系统通用剪贴板和真实文件。
