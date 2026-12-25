# macOS 0.7.177（442）的迁移与回归

版本基准为统一主线 `0e35b6f7`，Windows 客户端为 0.7.177，Mac 对照为 0.7.162（441）。共用行为见[阅读与编辑](../../docs/ui-layout-and-performance.md)、[批注](../../docs/ai-annotations.md)及[平台边界](../../docs/platforms.md)。本次只改 macOS。Mac 使用 JSON 会话，Windows 的 SQLite 延迟加载修复不适用于此存储路径。

## 操作与边界

- 「文件 → 导出 PDF」按主文件列出相对路径。预览正文及标签的菜单按预览实例定位。文件不存在时禁用，编译失败后可导出上次成功版本。保存前复核项目、入口、编译代次和文件属性，避免在面板打开期间换用另一份 PDF。
- Ctrl+Tab 和 Ctrl+Shift+Tab 切入会话后直接输入。生成中的编号跟随问题，完成后显示在正式答复分隔线左侧。仅在仍跟随生成时定位，保留已移开的阅读位置。待发批注先显示前 150 个字符，宽栏靠右，窄栏或嵌入式内容下置。便签独立于正文，收起后可从数字泡泡重开。屏外表格复用尺寸，避免重复更新占位。
- 编辑焦点用行号栏底色和粗光标提示。TeX 数学起始符 `\(`、`\[` 补齐对应结束符。连续输入按空格和编辑动作划分撤销，重做恢复括号内光标。Markdown 保留空公式定界符，公式输入按美式键位转换中文标点。Markdown、回答和项目文件栏用 AppKit 解码 SVG，单份限 8 MiB，兼容性取决于系统解码器。

## 复测

从 `macos/` 执行。旧 Bridge 只在隔离目录写入合成数据。中文测试需要带 ctex 和 Fandol 的 XeLaTeX 与 SyncTeX。CI 包只作验证。

```bash
bash scripts/ci-macos.sh
bash scripts/package-macos.sh
bridge="$PWD/artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
previous="$HOME/Applications/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
t=tests/TeXeed.Mac.Tests
python3 "$t/parity_177_native/migration.py" "$bridge" --previous "$previous" --output artifacts/migration
python3 "$t/ai_history_bridge.py" "$bridge"
python3 "$t/ai_revision_send_bridge.py" "$bridge" artifacts/revision
python3 "$t/pdf_context_follow_native/run.py" --bridge "$bridge" --bidirectional --pairs 3 --output artifacts/sync
python3 "$t/preview_command_target_native/run.py" --before 0e35b6f7 --pairs 5
python3 "$t/print_missing_pdf_native/run.py" --bridge "$bridge"
python3 "$t/ai_annotation_pins_native/run.py" --bridge "$bridge" --compare 0e35b6f7 --same-pins --samples 3
python3 "$t/markdown_table_context_native/run.py" --bridge "$bridge" --baseline 0e35b6f7 --measure 5
TEXEED_QUEUE_OFFSCREEN=1 python3 "$t/ai_queue_native/run.py" "$bridge" --benchmark 0e35b6f7 --shared-bridge --rounds 5
```

迁移测试由旧版写入带 emoji 的未发送草稿与源码批注。重命名目录后，从 Markdown 和两个 TeX 入口检查会话 ID、草稿与完整引用。PDFKit 逐页读中文，源码第 3、5、7 行分别定位到第 1、2、3 页并反查。另一入口包含分章，故意引入编译错误后检查两份已发布到预览目录的 PDF 字节。另用原生跨页拖动核对可见第 3 页、SyncTeX 和源码视口第 117 行。

## 同机测量

[原始样本](../tests/performance-baselines/macos-parity-177/)来自 Apple M6、macOS 27.3.1、Swift 6.4.4、.NET 10.0.404、TeX Live 2026。AppKit 使用不前置的窗口。配对时轮换顺序并剔除预热，计入延迟定位与保存。内存为进程 malloc 净存活字节，包含 AppKit 和 PDFKit 缓存释放，不能当作累计分配量。不同夹具的旧成绩分开保存。

| 场景 | 样本对数 | 对照 → 本次中位时间（ms） | 净存活字节 | 可见控件 |
| --- | ---: | --- | --- | --- |
| Markdown 表格菜单 | 5 | 打开 9.19 → 9.30，稳定 82.31 → 83.16，布局 290.99 → 268.32 | 2003920 → 2015888 | 10 → 10 |
| 打开首条批注 | 3 | 262.33 → 252.36 | 845680 → 974624 | 阅读区 25 → 35，浮窗 5 → 5 |
| 再开第二条批注 | 3 | 231.73 → 232.72 | 316720 → 295024 | 浮窗 5 → 5 |
| PDF 跨页同步 | 3 | 菜单 15.11 → 16.24，稳定 1486.18 → 1462.65 | 4097024 → 937952 | 30 → 30 |
| PDF 右键后打印和导出 | 5 | 分派 16.33 → 17.52，稳定 503.61 → 510.26 | 388336 → 314320 | 43 → 43 |
| 显示项目主预览 | 5 | 分派 8.91 → 10.86，稳定 507.40 → 512.54 | 150272 → 153120 | 43 → 43 |
| 恢复实时预览 | 5 | 两边都等到 PDF 更新，1137.97 → 1144.71 | −10640320 → −11095216 | 43 → 43 |
| 会话打开 | 5 | 314.23 → 327.51 | 9454496 → 9229248 | 22 → 22 |
| 首次接收 | 5 | 540.24 → 543.93 | 11856896 → 11815232 | 21 → 21 |
| 首条排队 | 5 | 442.66 → 481.75 | 246320 → 680128 | 两条时 35 → 35 |

表格历史[同夹具 0.7.162 样本](../tests/performance-baselines/macos-parity-162/table.json)的打开、稳定和布局中位数是 9.33、76.68、252.75 ms，净存活 1663584 字节，10 个控件。本机对照的稳定时间和内存也高于该历史中位数，五对中三对本次净存活更低。两条有正文的便签各增加五个可见控件，首开内存增加约 126 KiB，第二次打开小幅下降。便签按可见范围挂载。导出菜单按需枚举和核验文件，仅在功能测试中分别调度 A、B，计时只调度 B。稳定时间包含延迟持久化。

排队第一次三对测得 441.84 → 470.57 ms，净存活 250800 → 281856 字节。复用相同二进制、同一 Bridge 和本地模拟响应复测五对，首条排队仍慢约 39 ms，自动交接 653.06 → 645.98 ms。测量包括按钮、队列首次创建、落盘和清空草稿。两版均有约 250 KB 与 680 KB 两档样本，本次高值更多。此夹具没有批注，未创建便签，控件数未变。净存活差异和首条排队耗时仍需用分配跟踪定位，不能据此判定没有退化。

窗口探针截获系统菜单弹出和保存面板之前的目标，未操作真实保存对话框或打印机。未用私人会话和真实模型端点，没有覆盖每种输入法、第三方 SVG、所有表格基线及物理触控板操作。
