# Markdown 表格右键 AppKit 样本

夹具与 Windows `2235abb` 的 `对照.MARKDOWN` 逐字节一致，含 UTF-8 BOM、CRLF 和末尾换行，共 216 字节。SHA-256 为 `acb9f27fc2055b52c631a6f8efaad155b54ca1a7195eeae1402f20b5a0416e37`。复测在 Apple M6、macOS 27.2.1、Swift 6.4.2 的 850 × 650 点离屏 AppKit 窗口内执行。两个版本共用 macOS 构建 20 的 Release 桥接。右键命中实际活动输入选区，观察菜单出现、关闭及返回应用事件循环后的焦点。一对预热，七对独立进程交错运行。

```sh
python3 tests/TeXeed.Mac.Tests/markdown_table_context_native/run.py \
  --bridge "$BUILD20_BRIDGE" --baseline efb33bc --measure 7
```

每次运行核对文件字节。净堆由 `malloc_zone_statistics.size_in_use` 的前后差值计算，包含 AppKit 菜单高亮和焦点布局，未计入独立桥接进程或累计分配。菜单计时包含关闭后的等待 30 ms。测试使用 AppKit 定向鼠标事件和独立命名剪贴板。
