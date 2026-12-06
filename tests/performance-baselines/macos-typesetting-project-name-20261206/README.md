# 排版设置中的 TeX 项目名称

Windows `2235abb` 的 `MainWindow.Settings_Click` 用当前文件草稿填充排版设置。窗口从项目主文件读取 `\title`，把清理命令后的文字填到「项目名称」。显式保存用共享的 `ProjectService.SetNameAsync` 写入 `.texeed/project.json`，留空恢复目录名。普通导出 PDF 的默认文件名来自项目名称，打印预览及打印任务沿用实际 PDF 文件名。原版既有 `AppearanceTests` 覆盖去除标题中的 TeX 命令、名称持久保存和重开窗口标题。本轮 Windows 对照依据原版源码及已有测试断言。

Mac 用临时 ResearchNote 执行实际「排版 → 设置」和设置按钮。初次名称留空，点击「使用 \title」得到 `A Small Research Note`，取消关闭时没有元数据写入。将主文件标题改为 `\title{密码协议与 \textbf{LaTeX} 排版}` 后，用同一按钮得到「密码协议与 LaTeX 排版」。保存改变窗口标题和项目文件栏，原 TeX 字节与编辑器中的未保存内容保持原值。在实际输入框设「手工项目名」，切到同目录另一编译入口后仍显示这个名称，普通导出 PDF 对话框在显示前得到 `手工项目名.pdf`。清空名称时得到 `ResearchNote.pdf` 和默认标题，回主文件仍可编辑原草稿。欢迎页和单独打开的 Markdown 的排版设置均无名称字段。独立桥接调用复测了保存后重读、清空后重读及拒绝含控制字符的名称。普通导出在调用原生保存面板显示前采集文件名。

以构建 98 `c05ea10` 为基线。两版使用同一桥接和 ResearchNote 副本，分别启动 AppKit 探针，先打开并关闭欢迎页的排版设置，再打开 TeX 项目的排版设置。预热一对后交错测七对，从菜单动作分发到首次布局计时，另等待 36 ms 后复校布局并记录净在用堆。首布局时间配对中位差 +5.38 ms，复校 +4.89 ms，复校逐对差为 −12.02 至 +13.12 ms。可见控件 33 → 37，新增名称标签、输入框、标题按钮及目录提示。进程净堆中位配对差 +294,944 B，逐对范围 −584,032 至 +347,072 B（四正三负）。该读数同时包含 AppKit 创建与释放控件，无法单独给出控件的内存开销。未修改的 TeX 标题直接使用先前加载的项目，只有主稿存在未保存修改时调用标题解析。 [七对样本](native.json)

```sh
probe=tests/TeXeed.Mac.Tests/workspace_native/run.py
python3 "$probe" --app artifacts/macos/TeXeed.app --project-name check
python3 "$probe" --app artifacts/macos/TeXeed.app --project-name measure --compile-only
python3 "$probe" --app artifacts/macos/TeXeed.app --sources "<B98 sources>" --project-name before --compile-only
```

将编译命令返回的路径传给 `--binary`。采样时两版分别使用 `--project-name measure` 或 `before`，读取输出中的 `NAME_STAGE`，四列依次为首次布局毫秒、复校布局毫秒、净在用堆字节和可见控件数。
