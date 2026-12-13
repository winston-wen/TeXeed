# AI 历史管理的翻页与行复用

KUMA 私有桌面，Windows 0.6.39，提交 `300c159f`。20 条合成会话，01 已打开。第 1 页勾选 02、第 2 页勾选 16 后返回，仍选中两条。未筛选时全选 19 条。只显示 02 时，隐藏的 03、16 仍计入已选数，全选后为 3 条，取消选择后归零。勾选 02 后改名再按 Esc，焦点回到窗口，保留勾选，第二次改名全选原名，主草稿不变。

单击 02 后约 142 ms 发送 WM_MOUSEWHEEL，焦点回到窗口，500 ms 双击等待期结束时收到打开 02 的回调。对照组约 140 ms 点击下一页，焦点在箭头，没有收到打开回调。两端均检查到历史页回调为止，主窗口最终激活哪个标签尚未覆盖。AppKit 使用本机系统双击间隔。两端夹具的未发送记录排序与命中数不同，按会话标识检查原目标。

## 复测

在仓库根目录使用构建 285 的 Release 桥和同一份探针。对照源来自构建 284（09f99f85）。原生测试先检查深浅两色、876 和 450 点宽度的坐标、文字与焦点，随后在深色 876 点窗口交替运行，预热一对，记录七对。第二页五个标题复用离开视口的按钮。取消改名后核对原名、勾选和草稿。

```sh
out=artifacts/history-285
src=src/TeXeed.Mac/Sources/TeXeedMac
probe=tests/TeXeed.Mac.Tests/ai_history_workspace_native
bridge=artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
mkdir -p "$out/old"
git archive 09f99f85 "$src" | tar xf - -C "$out/old"
for version in 284 285; do
    dir="$src"
    if [ "$version" = 284 ]; then dir="$out/old/$src"; fi
    swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library $(find "$dir" -name '*.swift' ! -name AppDelegate.swift | sort) "$probe/Probe.swift" -o "$out/$version"
done
python3 "$probe/run.py" --bridge "$bridge" --output "$out/pairs" --probe "$out/285" --baseline 09f99f85 --baseline-probe "$out/284"
for version in 284 285; do
    python3 "$probe/run.py" --bridge "$bridge" --output "$out/repeat-$version" --probe "$out/$version" --cycles 40
done
```

重复测试用同一窗口隐藏、恢复历史页，交替修改两条标题后取消，筛选、清空，前后翻页，等待 70 ms 后采样，结束后逐字节比对会话文件。两版各运行一次，先 284 后 285。elapsedMs 从循环开始累计，liveEditors 和 liveTitles 只统计曾参与改名的编辑器和标题弱引用。netHeapBytes 为进程在用堆相对起点的变化，包含系统缓存，无法单独代表累计分配量或泄漏量。

浏览器在原型目录运行 `node history-workspace-browser.test.cjs` 检查两种宽度和主题。另设 TEXEED_HISTORY_WORKSPACE_BASELINE 指向构建 284 原型目录的 index.html，TEXEED_HISTORY_WORKSPACE_REPORT 指向输出 JSON，预热后交错八对。结果见 [浏览器](browser.json)、[AppKit](native.json)、[284 重复测试](284.json)和 [285 重复测试](285.json)。
