# KUMA 的 Windows AI 会话参照

夹具复用 KUMA 正式发布的 Windows 0.6.20（`2235abb6`）DLL，校对其 SHA-256 后在新目录创建合成项目和隔离配置。记录来自真实 WPF 原生窗口与 192 DPI；不把 CSS 原型、无显示树或配置文字当作实测。交接包只含合成项目的界面数据、脚本及两份 Cascadia Mono 上游字体和许可证，已通过私有 Tailscale 接收端收到，未改动正式项目或个人会话。接收端逐份校验通过共 82 项；原包与截图位于忽略的 `artifacts/`。

[输入轨道与字体校验](../macos-ai-composer-full-rail-20261206/windows-kuma.json) · [实际弹窗及焦点记录](windows-popup-focus.json) · [有内容的引用和附件浮窗](items-popup-rows.md) · [底栏宽度和计数字形](toolbar-widths.md) · [底栏下拉和空发送](composer-selectors.md) · [加号菜单和附件选取器](add-menu-and-pickers.md) · [阅读区 emoji 绘制与复制](reading-emoji.md)。

[追问出处的表格、公式与图片](branch-origin-media.md) · [练习控件、同轮确认及普通解锁](practice-controls.md) · [解锁辅助窗的焦点与滚动](practice-unlock-popup.md)。

## 在 KUMA 复测

解压或使用仓库中的 `fixture/`，在有 .NET SDK 10、TeX Live 和参照字体的 KUMA 上用 PowerShell 运行：

```powershell
./fixture/Run-Fixture.ps1 -ReleasePath 'C:/path/to/TeXeed-0.6.20' -OutputPath 'C:/path/to/new-output'
```

脚本要求输出目录不存在。它先核对发布 DLL，再以合成草稿和模拟应答打开原版面板；界面会留在交互状态。弹窗、鼠标与 Esc 录制时可最大化到原参照的 1365 × 814 DIP。单个 AI 分栏常规参照为 847 × 784.5 DIP。受限运行的 `capture` 中中文阅读使用回退字体；`capture-unrestricted` 中实际 WPF 字形使用冬青 W3，英文 IBM Plex Sans，代码 Cascadia Mono，与配置预期一致。
