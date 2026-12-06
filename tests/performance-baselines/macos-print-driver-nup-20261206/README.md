# 驱动再次拼版

使用 [三页混合尺寸 PDF](../../performance-fixtures/print-closed-preview/mixed-size.pdf.b64)，在 TeXeed 以 A4 横向将每两页排成一面。第一面有第 1 页红块、第 2 页蓝块及第 1 页的小绿批注，第二面有第 3 页绿块。两版生成完全相同的两面排版 PDF。

探针使用生产 `PDFPrintDevice.job` 和 `PDFPrintSpoolJob.submit`。仅将任务目的地替换为未注册的通用打印设备及本地 PDF 文件，并在开始提交之前核验实际目的地。无实体队列。构建 88 的已验证系统票据仍包含驱动的四页合一预设，系统再次缩版并输出一面。候选用 Core Printing 的 `kPMLayoutNUp`、`kPMLayoutRows` 和 `kPMLayoutColumns` 关闭二次布局，并在系统验证后复核。实际输出为两面，有色像素计数与送给系统的两面排版一致。原打印设置仍为 `true, 2, 2`，提交份数、逐份选项、单面和独立设备项目均保留。无驱动拼版时，两版的输出面数、尺寸和测得色块相同。 [Apple Core Printing 的配置接口](https://developer.apple.com/documentation/applicationservices/1461697-pmprintsettingssetvalue)

Windows 原版 `2235abb` 的 `PdfPrinterService.cs:44–49` 已固定驱动每张一面及 100% 缩放。旧 WPF `PdfPrintingTests.cs` 验证了同一份三页 PDF 的拼版及本地 XPS，本轮对驱动四页合一的直接输出验证使用 Mac 通用打印设备。

运行 [原生脚本](../../TeXeed.Mac.Tests/print_driver_nup_native/run.py)，传入 `--baseline 1cb8069 --samples 7`。计时从已有排版 PDF 开始，经生产任务票据到系统本地文件提交结束。Apple M6、macOS 27.2.1 `26B7131` 交错七对，149.20 → 26.25 ms，配对差 −121.09 ms，净在用堆配对差 −4,608 B。该阶段无窗口。 [完整对照](native.json)
