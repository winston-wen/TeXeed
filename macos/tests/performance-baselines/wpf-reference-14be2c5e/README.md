# macOS 移植时的 Windows 输入对照

这六个 WPF 用例和入口 `Program.cs` 原样取自 `14be2c5e:tests/TeXeed.AppTests/`，供 macOS 行为对照。它们依赖当时的其他测试文件、窗口字段和编辑规则。例如 `SourceTypingInputTests.cs` 检查输入 `\[` 时仅插入左定界符，后续 Windows 版本已支持成对补全。

需要复测时，在 Windows 上从仓库根目录检出该提交，使用其完整测试宿主。以下路径用于新建独立工作树。

```powershell
git worktree add --detach ../texeed-wpf-14be2c5e 14be2c5e
Set-Location ../texeed-wpf-14be2c5e
dotnet restore TeXeed.slnx -r win-x64 --locked-mode
dotnet build TeXeed.slnx -c Release --no-restore
./scripts/setup-test-tex.ps1
dotnet run --project tests/TeXeed.AppTests -c Release --no-build -- --workspace-chrome-only
```

最后一条命令覆盖工作区标签、行号栏右键和源码输入。将末尾的参数分别换为 `--tab-padding-drag-only` 和 `--ai-tab-rename-input-only` 可检查拖动留白和重命名。`--tab-context-escape-input-only` 需要独占前台窗口，会向活动桌面发送真实输入，请在空闲的独立 Windows 桌面运行。
