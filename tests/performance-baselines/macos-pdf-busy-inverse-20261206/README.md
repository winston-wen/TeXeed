# 编译期间从另一栏 PDF 回源码

用 `workspace-entry-routing` 夹具真实编译一页 A 与三页 B，将 B 放入独立 PDF 栏。隐藏 AppKit 窗口让 A 的下一次编译等在启动编译桥之前，然后在 B 第二页实际字形 `Bravo second page.` 上测试 ⌘点按、右键与 Control 点按。记录原生菜单开始呈现时的坐标与菜单项，在同一 `NSMenu` 上选择「跳转到源码」。真实 SyncTeX 将 B 的该点定位到 `B.tex:8`。测试在打印窗口打开前读取实际使用的 PDF 数据。编译和 SyncTeX 均通过真实桥运行。 [项目夹具](../../performance-fixtures/workspace-entry-routing/) · [复测入口](../../TeXeed.Mac.Tests/preview_command_target_native/run.py)

构建 85 `6364da1` 期间，B 的右键和 Control 菜单先于编译结束出现。⌘点按回到了 `B.tex:8`，文件菜单随后仍打印一页 A。启用等待后，三种实际点击在持有 A 编译时均打印一页 A，源码和菜单都等到释放编译再操作。B 右键与 Control 点按在原坐标呈现，选择同一菜单项后与 ⌘点按均到 `B.tex:8`。打印材料对应三页 B，打开在第 2 页，两栏的原 PDFKit 文档和 B 文字选区保留。 [基线](appkit-baseline.json) · [终态](appkit-functional.json)

同一隐藏原生夹具还核对了当前 A 忙时的定位保护、Escape 后待切换可继续、新 B 点击覆盖旧菜单、源标签选择、关闭 B 和被替换的 PDF 文档。通过原生排版菜单按「停止编译」后，在门上结束的编译照常释放仍有效的 B，点击已就绪的原菜单可定位。空闲时两个定位入口与普通滚轮、缩放和惯性另行运行。 [空闲定位](appkit-idle.json) · [滚轮回归](appkit-wheel.json)

Windows `2235abb` 的 `MainWindow.Entries.cs:119–139,165–170,242–277` 为可见预览共享一项待切换。另一栏的右键等它成为当前预览，并再次核对可见性和输入序号。Ctrl 点按在对应预览获选后才开始逆查。`MainWindow.xaml.cs:470–479,562–575,775` 给出编译收尾、在当前 PDF 上跳过编译期逆查、停止编译后仍处理选定栏的规则。`MainWindow.Tabs.cs:51–95` 给出源码输入和非预览标签的取消边界。原版实测工程确认过滚轮触发的同一切换队列与空闲时 B 右键激活。本次编译中的点击对照依据 Windows 源码。 [原版滚轮记录](../macos-pdf-wheel-target-20261206/windows-2235abb.json) · [原版空闲右键](../macos-workspace-command-targets-20261206/windows-2235abb.json)

原生复测传 `--busy-inverse`，加 `--before 6364da1` 重建基线并交错测七对。 [七对样本](appkit-paired.json) · [测点与配对变化](../../../docs/ui-layout-and-performance.md#macos-编译期间从另一栏-pdf-回源码)
