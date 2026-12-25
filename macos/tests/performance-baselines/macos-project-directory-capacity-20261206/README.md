# 大项目文件容量

B64 `f8bd0a7` 使用 24 个普通目录，每个目录有 100 个不在 TeX 依赖中的文本文件。文件名为 `group-{i // 100:02}/capacity-{i:04}.txt`，内容为 `CAPACITY-{i:04}\n`，从 0 到 2399，UTF-8 LF。通过原生项目文件框输入 `capacity-` 只得到 1,799 个匹配文件。另有 18 个父目录行，磁盘上有 24 个父目录和 2,400 个文件。磁盘存在的 `group-02/capacity-0200.txt` 精确搜索显示「没有匹配的文件」；`capacity-0000.txt` 使用同一输入框可正常匹配。 [B64 原生结果](mac-build64.json)

B64 在主线程读取整个目录，开始时计入主文件等已载入路径，达到 1,800 个文件即停止，目录记录另有 1,800 个上限。B65 改用与 Windows 对齐的文件名排序，保留同一读取上限。Windows 在后台读取目录快照并保留此前显示的树，首次加载显示「正在读取目录…」。

Windows 原版 `2235abb` 同夹具实际显示 2,400 条叶节点及 24 个父目录，目录扫描含主文件共 2,425 项，扫描一次。精确查 `capacity-0000.txt` 和 `capacity-2399.txt` 分别命中 `group-00`、`group-23`。源光标保持 UTF-16 偏移 48，搜索框持续拥有焦点。实际看到初始加载提示，该次目录扫描在首个筛选字符之前已完成。 [Windows 实测](windows-2235abb.json)

Mac 候选在首次显示「正在读取目录…」后，用原生筛选框得到 24 父目录与 2,400 个文件，精确查回 B64 遗漏的 `group-02/capacity-0200.txt`。另在已实际读取磁盘的后台结果提交前暂停测试探针，连续换筛选词并实际点击源码。在这段时间外部创建 `capacity-9999.txt`，进程收到新目录事件，丢弃旧结果，下一次完整读取后按最新筛选词显示新文件。源码焦点及光标没有移动。切项目时旧读取实际收到取消；初次点「全部展开」后收起侧栏，等待完成再打开，原生树显示展开的 24 个目录。 [Mac 完整目录](mac-candidate.json) [异步原生场景](mac-gated.json)

同一台 Apple M6 和 macOS 27.2.1 使用同一签名 B65 桥、优化 Swift、1,040 × 675 点隐藏窗口，预热后交错采七对。两版各用同样的 2,400 文件。打开项目文件栏的同步时间中位数由 27.80 ms 降到 1.58 ms，配对差 −25.60 ms。冷宽筛等到真实结果后，配对差 +1.77 ms（−9.61 至 +17.67 ms），包含候选额外显示的 601 文件和 6 个父目录。可见控件两版都是 56。

热精确搜索配对差 +0.48 ms，热宽筛 +3.92 ms（+0.14 至 +5.43 ms）。完整冷结果的净在用堆配对增加 419,216 B，包含完整快照、路径查找和额外逻辑行，各对为 −66,672 至 +987,680 B。目录读取时已经按父目录分组并排序，后续展开直接使用已排好的子项。热精确和宽筛的净堆配对差分别为 −160,464 B 和 −5,776 B。 [Mac 七对原始结果](native.json)

```sh
python3 tests/TeXeed.Mac.Tests/project_directory_capacity_native/run.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge --expect-complete
python3 tests/TeXeed.Mac.Tests/project_directory_capacity_native/run_gate.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
python3 tests/TeXeed.Mac.Tests/project_directory_capacity_native/measure.py \
  --bridge /path/to/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge
```
